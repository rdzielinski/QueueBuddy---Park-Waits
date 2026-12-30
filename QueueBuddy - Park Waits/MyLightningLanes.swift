import Foundation
import Combine
import UserNotifications
import os

/// One Lightning Lane return window the user booked in the park's own app
/// and copied here, by hand or from a screenshot. QueueBuddy never signs
/// in to the park's booking system; this is a personal note with reminders.
struct LightningLaneBooking: Codable, Hashable, Identifiable {
    let id: UUID
    var attractionId: Int
    var attractionName: String
    var parkId: Int
    var start: Date
    var end: Date
    /// Set when the user marks the window as used.
    var usedAt: Date?

    init(id: UUID = UUID(), attractionId: Int, attractionName: String, parkId: Int,
         start: Date, end: Date, usedAt: Date? = nil) {
        self.id = id
        self.attractionId = attractionId
        self.attractionName = attractionName
        self.parkId = parkId
        self.start = start
        self.end = end
        self.usedAt = usedAt
    }

    /// Return windows are an hour long unless the user says otherwise.
    static let standardWindow: TimeInterval = 60 * 60

    /// The parks that sell Lightning Lane: Magic Kingdom, EPCOT, Hollywood
    /// Studios, Animal Kingdom.
    static let parkIds: [Int] = [6, 5, 7, 8]

    /// Windows are entered and shown in park time, so a window typed in at
    /// home in another time zone is still right at the gate. All four
    /// parks are in Orlando.
    static let parkTimeZone = TimeZone(identifier: "America/New_York") ?? .current

    static var parkCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = parkTimeZone
        return calendar
    }

    enum Phase: Equatable {
        case upcoming, open, ended, used
    }

    func phase(at now: Date) -> Phase {
        if usedAt != nil { return .used }
        if now < start { return .upcoming }
        return now < end ? .open : .ended
    }

    /// Still worth a reminder: not used and not over.
    func isActive(at now: Date) -> Bool {
        usedAt == nil && end > now
    }
}

// MARK: - Text

extension LightningLaneBooking {
    /// A park-time clock in the user's 12/24-hour style.
    static func parkTimeFormatter() -> DateFormatter {
        let formatter = UserPreferences.timeFormatter()
        formatter.timeZone = parkTimeZone
        return formatter
    }

    /// "1:10 PM – 2:10 PM".
    func windowText(time: DateFormatter = LightningLaneBooking.parkTimeFormatter()) -> String {
        "\(time.string(from: start)) – \(time.string(from: end))"
    }

    /// "TODAY", "TOMORROW" or "THU JAN 2", by the park's calendar.
    func dayText(now: Date, calendar: Calendar = LightningLaneBooking.parkCalendar) -> String {
        if calendar.isDate(start, inSameDayAs: now) { return "TODAY" }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now),
           calendar.isDate(start, inSameDayAs: tomorrow) { return "TOMORROW" }
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "EEE MMM d"
        return formatter.string(from: start).uppercased()
    }

    /// "OPENS IN 42 MIN", "OPEN NOW · 18 MIN LEFT", "WINDOW ENDED", "USED".
    func statusText(now: Date, calendar: Calendar = LightningLaneBooking.parkCalendar) -> String {
        switch phase(at: now) {
        case .used:
            return "USED"
        case .ended:
            return "WINDOW ENDED"
        case .open:
            return "OPEN NOW · \(Self.countdown(end.timeIntervalSince(now))) LEFT"
        case .upcoming:
            guard calendar.isDate(start, inSameDayAs: now) else { return dayText(now: now, calendar: calendar) }
            return "OPENS IN \(Self.countdown(start.timeIntervalSince(now)))"
        }
    }

    /// "42 MIN", "1 H 5 MIN", "2 H". Rounds up, so "1 MIN" never reads "0".
    static func countdown(_ seconds: TimeInterval) -> String {
        let minutes = max(1, Int((seconds / 60).rounded(.up)))
        if minutes < 60 { return "\(minutes) MIN" }
        let hours = minutes / 60
        let rest = minutes % 60
        return rest == 0 ? "\(hours) H" : "\(hours) H \(rest) MIN"
    }
}

// MARK: - Spoken

extension LightningLaneBooking {
    /// "42 minutes", "1 hour 5 minutes".
    static func spokenCountdown(_ seconds: TimeInterval) -> String {
        let minutes = max(1, Int((seconds / 60).rounded(.up)))
        let hours = minutes / 60
        let rest = minutes % 60
        var parts: [String] = []
        if hours > 0 { parts.append(hours == 1 ? "1 hour" : "\(hours) hours") }
        if rest > 0 { parts.append(rest == 1 ? "1 minute" : "\(rest) minutes") }
        return parts.joined(separator: " ")
    }

    /// What Siri says for "when's my next Lightning Lane".
    /// - Parameter active: unused windows that have not ended, soonest first.
    static func spokenSummary(_ active: [LightningLaneBooking], now: Date,
                              time: DateFormatter = LightningLaneBooking.parkTimeFormatter(),
                              calendar: Calendar = LightningLaneBooking.parkCalendar) -> String {
        guard let next = active.first else {
            return "You have no Lightning Lanes saved in QueueBuddy."
        }
        let window = "\(time.string(from: next.start)) to \(time.string(from: next.end))"
        var line: String
        if next.phase(at: now) == .open {
            line = "Your Lightning Lane for \(next.attractionName) is open now until \(time.string(from: next.end)), \(spokenCountdown(next.end.timeIntervalSince(now))) left."
        } else if calendar.isDate(next.start, inSameDayAs: now) {
            line = "Your next Lightning Lane is \(next.attractionName), \(window). It opens in \(spokenCountdown(next.start.timeIntervalSince(now)))."
        } else {
            let day = next.dayText(now: now, calendar: calendar)
            let spokenDay = day == "TOMORROW" ? "tomorrow" : "on \(day.capitalized)"
            line = "Your next Lightning Lane is \(next.attractionName) \(spokenDay), \(window)."
        }
        if active.count == 2 { line += " You have 1 more after that." }
        if active.count > 2 { line += " You have \(active.count - 1) more after that." }
        return line
    }
}

// MARK: - Store

@MainActor
final class LightningLaneStore: ObservableObject {
    static let shared = LightningLaneStore()

    static let storageKey = "qb.myLightningLanes.v1"

    /// Sorted by start time.
    @Published private(set) var bookings: [LightningLaneBooking] = []

    private let defaults: UserDefaults
    private let onChange: ([LightningLaneBooking]) -> Void

    /// - Parameter onChange: called after every change. The shared store
    ///   uses it to reschedule reminders; tests pass their own.
    init(defaults: UserDefaults = .standard,
         now: Date = Date(),
         onChange: @escaping ([LightningLaneBooking]) -> Void = { LightningLaneReminders.sync($0) }) {
        self.defaults = defaults
        self.onChange = onChange
        if let data = defaults.data(forKey: Self.storageKey),
           let decoded = try? JSONDecoder().decode([LightningLaneBooking].self, from: data) {
            bookings = Self.pruned(decoded, now: now)
            if bookings.count != decoded.count {
                forgetAlertState(of: decoded)
                save()
            }
        }
    }

    /// Drop the ride-down alert state of windows that are gone.
    private func forgetAlertState(of old: [LightningLaneBooking]) {
        let kept = Set(bookings.map(\.id))
        for booking in old where !kept.contains(booking.id) {
            NotificationDedupStore.clear(key: LightningLaneReminders.downKey(for: booking.id))
        }
    }

    /// Windows that ended before yesterday (park time) are forgotten.
    nonisolated static func pruned(_ bookings: [LightningLaneBooking], now: Date,
                                   calendar: Calendar = LightningLaneBooking.parkCalendar) -> [LightningLaneBooking] {
        let cutoff = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: now)) ?? now
        return bookings.filter { $0.end >= cutoff }.sorted { $0.start < $1.start }
    }

    // MARK: Reading

    /// Unused windows that have not ended, soonest first.
    func active(at now: Date = Date()) -> [LightningLaneBooking] {
        bookings.filter { $0.isActive(at: now) }
    }

    /// What the board lists: everything from today on, by the park's
    /// calendar, including windows already used or missed today.
    func board(at now: Date = Date(), calendar: Calendar = LightningLaneBooking.parkCalendar) -> [LightningLaneBooking] {
        let today = calendar.startOfDay(for: now)
        return bookings.filter { $0.end >= today }
    }

    /// The window to show on a ride's page: its next active one, else the
    /// most recent one from today.
    func booking(forAttraction attractionId: Int, at now: Date = Date()) -> LightningLaneBooking? {
        let mine = board(at: now).filter { $0.attractionId == attractionId }
        return mine.first { $0.isActive(at: now) } ?? mine.last
    }

    // MARK: Writing

    /// Adds a window. One for the same ride at the same start time is
    /// replaced, so importing the same screenshot twice changes nothing.
    @discardableResult
    func add(_ booking: LightningLaneBooking) -> LightningLaneBooking {
        var saved = booking
        if let index = bookings.firstIndex(where: {
            $0.attractionId == booking.attractionId && abs($0.start.timeIntervalSince(booking.start)) < 60
        }) {
            saved = LightningLaneBooking(
                id: bookings[index].id, attractionId: booking.attractionId,
                attractionName: booking.attractionName, parkId: booking.parkId,
                start: booking.start, end: booking.end, usedAt: bookings[index].usedAt
            )
            bookings[index] = saved
        } else {
            bookings.append(saved)
        }
        commit()
        return saved
    }

    func update(_ booking: LightningLaneBooking) {
        guard let index = bookings.firstIndex(where: { $0.id == booking.id }) else { return }
        bookings[index] = booking
        commit()
    }

    func setUsed(_ used: Bool, id: UUID, at now: Date = Date()) {
        guard let index = bookings.firstIndex(where: { $0.id == id }) else { return }
        bookings[index].usedAt = used ? now : nil
        commit()
    }

    func remove(id: UUID) {
        guard bookings.contains(where: { $0.id == id }) else { return }
        bookings.removeAll { $0.id == id }
        NotificationDedupStore.clear(key: LightningLaneReminders.downKey(for: id))
        commit()
    }

    /// Drop old windows and put the reminders back in step. Run at launch,
    /// so a master notification switch flipped since then is honoured.
    func refresh(now: Date = Date()) {
        let kept = Self.pruned(bookings, now: now)
        if kept.count != bookings.count {
            let old = bookings
            bookings = kept
            forgetAlertState(of: old)
            save()
        }
        onChange(bookings)
    }

    private func commit() {
        bookings.sort { $0.start < $1.start }
        save()
        onChange(bookings)
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(bookings) else { return }
        defaults.set(data, forKey: Self.storageKey)
    }
}

// MARK: - Reminders

struct LightningLaneReminder: Equatable, Sendable {
    let identifier: String
    let fireDate: Date
    let title: String
    let body: String
}

enum LightningLaneReminders {
    static let identifierPrefix = "myll-"
    /// "Start walking": how long before the window opens.
    static let headsUpLead: TimeInterval = 10 * 60
    /// "Last call": how long before the window ends.
    static let lastCallLead: TimeInterval = 15 * 60

    /// How long before a window opens the ride starts being watched for
    /// going down.
    static let downWatchLead: TimeInterval = 60 * 60

    static func downKey(for id: UUID) -> String { "\(identifierPrefix)down-\(id.uuidString)" }

    /// The windows whose ride is down right now and close enough to
    /// matter: from an hour before the window opens until it ends.
    /// Planned closures (refurbishment) are not "down".
    static func windowsWithRideDown(_ bookings: [LightningLaneBooking],
                                    attractionsByPark: [Int: [Attraction]], now: Date) -> [LightningLaneBooking] {
        bookings.filter { booking in
            guard booking.isActive(at: now), booking.start.timeIntervalSince(now) <= downWatchLead else { return false }
            let live = attractionsByPark[booking.parkId]?.first { $0.id == booking.attractionId }
            return (live?.status ?? "").uppercased() == "DOWN"
        }
    }

    /// What to say when the ride goes down around the user's window.
    /// QueueBuddy does not know what the park does with the booking, so
    /// it points at the park's own app rather than guessing.
    static func downNotice(for booking: LightningLaneBooking,
                           time: DateFormatter = LightningLaneBooking.parkTimeFormatter()) -> (title: String, body: String) {
        ("Lightning Lane ride is down",
         "\(booking.attractionName) is temporarily closed. Your window is \(booking.windowText(time: time)). Check the park's app for your options.")
    }

    /// The reminders one window still has coming: a heads-up ten minutes
    /// before it opens (or at opening, when added later than that) and a
    /// last call fifteen minutes before it ends.
    static func reminders(for booking: LightningLaneBooking, now: Date,
                          time: DateFormatter = LightningLaneBooking.parkTimeFormatter()) -> [LightningLaneReminder] {
        guard booking.isActive(at: now) else { return [] }
        var out: [LightningLaneReminder] = []
        let name = booking.attractionName
        let headsUp = booking.start.addingTimeInterval(-headsUpLead)
        if headsUp > now {
            out.append(LightningLaneReminder(
                identifier: "\(identifierPrefix)soon-\(booking.id.uuidString)",
                fireDate: headsUp,
                title: "Lightning Lane in \(Int(headsUpLead / 60)) minutes",
                body: "\(name) opens for you at \(time.string(from: booking.start))."
            ))
        } else if booking.start > now {
            out.append(LightningLaneReminder(
                identifier: "\(identifierPrefix)open-\(booking.id.uuidString)",
                fireDate: booking.start,
                title: "Lightning Lane open",
                body: "Your window for \(name) is open until \(time.string(from: booking.end))."
            ))
        }
        let lastCall = booking.end.addingTimeInterval(-lastCallLead)
        if lastCall > now, lastCall > booking.start {
            out.append(LightningLaneReminder(
                identifier: "\(identifierPrefix)last-\(booking.id.uuidString)",
                fireDate: lastCall,
                title: "Lightning Lane ends in \(Int(lastCallLead / 60)) minutes",
                body: "Your window for \(name) ends at \(time.string(from: booking.end))."
            ))
        }
        return out
    }

    /// The reminders that should be scheduled as of the latest `sync`.
    /// Each sync applies this, not what it was called with: the system
    /// answers "what is pending" on its own time, and an old request
    /// answered late must not undo a newer one.
    private static let desired = OSAllocatedUnfairLock(initialState: [LightningLaneReminder]())

    /// Replace every scheduled Lightning Lane reminder with the ones the
    /// current windows need. Nothing is scheduled while the app's
    /// notification switch is off.
    static func sync(_ bookings: [LightningLaneBooking], now: Date = Date()) {
        #if !os(tvOS)
        let wanted = UserPreferences.notificationsEnabled
            ? bookings.flatMap { reminders(for: $0, now: now) }
            : []
        desired.withLock { $0 = wanted }
        let center = UNUserNotificationCenter.current()
        center.getPendingNotificationRequests { pending in
            // A minute's grace: a reminder that came due while this was
            // waiting is still sent, anything older is not.
            let latest = desired.withLock { $0 }.filter { $0.fireDate.timeIntervalSinceNow > -60 }
            // Adding a request under an identifier that is already pending
            // replaces it, so only the ones no longer wanted are removed.
            // (Removal runs on its own thread; removing and re-adding the
            // same identifier could drop the new request.)
            let keep = Set(latest.map(\.identifier))
            let stale = pending.map(\.identifier).filter { $0.hasPrefix(identifierPrefix) && !keep.contains($0) }
            if !stale.isEmpty {
                center.removePendingNotificationRequests(withIdentifiers: stale)
            }
            for reminder in latest {
                let content = UNMutableNotificationContent()
                content.title = reminder.title
                content.body = reminder.body
                content.sound = .default
                let trigger = UNTimeIntervalNotificationTrigger(
                    timeInterval: max(1, reminder.fireDate.timeIntervalSinceNow), repeats: false
                )
                center.add(UNNotificationRequest(identifier: reminder.identifier, content: content, trigger: trigger)) { error in
                    if let error { dprint("Lightning Lane reminder \(reminder.identifier) not scheduled: \(error)") }
                }
            }
        }
        #endif
    }

    /// Ask for notification permission the first time a window is saved,
    /// then schedule. Does nothing once the user has answered.
    static func requestPermissionIfNeeded() {
        #if !os(tvOS)
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { settings in
            guard settings.authorizationStatus == .notDetermined else { return }
            center.requestAuthorization(options: [.alert, .sound, .badge]) { granted, _ in
                guard granted else { return }
                Task { @MainActor in LightningLaneStore.shared.refresh() }
            }
        }
        #endif
    }
}
