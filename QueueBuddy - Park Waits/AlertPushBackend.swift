import Foundation
import UIKit

/// Hands the user's wait alerts to the Cloudflare worker, which checks
/// the rides every two minutes and sends the push itself. That is what
/// makes an alert arrive while the phone is locked: iOS only lets the app
/// refresh in the background now and then.
///
/// The worker gets the device's push token, each alert's ride and
/// threshold, and the quiet-hours window. Nothing about the person.
///
/// While the worker has an alert, the app does not also post it locally
/// (see `handlesRemotely`). If the sync has never succeeded, the app's own
/// checks carry on exactly as before.
enum AlertPushBackend {
    private enum Key {
        static let deviceToken = "qb.alertPush.deviceToken"
        static let handledIds = "qb.alertPush.handledIds"
        static let lastBody = "qb.alertPush.lastBody"
        static let lastSyncAt = "qb.alertPush.lastSyncAt"
    }

    /// Re-send an unchanged list this often, in case the worker lost it.
    private static let resyncAfter: TimeInterval = 24 * 60 * 60

    struct Alert: Codable, Equatable {
        let entityId: String
        let parkUUID: String
        let name: String
        let threshold: Int
    }

    struct Payload: Codable, Equatable {
        let deviceToken: String
        let environment: String
        let timeZone: String
        let quietStart: Int?
        let quietEnd: Int?
        let alerts: [Alert]
    }

    static var environment: String {
        #if DEBUG
        return "sandbox"
        #else
        return "production"
        #endif
    }

    static var deviceToken: String? {
        UserDefaults.standard.string(forKey: Key.deviceToken)
    }

    /// Called with the token iOS hands back after registering for pushes.
    static func setDeviceToken(_ data: Data) {
        let hex = data.map { String(format: "%02x", $0) }.joined()
        guard hex != deviceToken else { return }
        UserDefaults.standard.set(hex, forKey: Key.deviceToken)
        // A new token means the worker knows nothing about this phone.
        UserDefaults.standard.removeObject(forKey: Key.lastBody)
        UserDefaults.standard.removeObject(forKey: Key.handledIds)
    }

    /// True when the worker is sending this ride's wait and status alerts.
    static func handlesRemotely(attractionId: Int) -> Bool {
        (UserDefaults.standard.array(forKey: Key.handledIds) as? [Int])?.contains(attractionId) ?? false
    }

    /// Builds what the worker should hold for this phone. Alerts whose
    /// ride has no ThemeParks.wiki id are left out and stay local. With
    /// notifications switched off the list is empty, which removes the
    /// phone from the worker.
    static func payload(
        deviceToken: String,
        preferences: [NotificationPreference],
        notificationsEnabled: Bool,
        quietHours: (start: Int, end: Int)?,
        timeZone: TimeZone = .current,
        lookup: (Int) -> (entityId: String, parkUUID: String)?
    ) -> (payload: Payload, handledIds: [Int]) {
        var alerts: [Alert] = []
        var handled: [Int] = []
        if notificationsEnabled {
            for pref in preferences {
                guard let ids = lookup(pref.id) else { continue }
                alerts.append(Alert(entityId: ids.entityId, parkUUID: ids.parkUUID,
                                    name: pref.attractionName, threshold: pref.thresholdMinutes))
                handled.append(pref.id)
            }
        }
        let body = Payload(
            deviceToken: deviceToken,
            environment: environment,
            timeZone: timeZone.identifier,
            quietStart: quietHours?.start,
            quietEnd: quietHours?.end,
            alerts: alerts.sorted { $0.entityId < $1.entityId }
        )
        return (body, handled.sorted())
    }

    /// Send the current alert list if it changed (or has not been sent
    /// for a day). Safe to call often.
    static func sync(preferences: [NotificationPreference]) async {
        guard let base = LiveActivityBackend.baseURL, let token = deviceToken else { return }
        let defaults = UserDefaults.standard

        let details = StaticData.getAttractionDetails()
        let quiet: (Int, Int)? = defaults.bool(forKey: UserPreferences.Key.quietHoursEnabled)
            ? (defaults.integer(forKey: UserPreferences.Key.quietHoursStart),
               defaults.integer(forKey: UserPreferences.Key.quietHoursEnd))
            : nil
        let built = payload(
            deviceToken: token,
            preferences: preferences,
            notificationsEnabled: UserPreferences.notificationsEnabled,
            quietHours: quiet.map { (start: $0.0, end: $0.1) }
        ) { id in
            guard let detail = details[id], let entity = detail.tpwUuid,
                  let park = StaticData.parkUUIDByInternalId[detail.parkId] else { return nil }
            return (entity, park)
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(built.payload),
              let bodyString = String(data: data, encoding: .utf8) else { return }

        let lastSync = defaults.object(forKey: Key.lastSyncAt) as? Date
        let unchanged = defaults.string(forKey: Key.lastBody) == bodyString
        if unchanged, let lastSync, Date().timeIntervalSince(lastSync) < resyncAfter { return }
        // Nothing to remove if this phone never registered anything.
        if built.payload.alerts.isEmpty, defaults.string(forKey: Key.lastBody) == nil { return }

        var request = URLRequest(url: base.appendingPathComponent("alerts/sync"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 10
        request.httpBody = data
        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                dprint("⚠️ alerts sync returned HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)")
                return
            }
            defaults.set(bodyString, forKey: Key.lastBody)
            defaults.set(Date(), forKey: Key.lastSyncAt)
            defaults.set(built.handledIds, forKey: Key.handledIds)
            dprint("✅ alerts sync ok: \(built.handledIds.count) alert(s) on the worker")
        } catch {
            dprint("⚠️ alerts sync network failed: \(error.localizedDescription)")
        }
    }
}

/// Receives the device's push token. SwiftUI apps only get this callback
/// through an app delegate.
final class QueueBuddyAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        // Asking for a token needs no permission; showing alerts does,
        // and the app already asks for that at launch.
        application.registerForRemoteNotifications()
        return true
    }

    func application(_ application: UIApplication,
                     didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        AlertPushBackend.setDeviceToken(deviceToken)
        NotificationCenter.default.post(name: .alertPushTokenChanged, object: nil)
    }

    func application(_ application: UIApplication,
                     didFailToRegisterForRemoteNotificationsWithError error: Error) {
        dprint("⚠️ push registration failed: \(error.localizedDescription)")
    }
}

extension Notification.Name {
    static let alertPushTokenChanged = Notification.Name("queuebuddy.alertPushTokenChanged")
}
