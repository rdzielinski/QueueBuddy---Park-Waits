import Foundation
import SwiftUI

/// One ride the user logged with "Rode it": which ride, when, and the
/// posted wait at that moment.
struct RideLogEntry: Codable, Hashable, Identifiable {
    let id: UUID
    let attractionId: Int
    let attractionName: String
    var waitMinutes: Int
    let date: Date
    /// True for a wait carried over from the app's old ride timer. Those
    /// were saved without a date, so `date` only keeps them in order and
    /// is never shown. Nil for rides logged with "Rode it".
    var carriedOver: Bool?

    init(id: UUID = UUID(), attractionId: Int, attractionName: String, waitMinutes: Int,
         date: Date = Date(), carriedOver: Bool? = nil) {
        self.id = id
        self.attractionId = attractionId
        self.attractionName = attractionName
        self.waitMinutes = waitMinutes
        self.date = date
        self.carriedOver = carriedOver
    }
}

/// The lowest wait the user has logged for one ride.
struct PersonalBest: Hashable {
    let attractionId: Int
    let attractionName: String
    let waitMinutes: Int
    /// When that best was set (the first time, if it was matched later).
    let date: Date
    let rideCount: Int
    let lastRide: Date
    /// The best came from the old ride timer, so `date` is not a real day.
    let carriedOver: Bool
}

/// How a ride's current wait compares with the user's best for it.
enum PersonalBestStanding: Equatable {
    /// The current wait is lower than the best, by this many minutes.
    case beats(by: Int)
    /// The current wait equals the best.
    case matches
}

/// What logging a ride did to the personal best.
struct RideLogResult: Equatable {
    let entry: RideLogEntry
    /// The best before this ride was logged, or nil for a first ride.
    let previousBest: Int?

    var isFirstRide: Bool { previousBest == nil }
    var isNewBest: Bool { previousBest.map { entry.waitMinutes < $0 } ?? false }
}

/// The user's own ride log, kept on the device only. Personal bests are
/// derived from it: the lowest logged wait per ride.
@MainActor
final class RideLogStore: ObservableObject {
    static let shared = RideLogStore()

    static let storageKey = "qb.rideLog.v1"
    /// Where the app's old ride timer kept its results: seconds waited,
    /// per attraction id, with no dates. Read once, never written.
    static let oldTimesKey = "personalWaitTimes"
    static let oldTimesCarriedOverKey = "qb.rideLog.carriedOverOldTimes.v1"

    @Published private(set) var entries: [RideLogEntry] = [] {
        didSet { bests = Self.personalBests(from: entries) }
    }
    /// Personal best per attraction id. Rebuilt whenever the log changes.
    @Published private(set) var bests: [Int: PersonalBest] = [:]

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard,
         rideName: (Int) -> String? = { StaticData.catalogName(forAttractionId: $0) }) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.storageKey),
           let decoded = try? JSONDecoder().decode([RideLogEntry].self, from: data) {
            entries = decoded
            bests = Self.personalBests(from: decoded)
        }
        carryOverOldTimes(rideName: rideName)
    }

    /// Brings the waits saved by the old ride timer into the log, once.
    /// The old data stays where it is.
    private func carryOverOldTimes(rideName: (Int) -> String?) {
        guard !defaults.bool(forKey: Self.oldTimesCarriedOverKey) else { return }
        defaults.set(true, forKey: Self.oldTimesCarriedOverKey)
        guard let data = defaults.data(forKey: Self.oldTimesKey) else { return }
        let old = Self.entries(fromOldTimes: data, rideName: rideName)
        guard !old.isEmpty else { return }
        entries = old + entries
        bests = Self.personalBests(from: entries)
        save()
    }

    // MARK: - Reading

    func best(for attractionId: Int) -> PersonalBest? { bests[attractionId] }

    /// This ride's logged rides, newest first.
    func rides(for attractionId: Int) -> [RideLogEntry] {
        entries.filter { $0.attractionId == attractionId }.sorted { $0.date > $1.date }
    }

    /// Every logged ride, newest first.
    var recent: [RideLogEntry] { entries.sorted { $0.date > $1.date } }

    func standing(for attraction: Attraction) -> PersonalBestStanding? {
        Self.standing(
            currentWait: attraction.wait_time,
            isOpen: attraction.is_open ?? true,
            best: bests[attraction.id]?.waitMinutes
        )
    }

    // MARK: - Writing

    @discardableResult
    func log(attractionId: Int, attractionName: String, waitMinutes: Int, at date: Date = Date()) -> RideLogResult {
        let previous = bests[attractionId]?.waitMinutes
        let entry = RideLogEntry(
            attractionId: attractionId,
            attractionName: attractionName,
            waitMinutes: max(0, waitMinutes),
            date: date
        )
        entries.append(entry)
        save()
        return RideLogResult(entry: entry, previousBest: previous)
    }

    /// Correct the wait on a logged ride.
    func update(id: UUID, waitMinutes: Int) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[index].waitMinutes = max(0, waitMinutes)
        save()
    }

    func remove(id: UUID) {
        entries.removeAll { $0.id == id }
        save()
    }

    func removeAll() {
        entries.removeAll()
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(entries) {
            defaults.set(data, forKey: Self.storageKey)
        }
    }

    // MARK: - Pure logic

    /// Shortest and longest old timer result worth keeping. Anything
    /// under a minute was a mis-tap; anything over five hours was a timer
    /// left running.
    nonisolated static let oldTimeRange: ClosedRange<TimeInterval> = 60...(5 * 3600)

    /// Turns the old timer's saved results into log entries, in a stable
    /// order (by ride, then as saved).
    nonisolated static func entries(fromOldTimes data: Data, rideName: (Int) -> String?) -> [RideLogEntry] {
        guard let old = try? JSONDecoder().decode([Int: [TimeInterval]].self, from: data) else { return [] }
        var out: [RideLogEntry] = []
        for id in old.keys.sorted() {
            for seconds in old[id] ?? [] where oldTimeRange.contains(seconds) {
                out.append(RideLogEntry(
                    attractionId: id,
                    attractionName: rideName(id) ?? "Ride \(id)",
                    waitMinutes: Int((seconds / 60).rounded()),
                    // No real date exists. Counting up from the reference
                    // date keeps them in order and before every real ride.
                    date: Date(timeIntervalSinceReferenceDate: TimeInterval(out.count)),
                    carriedOver: true
                ))
            }
        }
        return out
    }

    /// Lowest logged wait per ride. A later ride that only ties the best
    /// keeps the original date.
    nonisolated static func personalBests(from entries: [RideLogEntry]) -> [Int: PersonalBest] {
        var out: [Int: PersonalBest] = [:]
        for entry in entries.sorted(by: { $0.date < $1.date }) {
            if let current = out[entry.attractionId] {
                let improved = entry.waitMinutes < current.waitMinutes
                out[entry.attractionId] = PersonalBest(
                    attractionId: entry.attractionId,
                    attractionName: entry.attractionName,
                    waitMinutes: improved ? entry.waitMinutes : current.waitMinutes,
                    date: improved ? entry.date : current.date,
                    rideCount: current.rideCount + 1,
                    lastRide: entry.date,
                    carriedOver: improved ? entry.carriedOver == true : current.carriedOver
                )
            } else {
                out[entry.attractionId] = PersonalBest(
                    attractionId: entry.attractionId,
                    attractionName: entry.attractionName,
                    waitMinutes: entry.waitMinutes,
                    date: entry.date,
                    rideCount: 1,
                    lastRide: entry.date,
                    carriedOver: entry.carriedOver == true
                )
            }
        }
        return out
    }

    /// Nil when the ride is closed, posts no wait, has no best yet, or is
    /// running longer than the best.
    nonisolated static func standing(currentWait: Int?, isOpen: Bool, best: Int?) -> PersonalBestStanding? {
        guard isOpen, let wait = currentWait, let best else { return nil }
        if wait < best { return .beats(by: best - wait) }
        if wait == best { return .matches }
        return nil
    }

    /// The alert threshold that means "lower than my best". Alerts fire at
    /// "threshold or less", so beating a best of 20 is 19 or less. Nil
    /// when the best is already zero and cannot be beaten.
    nonisolated static func alertThreshold(forBest best: Int) -> Int? {
        best > 0 ? best - 1 : nil
    }
}

// MARK: - Shared bits of UI

/// "PB" marker for a ride whose wait is lower than the user's best.
struct PersonalBestBadge: View {
    var body: some View {
        HStack(spacing: 2) {
            Image(systemName: "arrow.down")
            Text("PB")
        }
        .font(DB.mono(9, weight: .bold))
        .foregroundStyle(DB.green)
        .padding(.horizontal, 5)
        .padding(.vertical, 2)
        .background(Capsule().fill(DB.green.opacity(0.16)))
        .overlay(Capsule().stroke(DB.green.opacity(0.45), lineWidth: 1))
        .fixedSize()
        .accessibilityLabel("Under your personal best")
    }
}

extension RideLogEntry {
    /// What to print where a day would go for waits that have none.
    static let carriedOverLabel = "EARLIER"

    /// "TODAY", "YESTERDAY" or "DEC 28".
    static func dayLabel(for date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return "TODAY" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(date, inSameDayAs: yesterday) { return "YESTERDAY" }
        let f = DateFormatter()
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        f.dateFormat = calendar.isDate(date, equalTo: now, toGranularity: .year) ? "MMM d" : "MMM d yyyy"
        return f.string(from: date).uppercased()
    }
}
