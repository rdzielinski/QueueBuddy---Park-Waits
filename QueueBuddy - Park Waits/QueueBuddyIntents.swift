import AppIntents
import Foundation

// MARK: - Entity

/// An attraction exposed to Shortcuts / Siri / Spotlight.
struct AttractionEntity: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation {
        TypeDisplayRepresentation(name: "Attraction")
    }

    static var defaultQuery = AttractionQuery()

    let id: Int
    let name: String
    let parkName: String
    let waitMinutes: Int?
    let isOpen: Bool

    var displayRepresentation: DisplayRepresentation {
        let subtitle: String
        if !isOpen {
            subtitle = "\(parkName) · Closed"
        } else if let w = waitMinutes {
            subtitle = "\(parkName) · \(w == 0 ? "Walk-on" : "\(w) min")"
        } else {
            subtitle = parkName
        }
        // A ride under a seasonal overlay name still answers to its
        // year-round one ("Jungle Cruise" for "Jingle Cruise").
        var synonyms: [LocalizedStringResource] = []
        if let usual = StaticData.catalogName(forAttractionId: id),
           StaticData.normalizeAttractionName(usual) != StaticData.normalizeAttractionName(name) {
            synonyms.append(LocalizedStringResource(stringLiteral: usual))
        }
        return DisplayRepresentation(title: "\(name)", subtitle: "\(subtitle)", synonyms: synonyms)
    }
}

struct ParkEntity: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation {
        TypeDisplayRepresentation(name: "Park")
    }
    static var defaultQuery = ParkQuery()

    let id: Int
    let name: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", synonyms: Self.spokenNames(for: name))
    }

    /// What people actually say: "Magic Kingdom", "Hollywood Studios",
    /// "Islands of Adventure". Siri matches a phrase's park against the
    /// title and these.
    static func spokenNames(for name: String) -> [LocalizedStringResource] {
        var short = name
        for prefix in ["Disney's ", "Universal's "] where short.hasPrefix(prefix) {
            short.removeFirst(prefix.count)
        }
        if short.hasSuffix(" Park") { short.removeLast(" Park".count) }
        var out: [String] = short == name ? [] : [short]
        switch short {
        case "Universal Studios Florida": out += ["Universal Studios", "Universal"]
        case "Epic Universe": out += ["Epic"]
        case "Islands of Adventure": out += ["Islands"]
        case "EPCOT": out += ["Epcot Center"]
        default: break
        }
        return out.map { LocalizedStringResource(stringLiteral: $0) }
    }
}

struct ParkQuery: EntityStringQuery {
    /// Parks from the shared cache, or the built-in list before the first
    /// sync (park ids and names never change), so Siri can resolve a park
    /// name on a fresh install.
    static func allParks() -> [ParkEntity] {
        let cached = WaitCacheStore.loadParks()
        if !cached.isEmpty { return cached.map { ParkEntity(id: $0.id, name: $0.name) } }
        return StaticData.buildResortGroups().flatMap(\.parks).map { ParkEntity(id: $0.id, name: $0.name) }
    }

    /// Lets Siri resolve a spoken park name ("Epic Universe", "Hollywood
    /// Studios") to a park. Whole-name matches win; single shared words
    /// ("Kingdom", "Studios") are only used when nothing matches outright.
    func entities(matching string: String) async throws -> [ParkEntity] {
        let needle = string.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return [] }
        let parks = Self.allParks()
        let direct = parks.filter {
            let name = $0.name.lowercased()
            return name.contains(needle) || needle.contains(name)
        }
        if !direct.isEmpty { return direct }
        let words = needle.split(separator: " ").filter { $0.count > 3 }
        guard !words.isEmpty else { return [] }
        // Every spoken word must appear, so "Magic Kingdom" can't match
        // Animal Kingdom.
        return parks.filter { park in
            let name = park.name.lowercased()
            return words.allSatisfy { name.contains($0) }
        }
    }

    func entities(for identifiers: [Int]) async throws -> [ParkEntity] {
        Self.allParks().filter { identifiers.contains($0.id) }
    }

    func suggestedEntities() async throws -> [ParkEntity] {
        Self.allParks()
    }
}

struct AttractionQuery: EntityStringQuery {
    private static func entity(_ a: WaitCacheStore.CachedAttraction, in park: WaitCacheStore.CachedPark) -> AttractionEntity {
        AttractionEntity(id: a.id, name: a.name, parkName: park.name,
                         waitMinutes: a.waitMinutes, isOpen: a.isOpen)
    }

    /// Lets Siri resolve a spoken ride name that isn't an exact suggestion.
    func entities(matching string: String) async throws -> [AttractionEntity] {
        let needle = string.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return [] }
        return WaitCacheStore.loadParks().flatMap { park in
            park.attractions
                .filter {
                    $0.name.lowercased().contains(needle)
                        || (StaticData.catalogName(forAttractionId: $0.id)?.lowercased().contains(needle) ?? false)
                }
                .map { Self.entity($0, in: park) }
        }
    }

    func entities(for identifiers: [Int]) async throws -> [AttractionEntity] {
        let parks = WaitCacheStore.loadParks()
        var result: [AttractionEntity] = []
        for id in identifiers {
            for park in parks {
                if let a = park.attractions.first(where: { $0.id == id }) {
                    result.append(AttractionEntity(
                        id: a.id,
                        name: a.name,
                        parkName: park.name,
                        waitMinutes: a.waitMinutes,
                        isOpen: a.isOpen
                    ))
                }
            }
        }
        return result
    }

    func suggestedEntities() async throws -> [AttractionEntity] {
        let parks = WaitCacheStore.loadParks()
        return parks.flatMap { park in
            // Every ride, so any of them can be named in a Siri phrase
            // (single-rider lanes would only add near-duplicate names).
            park.attractions.filter { !$0.name.localizedCaseInsensitiveContains("single rider") }.map { a in
                AttractionEntity(
                    id: a.id,
                    name: a.name,
                    parkName: park.name,
                    waitMinutes: a.waitMinutes,
                    isOpen: a.isOpen
                )
            }
        }
    }
}

// MARK: - Intent: check wait

/// "Hey Siri, what's the wait for Space Mountain?"
struct CheckWaitIntent: AppIntent {
    static var title: LocalizedStringResource = "Check Wait Time"
    static var description = IntentDescription("Look up the current wait for an attraction.")

    @Parameter(title: "Attraction")
    var attraction: AttractionEntity?

    static var parameterSummary: some ParameterSummary {
        Summary("What's the wait for \(\.$attraction)?")
    }

    func perform() async throws -> some IntentResult & ProvidesDialog & ReturnsValue<String> {
        // Ask and wait for the answer; a plain dialog here would end the
        // shortcut and hand the reply to general Siri.
        let attraction: AttractionEntity
        if let chosen = self.attraction {
            attraction = chosen
        } else {
            attraction = try await $attraction.requestValue("Which attraction should I check?")
        }

        guard let data = WaitCacheStore.loadAttraction(id: attraction.id) else {
            return .result(
                value: "No live data.",
                dialog: IntentDialog("I don't have live data for \(attraction.name) yet. Open QueueBuddy once to sync.")
            )
        }

        if !data.attraction.isOpen {
            let line = "\(data.attraction.name) is currently closed at \(data.park.name)."
            return .result(value: line, dialog: IntentDialog(stringLiteral: line))
        }

        if let wait = data.attraction.waitMinutes {
            let line = wait == 0
                ? "\(data.attraction.name) is a walk-on right now."
                : "The wait for \(data.attraction.name) is \(wait) minute\(wait == 1 ? "" : "s")."
            return .result(value: line, dialog: IntentDialog(stringLiteral: line))
        }

        let line = "\(data.attraction.name) is open but its wait isn't reported right now."
        return .result(value: line, dialog: IntentDialog(stringLiteral: line))
    }
}

// MARK: - Live data for intents

enum IntentWaitData {
    /// Waits for the given parks (nil = all). Uses the shared cache when it's
    /// fresh, otherwise fetches live so Siri doesn't read out an old number.
    static func digest(parkIds: Set<Int>?) async -> WaitDigest {
        let cached = WaitCacheStore.loadParks()
        let scoped = cached.filter { parkIds?.contains($0.id) ?? true }
        let isFresh = WaitCacheStore.lastSync.map { Date().timeIntervalSince($0) < 10 * 60 } ?? false
        if isFresh, !scoped.isEmpty { return WaitDigest.fromCached(scoped) }

        let parks: [(id: Int, name: String)] = scoped.isEmpty
            ? StaticData.buildResortGroups().flatMap(\.parks)
                .filter { parkIds?.contains($0.id) ?? true }
                .map { ($0.id, $0.name) }
            : scoped.map { ($0.id, $0.name) }

        // Siri gives an intent only a few seconds. Fetch every park at once
        // under one deadline and fall back to the cache for any that miss it.
        enum Fetched { case park(Int, [Attraction]), failed, deadline }
        let live: [Int: [Attraction]] = await withTaskGroup(of: Fetched.self) { group in
            for park in parks {
                group.addTask {
                    guard let rides = try? await ThemeParkAPI.shared.fetchWaitTimes(for: park.id) else { return .failed }
                    return .park(park.id, rides)
                }
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(liveFetchDeadline))
                return .deadline
            }
            var out: [Int: [Attraction]] = [:]
            var pending = parks.count
            loop: for await result in group {
                switch result {
                case .park(let id, let rides):
                    out[id] = rides
                    pending -= 1
                case .failed:
                    pending -= 1
                case .deadline:
                    break loop
                }
                if pending == 0 { break }
            }
            group.cancelAll()
            return out
        }

        var rides: [WaitDigest.Ride] = []
        for park in parks {
            let fresh = (live[park.id] ?? []).map {
                WaitDigest.Ride(name: $0.name, parkId: park.id, parkName: park.name,
                                wait: $0.wait_time, isOpen: $0.is_open ?? true)
            }
            // A failed fetch comes back as the static roster with no waits,
            // so "no timed rides" means "use what we had", not "closed".
            let cachedRides = scoped.first(where: { $0.id == park.id }).map { WaitDigest.fromCached([$0]).rides } ?? []
            let freshHasWaits = fresh.contains { $0.isOpen && $0.wait != nil }
            let cachedHasWaits = cachedRides.contains { $0.isOpen && $0.wait != nil }
            rides += (freshHasWaits || !cachedHasWaits) ? (fresh.isEmpty ? cachedRides : fresh) : cachedRides
        }
        return WaitDigest(parks: parks, rides: rides)
    }

    static let liveFetchDeadline: Double = 6

    static func scopeName(_ digest: WaitDigest, all: Bool) -> String {
        let names = digest.parkOrder.map(\.name)
        if all || names.isEmpty { return "all parks" }
        return names.count <= 2 ? names.joined(separator: " and ") : "\(names.count) parks"
    }

    static func spoken(_ ride: WaitDigest.Ride, withPark: Bool) -> String {
        let w = ride.wait ?? 0
        let wait = w == 0 ? "a walk-on" : "\(w) minute\(w == 1 ? "" : "s")"
        return withPark ? "\(ride.name) at \(ride.parkName), \(wait)" : "\(ride.name), \(wait)"
    }
}

// MARK: - Intent: shortest waits

/// "What's short right now in QueueBuddy?" (every park) or "…at Epic Universe".
struct ShortestWaitsIntent: AppIntent {
    static var title: LocalizedStringResource = "Shortest Waits"
    static var description = IntentDescription("Find the shortest open attraction waits at a park, or across every park.")

    @Parameter(title: "Park", description: "Leave empty to check every park.")
    var park: ParkEntity?

    static var parameterSummary: some ParameterSummary {
        Summary("Shortest waits at \(\.$park)")
    }

    func perform() async throws -> some IntentResult & ProvidesDialog & ReturnsValue<String> {
        let digest = await IntentWaitData.digest(parkIds: park.map { [$0.id] })
        let scope = IntentWaitData.scopeName(digest, all: park == nil)
        let top = digest.shortest(3)
        guard !top.isEmpty else {
            let line = "No live waits for \(scope) right now. The parks may be closed."
            return .result(value: line, dialog: IntentDialog(stringLiteral: line))
        }
        let list = top.map { IntentWaitData.spoken($0, withPark: park == nil) }.joined(separator: "; ")
        let line = "Shortest waits at \(scope): \(list)."
        return .result(value: line, dialog: IntentDialog(stringLiteral: line))
    }
}

// MARK: - Intent: longest waits

/// "What's the longest wait in QueueBuddy?"
struct LongestWaitsIntent: AppIntent {
    static var title: LocalizedStringResource = "Longest Waits"
    static var description = IntentDescription("Find the longest attraction waits at a park, or across every park.")

    @Parameter(title: "Park", description: "Leave empty to check every park.")
    var park: ParkEntity?

    static var parameterSummary: some ParameterSummary {
        Summary("Longest waits at \(\.$park)")
    }

    func perform() async throws -> some IntentResult & ProvidesDialog & ReturnsValue<String> {
        let digest = await IntentWaitData.digest(parkIds: park.map { [$0.id] })
        let scope = IntentWaitData.scopeName(digest, all: park == nil)
        let top = digest.longest(3)
        guard let first = top.first else {
            let line = "No live waits for \(scope) right now. The parks may be closed."
            return .result(value: line, dialog: IntentDialog(stringLiteral: line))
        }
        let withPark = park == nil
        var line = "The longest wait at \(scope) is \(IntentWaitData.spoken(first, withPark: withPark))."
        let rest = top.dropFirst().map { IntentWaitData.spoken($0, withPark: withPark) }
        if !rest.isEmpty { line += " Then \(rest.joined(separator: "; "))." }
        return .result(value: line, dialog: IntentDialog(stringLiteral: line))
    }
}

// MARK: - Intent: ask QueueBuddy

/// "Ask QueueBuddy" → Siri asks for the question, and the answer comes from
/// the AI provider chosen in Settings, grounded on live waits for the
/// chosen parks (every park by default).
struct AskQueueBuddyIntent: AppIntent {
    static var title: LocalizedStringResource = "Ask QueueBuddy"
    static var description = IntentDescription("Ask a question about live waits across your chosen parks. Uses the AI provider set in QueueBuddy's Settings.")

    @Parameter(title: "Question", requestValueDialog: "What do you want to know?")
    var question: String

    @Parameter(title: "Parks", description: "Leave empty to include every park.")
    var parks: [ParkEntity]?

    static var parameterSummary: some ParameterSummary {
        Summary("Ask QueueBuddy \(\.$question)") {
            \.$parks
        }
    }

    func perform() async throws -> some IntentResult & ProvidesDialog & ReturnsValue<String> {
        guard AIProviderRegistry.currentIsConfigured() else {
            let line = "Set up an AI provider in QueueBuddy's Settings first. You can still ask me for the longest or shortest waits."
            return .result(value: line, dialog: IntentDialog(stringLiteral: line))
        }

        guard AIProviderRegistry.currentHasSharingConsent() else {
            let name = AIProviderRegistry.currentKind().shortName
            let line = "Open QueueBuddy's Plan tab and ask one question there first, so you can choose whether to share questions with \(name)."
            return .result(value: line, dialog: IntentDialog(stringLiteral: line))
        }

        let ids = parks.flatMap { $0.isEmpty ? nil : Set($0.map(\.id)) }
        let digest = await IntentWaitData.digest(parkIds: ids)
        var context = "[Current Context]\nParks in scope: \(digest.parkOrder.map(\.name).joined(separator: ", ")). Only mention attractions from these parks, and name the park beside each one."
        context += "\n\n" + digest.factsBlock()
        if AIProviderRegistry.currentKind() != .apple {
            context += "\n\n" + digest.rosterBlock()
        }

        let system = WaitTimeViewModel.systemPrompt + """


        This answer will be SPOKEN by Siri. Reply in at most three short sentences of plain text: no lists, headings, markdown or emoji.
        """

        do {
            // Keep the whole intent inside Siri's time limit: give the
            // model 20 s, then say so rather than letting Siri fail blankly.
            let userMessage = question
            let reply = try await withThrowingTaskGroup(of: String?.self) { group in
                group.addTask {
                    try await AIProviderRegistry.currentClient().complete(
                        systemPrompt: system,
                        contextBlock: context,
                        history: [],
                        userMessage: userMessage,
                        maxTokens: 300
                    )
                }
                group.addTask {
                    try? await Task.sleep(for: .seconds(20))
                    return nil
                }
                let first = try await group.next() ?? nil
                group.cancelAll()
                guard let first else { throw AIProviderError.network(URLError(.timedOut)) }
                return first
            }
            let spoken = reply
                .replacingOccurrences(of: "**", with: "")
                .replacingOccurrences(of: "#", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return .result(value: spoken, dialog: IntentDialog(stringLiteral: spoken))
        } catch {
            let detail = (error as? LocalizedError)?.errorDescription
            let line = ["I couldn't reach the AI right now.", detail].compactMap { $0 }.joined(separator: " ")
            return .result(value: line, dialog: IntentDialog(stringLiteral: line))
        }
    }
}

// MARK: - App Shortcut surface

// MARK: - Intent: next Lightning Lane

/// "When's my next Lightning Lane in QueueBuddy?"
struct NextLightningLaneIntent: AppIntent {
    static var title: LocalizedStringResource = "Next Lightning Lane"
    static var description = IntentDescription("Hear the next Lightning Lane return window you saved in QueueBuddy.")

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog & ReturnsValue<String> {
        let now = Date()
        let line = LightningLaneBooking.spokenSummary(LightningLaneStore.shared.active(at: now), now: now)
        return .result(value: line, dialog: IntentDialog(stringLiteral: line))
    }
}

struct QueueBuddyShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: CheckWaitIntent(),
            phrases: [
                "What's the wait for \(\.$attraction) in \(.applicationName)?",
                "Check \(.applicationName) for \(\.$attraction)",
                "How long is the line for \(\.$attraction) in \(.applicationName)?"
            ],
            shortTitle: "Check Wait",
            systemImageName: "clock.arrow.circlepath"
        )
        AppShortcut(
            intent: ShortestWaitsIntent(),
            phrases: [
                "Shortest waits at \(\.$park) in \(.applicationName)",
                "Shortest wait times at \(\.$park) in \(.applicationName)",
                "What's the shortest wait at \(\.$park) in \(.applicationName)?",
                "What's short at \(\.$park) in \(.applicationName)?",
                "What's the shortest wait in \(.applicationName)?",
                "Shortest waits in \(.applicationName)"
            ],
            shortTitle: "Shortest Waits",
            systemImageName: "arrow.down.right"
        )
        AppShortcut(
            intent: LongestWaitsIntent(),
            phrases: [
                "What's the longest wait in \(.applicationName)?",
                "Longest waits in \(.applicationName)",
                "What's the longest wait at \(\.$park) in \(.applicationName)?",
                "Longest waits at \(\.$park) in \(.applicationName)",
                "Longest wait times at \(\.$park) in \(.applicationName)"
            ],
            shortTitle: "Longest Waits",
            systemImageName: "arrow.up.right"
        )
        AppShortcut(
            intent: NextLightningLaneIntent(),
            phrases: [
                "When's my next Lightning Lane in \(.applicationName)?",
                "What's my next Lightning Lane in \(.applicationName)?",
                "My Lightning Lanes in \(.applicationName)",
                "Next Lightning Lane in \(.applicationName)"
            ],
            shortTitle: "Next Lightning Lane",
            systemImageName: "bolt.fill"
        )
        AppShortcut(
            intent: AskQueueBuddyIntent(),
            phrases: [
                "Ask \(.applicationName)",
                "Ask \(.applicationName) a question",
                "Ask \(.applicationName) about the parks"
            ],
            shortTitle: "Ask QueueBuddy",
            systemImageName: "sparkles"
        )
    }
}
