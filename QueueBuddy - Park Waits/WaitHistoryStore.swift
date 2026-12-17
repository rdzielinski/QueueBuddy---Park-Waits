import Foundation

/// Wait-time history per attraction.
///
/// Two sources feed it. Each app refresh appends one on-device sample,
/// kept for ~24 hours in UserDefaults; those drive the row sparklines and
/// the "vs 1h ago" trend. The detail page's chart asks the Cloudflare
/// worker instead (`series(for:attractionName:range:)`), because it
/// samples every ride whether or not the app was open.
@MainActor
final class WaitHistoryStore: ObservableObject {
    static let shared = WaitHistoryStore()

    struct Sample: Codable, Hashable {
        let at: Date
        let minutes: Int
    }

    private let storageKey = "waitHistorySamples-v1"
    private let maxAgeHours: Double = 24
    private let maxSamplesPerRide: Int = 144 // ~every 10 min for 24h

    @Published private(set) var samples: [Int: [Sample]] = [:]

    /// In-memory cache of series pulled from the worker, keyed by
    /// attraction then range. Never persisted — the worker is the source
    /// of truth, and the cache only exists to avoid re-asking on every
    /// redraw or range flip.
    private var fetched: [Int: [WaitHistoryClient.Range: (series: WaitHistorySeries, at: Date)]] = [:]

    init() {
        load()
    }

    func record(attractionId: Int, minutes: Int, at date: Date = Date()) {
        var list = samples[attractionId, default: []]
        list.append(Sample(at: date, minutes: minutes))
        // Trim by age and count.
        let cutoff = date.addingTimeInterval(-maxAgeHours * 3600)
        list.removeAll { $0.at < cutoff }
        if list.count > maxSamplesPerRide {
            list.removeFirst(list.count - maxSamplesPerRide)
        }
        samples[attractionId] = list
        save()
    }

    /// All samples for an attraction, oldest first.
    func history(for attractionId: Int) -> [Sample] {
        samples[attractionId, default: []]
    }

    /// The series to chart for one ride and range.
    ///
    /// Every range comes from the worker, which samples every running
    /// ride whether or not the app was open. For 24H the on-device
    /// samples are then appended where they are newer than the worker's
    /// last point, and stand in entirely if the worker can't be reached.
    func series(
        for attractionId: Int,
        attractionName: String,
        range: WaitHistoryClient.Range
    ) async -> WaitHistorySeries {
        let now = Date()
        if let cached = fetched[attractionId]?[range],
           now.timeIntervalSince(cached.at) < range.cacheTTL {
            return range == .day ? Self.merging(cached.series, local: history(for: attractionId)) : cached.series
        }

        // Single-rider lanes share their parent ride's ThemeParks.wiki id
        // but post their own wait, so the parent's history would be wrong
        // for them. They fall back to the name lookup (and local samples).
        let entityId = StaticData.singleRiderParentId[attractionId] == nil
            ? StaticData.themeparksWikiUuid(for: attractionId)
            : nil
        let response = await WaitHistoryClient.fetchHistory(
            entityId: entityId, attractionName: attractionName, range: range
        )
        let remote = WaitHistorySeries(
            points: (response?.samples ?? []).map(WaitHistoryPoint.init(sample:)),
            bucket: response?.bucket.flatMap { $0 > 0 ? TimeInterval($0) : nil } ?? range.bucket,
            range: range
        )
        // Only remember a real answer; a failed fetch should retry next time.
        if response != nil {
            fetched[attractionId, default: [:]][range] = (remote, now)
        }
        return range == .day ? Self.merging(remote, local: history(for: attractionId)) : remote
    }

    /// Appends on-device samples that are newer than the series' last
    /// point. With no server points at all, the local samples are the series.
    nonisolated static func merging(_ series: WaitHistorySeries, local: [Sample]) -> WaitHistorySeries {
        // A local sample taken inside the last server bucket adds nothing.
        let cutoff = series.points.last.map { $0.at.addingTimeInterval(series.bucket / 2) } ?? .distantPast
        let extra = local
            .filter { $0.at > cutoff }
            .map { WaitHistoryPoint(at: $0.at, minutes: $0.minutes, low: nil, high: nil) }
        guard !extra.isEmpty else { return series }
        var merged = series
        merged.points.append(contentsOf: extra)
        return merged
    }

    func trendDelta(for attractionId: Int) -> Int? {
        let list = history(for: attractionId)
        guard let current = list.last?.minutes else { return nil }
        let hourAgo = Date().addingTimeInterval(-3600)
        guard let pastSample = list.reversed().first(where: { $0.at <= hourAgo }) else { return nil }
        return current - pastSample.minutes
    }

    /// Short-term trend direction based on last two samples.
    func recentTrend(for attractionId: Int) -> Int? {
        let list = history(for: attractionId)
        guard list.count >= 2 else { return nil }
        let current = list[list.count - 1].minutes
        let previous = list[list.count - 2].minutes
        return current - previous
    }

    /// Average wait across all tracked attractions for a given park.
    func crowdLevel(parkAttractionIds: [Int]) -> CrowdLevel? {
        let recentWaits = parkAttractionIds.compactMap { samples[$0]?.last?.minutes }
        guard !recentWaits.isEmpty else { return nil }
        let avg = recentWaits.reduce(0, +) / recentWaits.count
        return CrowdLevel.from(averageWait: avg)
    }

    // MARK: - Persistence

    private func save() {
        guard let data = try? JSONEncoder().encode(samples) else { return }
        UserDefaults.standard.set(data, forKey: storageKey)
    }

    private func load() {
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              let dict = try? JSONDecoder().decode([Int: [Sample]].self, from: data) else { return }
        samples = dict
    }

    func clearAll() {
        samples = [:]
        UserDefaults.standard.removeObject(forKey: storageKey)
    }
}

/// One charted point. `minutes` is nil when the ride was down.
/// `low` / `high` are set on hourly points (7D / 30D) only.
struct WaitHistoryPoint: Hashable, Identifiable {
    let at: Date
    let minutes: Int?
    let low: Int?
    let high: Int?

    var id: Date { at }
    var isDown: Bool { minutes == nil }
}

extension WaitHistoryPoint {
    init(sample: WaitHistoryClient.Sample) {
        self.init(
            at: Date(timeIntervalSince1970: TimeInterval(sample.at)),
            minutes: sample.wait,
            low: sample.lo,
            high: sample.hi
        )
    }
}

/// A ride's history over one range, oldest point first. A gap longer
/// than a couple of buckets means the ride was closed.
struct WaitHistorySeries: Hashable {
    var points: [WaitHistoryPoint]
    /// Seconds between points while the ride is running.
    var bucket: TimeInterval
    var range: WaitHistoryClient.Range

    static func empty(_ range: WaitHistoryClient.Range) -> WaitHistorySeries {
        WaitHistorySeries(points: [], bucket: range.bucket, range: range)
    }

    /// Points with a posted wait.
    var running: [WaitHistoryPoint] { points.filter { !$0.isDown } }

    /// Runs of consecutive running points, split wherever the ride was
    /// down or closed, so a line is never drawn across a gap.
    var segments: [[WaitHistoryPoint]] {
        var out: [[WaitHistoryPoint]] = []
        var current: [WaitHistoryPoint] = []
        for point in points {
            if point.isDown {
                if !current.isEmpty { out.append(current); current = [] }
                continue
            }
            if let last = current.last, point.at.timeIntervalSince(last.at) > bucket * 2.5 {
                out.append(current)
                current = []
            }
            current.append(point)
        }
        if !current.isEmpty { out.append(current) }
        return out
    }

    /// Stretches of time the ride was reported down, merged across
    /// consecutive down points.
    var downSpans: [ClosedRange<Date>] {
        var out: [ClosedRange<Date>] = []
        for point in points where point.isDown {
            let end = point.at.addingTimeInterval(bucket)
            if let last = out.last, point.at.timeIntervalSince(last.upperBound) <= bucket * 0.5 {
                out[out.count - 1] = last.lowerBound...end
            } else {
                out.append(point.at...end)
            }
        }
        return out
    }

    /// The point to show when the user scrubs to `date`, or nil when
    /// that moment falls in a gap (the ride was closed).
    func point(nearest date: Date) -> WaitHistoryPoint? {
        guard let best = points.min(by: {
            abs($0.at.timeIntervalSince(date)) < abs($1.at.timeIntervalSince(date))
        }) else { return nil }
        // A point covers its own bucket; allow a little slack either side.
        let offset = date.timeIntervalSince(best.at)
        return offset >= -bucket && offset <= bucket * 1.5 ? best : nil
    }

    var lowest: Int? { running.compactMap { $0.low ?? $0.minutes }.min() }
    var highest: Int? { running.compactMap { $0.high ?? $0.minutes }.max() }
    var average: Int? {
        let values = running.compactMap(\.minutes)
        guard !values.isEmpty else { return nil }
        return Int((Double(values.reduce(0, +)) / Double(values.count)).rounded())
    }
}
