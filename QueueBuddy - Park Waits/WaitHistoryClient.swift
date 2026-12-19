import Foundation

/// Pulls wait-time history from the Cloudflare worker's `/history`
/// endpoint, which samples every running ride every 10 minutes.
///
///   - `day` returns 10-minute samples for the last 24 hours.
///   - `week`, `month` and `quarter` (90 days) return one point per hour: the average posted
///     wait plus the lowest and highest in that hour.
///
/// A gap in the series means the ride was closed. The request URL is
/// deliberately free of timestamps so the worker's edge cache can answer
/// repeat requests without touching its database.
///
/// Returns nil on any network or decode error — history is a
/// nice-to-have, never a blocker for the rest of the UI.
enum WaitHistoryClient {
    /// The windows the picker on the detail view exposes.
    enum Range: String, CaseIterable, Identifiable {
        case day, week, month, quarter
        var id: String { rawValue }
        var seconds: TimeInterval {
            switch self {
            case .day:   return 24 * 3600
            case .week:  return 7 * 86400
            case .month: return 30 * 86400
            case .quarter: return 90 * 86400
            }
        }
        var label: String {
            switch self {
            case .day:   return "24H"
            case .week:  return "7D"
            case .month: return "30D"
            case .quarter: return "90D"
            }
        }
        /// Spacing between points when the ride is running.
        var bucket: TimeInterval { self == .day ? 600 : 3600 }
        /// How long a fetched series is reused before asking again.
        /// Matches the worker's Cache-Control for each range.
        var cacheTTL: TimeInterval {
            switch self {
            case .day:   return 5 * 60
            case .week:  return 30 * 60
            case .month, .quarter: return 60 * 60
            }
        }
    }

    /// One point from `/history`. `wait` is nil when the ride was down.
    /// `lo` / `hi` are present on hourly points only.
    struct Sample: Decodable {
        let at: Int             // unix seconds, start of the bucket
        let wait: Int?
        let lo: Int?
        let hi: Int?
        let status: String
    }

    struct Response: Decodable {
        let ok: Bool
        /// Seconds between points; absent from older worker versions.
        let bucket: Int?
        let samples: [Sample]
    }

    /// Builds the request URL. `entityId` is the ride's ThemeParks.wiki
    /// id, which survives seasonal renames; `attractionName` is the
    /// fallback for rides without one. Parameter order is fixed so the
    /// same ride and range always produce the same URL.
    static func historyURL(base: URL, entityId: String?, attractionName: String, range: Range) -> URL? {
        var components = URLComponents(url: base.appendingPathComponent("history"),
                                       resolvingAgainstBaseURL: false)
        var items: [URLQueryItem] = []
        if let entityId, !entityId.isEmpty {
            items.append(URLQueryItem(name: "id", value: entityId))
        } else {
            items.append(URLQueryItem(name: "name", value: attractionName))
        }
        items.append(URLQueryItem(name: "range", value: range.rawValue))
        components?.queryItems = items
        return components?.url
    }

    static func fetchHistory(entityId: String?, attractionName: String, range: Range) async -> Response? {
        guard let base = LiveActivityBackend.baseURL,
              let url = historyURL(base: base, entityId: entityId,
                                   attractionName: attractionName, range: range) else { return nil }
        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 15
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                dprint("⚠️ /history HTTP \(http.statusCode) for \(attractionName)")
                return nil
            }
            return try JSONDecoder().decode(Response.self, from: data)
        } catch {
            dprint("⚠️ /history fetch failed: \(error.localizedDescription)")
            return nil
        }
    }
}
