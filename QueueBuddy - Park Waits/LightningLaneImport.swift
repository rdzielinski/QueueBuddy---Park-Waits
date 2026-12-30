import Foundation
#if canImport(Vision)
import Vision
#endif

/// One return window read out of a screenshot, before the user confirms it.
struct LightningLaneImportCandidate: Identifiable, Hashable {
    let id = UUID()
    /// Nil when a time range was found with no ride name near it.
    var attractionId: Int?
    var attractionName: String?
    var parkId: Int?
    /// Minutes after midnight, park time. `end` passes 1440 for a window
    /// that runs over midnight.
    var startMinutes: Int
    var endMinutes: Int
    /// The line the times came from, shown so the user can check it.
    var sourceText: String

    /// The window as dates on a given park-local day.
    func window(onDay day: Date, calendar: Calendar = LightningLaneBooking.parkCalendar) -> (start: Date, end: Date) {
        let midnight = calendar.startOfDay(for: day)
        return (midnight.addingTimeInterval(TimeInterval(startMinutes * 60)),
                midnight.addingTimeInterval(TimeInterval(endMinutes * 60)))
    }
}

/// Turns the text of a Lightning Lane screenshot into return windows.
/// Pure text in, candidates out: nothing here knows about images.
enum LightningLaneImportParser {
    struct Ride: Hashable {
        let id: Int
        let name: String
        let parkId: Int
    }

    /// Windows shorter or longer than this are something else on the
    /// screen, usually park hours ("9:00 AM to 11:00 PM").
    static let plausibleMinutes = 5...240

    /// - Parameters:
    ///   - lines: screen text, top to bottom.
    ///   - rides: the rides a window may belong to.
    static func candidates(fromLines lines: [String], rides: [Ride]) -> [LightningLaneImportCandidate] {
        let named = rides
            .flatMap { ride in keys(forName: ride.name).map { (ride: ride, key: $0) } }
            // Longest first, so a longer name is tried before a shorter
            // one it contains.
            .sorted { $0.key.count > $1.key.count }
        let texts = lines.map { " \(StaticData.normalizeAttractionName($0)) " }

        func ride(in text: String) -> Ride? {
            named.first { text.contains(" \($0.key) ") }?.ride
        }

        // Where each ride is named. A long name can wrap onto a second
        // line, so a line is also tried joined to the one after it.
        var mentions: [(line: Int, ride: Ride)] = []
        for index in texts.indices {
            if let found = ride(in: texts[index]) {
                mentions.append((index, found))
            } else if index + 1 < texts.count, ride(in: texts[index + 1]) == nil,
                      let found = ride(in: " \(texts[index].trimmingCharacters(in: .whitespaces)) \(texts[index + 1].trimmingCharacters(in: .whitespaces)) ") {
                mentions.append((index, found))
            }
        }

        // Where each window is. A window can also be split over two lines.
        var windows: [(line: Int, start: Int, end: Int, text: String)] = []
        var index = 0
        while index < lines.count {
            if let range = timeRange(in: lines[index]) {
                windows.append((index, range.start, range.end, lines[index]))
            } else if index + 1 < lines.count, timeRange(in: lines[index + 1]) == nil {
                let joiner = isLoneClockTime(lines[index]) && isLoneClockTime(lines[index + 1]) ? " - " : " "
                let joined = lines[index] + joiner + lines[index + 1]
                if let range = timeRange(in: joined) {
                    windows.append((index, range.start, range.end, joined))
                    index += 1
                }
            }
            index += 1
        }

        // Some screens put the ride above its window and some below. Try
        // both ways and keep the one that pairs more windows, never
        // reaching past the neighbouring window for a name.
        func nameAbove(_ k: Int) -> Int? {
            let floor = k > 0 ? windows[k - 1].line : -1
            return mentions.lastIndex { $0.line > floor && $0.line <= windows[k].line && windows[k].line - $0.line <= 6 }
        }
        func nameBelow(_ k: Int) -> Int? {
            if let same = mentions.firstIndex(where: { $0.line == windows[k].line }) { return same }
            let ceiling = k + 1 < windows.count ? windows[k + 1].line : Int.max
            return mentions.firstIndex { $0.line > windows[k].line && $0.line < ceiling && $0.line - windows[k].line <= 4 }
        }
        let above = windows.indices.map(nameAbove)
        let below = windows.indices.map(nameBelow)
        func reach(_ picks: [Int?]) -> Int {
            var total = 0
            for (k, pick) in picks.enumerated() {
                if let pick { total += abs(mentions[pick].line - windows[k].line) }
            }
            return total
        }
        let aboveCount = above.compactMap { $0 }.count
        let belowCount = below.compactMap { $0 }.count
        let picks: [Int?]
        if aboveCount != belowCount {
            picks = aboveCount > belowCount ? above : below
        } else {
            picks = reach(below) < reach(above) ? below : above
        }

        return zip(windows, picks).map { window, pick in
            let found = pick.map { mentions[$0].ride }
            return LightningLaneImportCandidate(
                attractionId: found?.id,
                attractionName: found?.name,
                parkId: found?.parkId,
                startMinutes: window.start,
                endMinutes: window.end,
                sourceText: window.text.trimmingCharacters(in: .whitespaces)
            )
        }
    }

    /// The ways a ride's name may be written on the park's screens: as
    /// catalogued, and without a leading "The" or studio name.
    static func keys(forName name: String) -> [String] {
        let full = StaticData.normalizeAttractionName(name)
        guard !full.isEmpty else { return [] }
        var keys = [full]
        for lead in ["the ", "walt disneys ", "disney and pixars ", "disneys "] where full.hasPrefix(lead) {
            let short = String(full.dropFirst(lead.count))
            // A short remainder ("the seas") would match too much.
            if short.count >= 8 { keys.append(short) }
        }
        return keys
    }

    private static let loneClockPattern = try! NSRegularExpression(
        pattern: #"^\s*\d{1,2}[:.]\d{2}\s*(?:[ap]\.?\s*m\.?)?\s*$"#, options: [.caseInsensitive]
    )

    private static func isLoneClockTime(_ line: String) -> Bool {
        loneClockPattern.firstMatch(in: line, range: NSRange(location: 0, length: (line as NSString).length)) != nil
    }

    private static let rangePattern = try! NSRegularExpression(
        pattern: #"(?<![\d:.])(\d{1,2})[:.](\d{2})(?:\s*([ap])\.?\s*m\b\.?)?\s*(?:-|–|—|to|until|and|&)\s*(\d{1,2})[:.](\d{2})(?:\s*([ap])\.?\s*m\b)?"#,
        options: [.caseInsensitive]
    )

    /// The first "1:10 PM - 2:10 PM" style range in a line, as minutes
    /// after midnight. Handles a missing AM/PM on either side and 24-hour
    /// times. Returns nil when the line holds no believable window.
    static func timeRange(in line: String) -> (start: Int, end: Int)? {
        let ns = line as NSString
        for match in rangePattern.matches(in: line, range: NSRange(location: 0, length: ns.length)) {
            func group(_ i: Int) -> String? {
                let r = match.range(at: i)
                return r.location == NSNotFound ? nil : ns.substring(with: r).lowercased()
            }
            guard let h1 = group(1).flatMap(Int.init), let m1 = group(2).flatMap(Int.init),
                  let h2 = group(4).flatMap(Int.init), let m2 = group(5).flatMap(Int.init),
                  m1 < 60, m2 < 60 else { continue }
            let startMark = group(3), endMark = group(6)

            func clock(_ hour: Int, _ minute: Int, pm: Bool) -> Int? {
                guard (1...12).contains(hour) else { return nil }
                return (hour % 12 + (pm ? 12 : 0)) * 60 + minute
            }

            var start: Int?
            var end: Int?
            switch (startMark, endMark) {
            case let (s?, e?):
                start = clock(h1, m1, pm: s == "p")
                end = clock(h2, m2, pm: e == "p")
            case let (nil, e?):
                // "11:30 - 12:30 PM": the start takes the end's half of
                // the day unless that would put it after the end.
                end = clock(h2, m2, pm: e == "p")
                start = clock(h1, m1, pm: e == "p")
                if let s = start, let e2 = end, s > e2 { start = clock(h1, m1, pm: e != "p") }
            case let (s?, nil):
                start = clock(h1, m1, pm: s == "p")
                end = clock(h2, m2, pm: s == "p")
                if let s2 = start, let e = end, e < s2 { end = clock(h2, m2, pm: s != "p") }
            case (nil, nil):
                // 24-hour clock. No park is running Lightning Lane before
                // 8, so "1:10 - 2:10" with no AM/PM means the afternoon.
                guard h1 < 24, h2 < 24 else { continue }
                let s = (h1 + ((1...7).contains(h1) ? 12 : 0)) * 60 + m1
                var e = h2 * 60 + m2
                if e <= s, h2 < 12 { e += 12 * 60 }
                start = s
                end = e
            }
            guard let s = start, var e = end else { continue }
            if e <= s { e += 24 * 60 }   // runs over midnight
            guard plausibleMinutes.contains(e - s) else { continue }
            return (s, e)
        }
        return nil
    }

    private static let datePattern = try! NSRegularExpression(
        pattern: #"\b(jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|june?|july?|aug(?:ust)?|sep(?:t(?:ember)?)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?)\.?,?\s+(\d{1,2})\b"#,
        options: [.caseInsensitive]
    )

    /// The day named on the screen ("Wed, Dec 30"), if any. A date with no
    /// year is read as its next occurrence, allowing for yesterday.
    static func day(in lines: [String], today: Date, calendar: Calendar = LightningLaneBooking.parkCalendar) -> Date? {
        let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
        let floor = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: today)) ?? today
        for line in lines {
            let ns = line as NSString
            guard let match = datePattern.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)),
                  let month = months.firstIndex(of: String(ns.substring(with: match.range(at: 1)).lowercased().prefix(3))),
                  let day = Int(ns.substring(with: match.range(at: 2))), (1...31).contains(day) else { continue }
            let year = calendar.component(.year, from: today)
            for candidateYear in [year, year + 1] {
                var parts = DateComponents()
                parts.year = candidateYear
                parts.month = month + 1
                parts.day = day
                if let date = calendar.date(from: parts),
                   calendar.component(.day, from: date) == day, date >= floor {
                    return date
                }
            }
        }
        return nil
    }
}

#if canImport(Vision)
/// Reads the text off a screenshot on this device. Nothing is uploaded.
enum LightningLaneScreenshotReader {
    /// The screen's text as lines, top to bottom.
    /// - Parameter customWords: ride names, to steer the recogniser.
    static func lines(in image: CGImage, orientation: CGImagePropertyOrientation = .up,
                      customWords: [String]) async throws -> [String] {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let request = VNRecognizeTextRequest()
                request.recognitionLevel = .accurate
                request.usesLanguageCorrection = true
                request.customWords = customWords
                do {
                    try VNImageRequestHandler(cgImage: image, orientation: orientation, options: [:]).perform([request])
                    let pieces = (request.results ?? []).compactMap { observation -> Piece? in
                        guard let text = observation.topCandidates(1).first?.string else { return nil }
                        return Piece(text: text, box: observation.boundingBox)
                    }
                    continuation.resume(returning: rows(from: pieces))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    struct Piece {
        let text: String
        /// Vision's box: unit square, origin at the bottom left.
        let box: CGRect
    }

    /// Pieces of text that sit on the same row of the screen ("1:10 PM"
    /// and "- 2:10 PM" in two boxes) become one line, left to right.
    static func rows(from pieces: [Piece]) -> [String] {
        var rows: [[Piece]] = []
        for piece in pieces.sorted(by: { $0.box.midY > $1.box.midY }) {
            if let last = rows.last?.last,
               abs(last.box.midY - piece.box.midY) < min(last.box.height, piece.box.height) * 0.5 {
                rows[rows.count - 1].append(piece)
            } else {
                rows.append([piece])
            }
        }
        return rows.map { row in
            row.sorted { $0.box.minX < $1.box.minX }.map(\.text).joined(separator: " ")
        }
    }
}
#endif
