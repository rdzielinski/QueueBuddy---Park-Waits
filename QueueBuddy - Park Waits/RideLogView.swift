import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// Pushed from the Favorites tab to open the personal-bests screen.
enum RideLogRoute: Hashable {
    case bests
}

// MARK: - Ride page card

/// "Your rides" block on a ride's page: the personal best, the "Rode it"
/// button that logs a ride at the posted wait, and the alert that follows
/// the best.
struct RideLogCard: View {
    let attraction: Attraction
    let accent: Color

    @EnvironmentObject private var viewModel: WaitTimeViewModel
    @ObservedObject private var log = RideLogStore.shared

    /// The ride logged from this page just now, so it can be undone.
    @State private var justLogged: RideLogResult?
    @State private var sheet: EntrySheet?

    private enum EntrySheet: Identifiable {
        case new
        case edit(RideLogEntry)
        var id: String {
            switch self {
            case .new: return "new"
            case .edit(let entry): return entry.id.uuidString
            }
        }
    }

    private var best: PersonalBest? { log.best(for: attraction.id) }

    /// The posted wait, when the ride is open and has one.
    private var postedWait: Int? {
        attraction.is_open == false ? nil : attraction.wait_time
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            MonoLabel(text: "→ YOUR RIDES", color: DB.muted)

            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top, spacing: 12) {
                    summary
                    Spacer(minLength: 8)
                    rodeItButton
                }
                if let line = standingLine {
                    Text(line)
                        .font(DB.mono(11, weight: .bold))
                        .tracking(1.2)
                        .foregroundStyle(DB.green)
                        .accessibilityIdentifier("rideLog.standing")
                }
                if let result = justLogged {
                    loggedLine(result)
                }
                if let best, RideLogStore.alertThreshold(forBest: best.waitMinutes) != nil {
                    alertButton(best: best)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(DB.card)
                    .overlay(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .stroke(Color.white.opacity(0.05), lineWidth: 1)
                    )
            )
        }
        .sheet(item: $sheet) { mode in
            switch mode {
            case .new:
                RideLogEntrySheet(attractionName: attraction.name, title: "LOG A RIDE",
                                  initialMinutes: postedWait ?? 30) { minutes in
                    record(minutes)
                }
            case .edit(let entry):
                RideLogEntrySheet(attractionName: attraction.name, title: "CHANGE THE WAIT",
                                  initialMinutes: entry.waitMinutes) { minutes in
                    log.update(id: entry.id, waitMinutes: minutes)
                    if let current = justLogged, current.entry.id == entry.id {
                        var corrected = current.entry
                        corrected.waitMinutes = minutes
                        justLogged = RideLogResult(entry: corrected, previousBest: current.previousBest)
                    }
                    viewModel.refreshPersonalBestAlerts()
                }
            }
        }
    }

    @ViewBuilder
    private var summary: some View {
        VStack(alignment: .leading, spacing: 4) {
            MonoLabel(text: "PERSONAL BEST", color: DB.muted, tracking: 1.5, size: 10)
            if let best {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("\(best.waitMinutes)")
                        .font(DB.monoNumeral(34))
                        .foregroundStyle(DB.text)
                    Text("MIN")
                        .font(DB.mono(12, weight: .semibold))
                        .tracking(1.5)
                        .foregroundStyle(DB.muted)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Personal best \(best.waitMinutes) minutes")
                .accessibilityIdentifier("rideLog.best")
                Text(bestMeta(best))
                    .font(DB.mono(10))
                    .tracking(1.2)
                    .foregroundStyle(DB.muted)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("No rides logged yet")
                    .font(DB.heading(15, weight: .medium))
                    .foregroundStyle(DB.text)
                Text("Tap Rode it after you ride. Your lowest wait becomes your personal best.")
                    .font(.system(size: 12))
                    .foregroundStyle(DB.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func bestMeta(_ best: PersonalBest) -> String {
        let rides = best.rideCount == 1 ? "1 RIDE" : "\(best.rideCount) RIDES"
        let day = best.carriedOver ? RideLogEntry.carriedOverLabel : RideLogEntry.dayLabel(for: best.date)
        return "SET \(day) · \(rides)"
    }

    private var rodeItButton: some View {
        Button {
            if let wait = postedWait {
                record(wait)
            } else {
                // No posted wait to save (closed, or a show): ask for it.
                sheet = .new
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "checkmark")
                    .font(.system(size: 12, weight: .bold))
                Text("Rode it")
                    .font(DB.heading(14, weight: .semibold))
            }
            .foregroundStyle(Color(hex: 0x0A0B0D))
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(accent))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("rideLog.rodeIt")
        .accessibilityLabel(postedWait.map { "Log a ride on \(attraction.name) at \($0) minutes" }
                            ?? "Log a ride on \(attraction.name)")
    }

    private var standingLine: String? {
        switch log.standing(for: attraction) {
        case .beats(let minutes): return "▼ \(minutes) MIN UNDER YOUR BEST RIGHT NOW"
        case .matches:            return "= MATCHES YOUR BEST RIGHT NOW"
        case nil:                 return nil
        }
    }

    private func loggedLine(_ result: RideLogResult) -> some View {
        let text: String
        if result.isFirstRide {
            text = "LOGGED AT \(result.entry.waitMinutes) MIN · THE ONE TO BEAT"
        } else if result.isNewBest, let was = result.previousBest {
            text = "NEW PERSONAL BEST · \(result.entry.waitMinutes) MIN (WAS \(was))"
        } else {
            text = "LOGGED AT \(result.entry.waitMinutes) MIN · BEST STAYS \(result.previousBest ?? result.entry.waitMinutes)"
        }
        return HStack(spacing: 10) {
            Text(text)
                .font(DB.mono(10, weight: .bold))
                .tracking(1.2)
                .foregroundStyle(result.isNewBest ? DB.green : DB.amber)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("rideLog.logged")
            Spacer(minLength: 4)
            smallAction("CHANGE") { sheet = .edit(result.entry) }
            smallAction("UNDO") {
                log.remove(id: result.entry.id)
                justLogged = nil
                viewModel.refreshPersonalBestAlerts()
                haptic(.light)
            }
            .accessibilityIdentifier("rideLog.undo")
        }
    }

    private func smallAction(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(DB.mono(10, weight: .bold))
                .tracking(1.2)
                .foregroundStyle(DB.text)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Capsule().fill(Color.white.opacity(0.08)))
        }
        .buttonStyle(.plain)
    }

    private func alertButton(best: PersonalBest) -> some View {
        let following = viewModel.alertFollowsPersonalBest(for: attraction.id)
        return Button {
            if following {
                viewModel.removeNotification(for: attraction.id)
            } else {
                viewModel.addPersonalBestAlert(for: attraction)
            }
            haptic(.light)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: following ? "bell.fill" : "bell")
                    .font(.system(size: 12, weight: .semibold))
                Text(following ? "ALERTING WHEN IT BEATS \(best.waitMinutes) MIN"
                               : "ALERT ME WHEN IT BEATS \(best.waitMinutes) MIN")
                    .font(DB.mono(10, weight: .bold))
                    .tracking(1.2)
                Spacer(minLength: 0)
            }
            .foregroundStyle(following ? DB.amber : DB.text)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.white.opacity(0.05))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(following ? DB.amber.opacity(0.45) : Color.white.opacity(0.08), lineWidth: 1)
                    )
            )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("rideLog.alert")
        .accessibilityLabel(following
            ? "Remove the alert for beating your best on \(attraction.name)"
            : "Alert me when \(attraction.name) drops below \(best.waitMinutes) minutes")
    }

    private func record(_ minutes: Int) {
        let result = log.log(attractionId: attraction.id, attractionName: attraction.name, waitMinutes: minutes)
        justLogged = result
        viewModel.refreshPersonalBestAlerts()
        #if canImport(UIKit)
        UINotificationFeedbackGenerator().notificationOccurred(result.isNewBest ? .success : .warning)
        #endif
    }

    private func haptic(_ style: UIImpactFeedbackGenerator.FeedbackStyle) {
        #if canImport(UIKit)
        UIImpactFeedbackGenerator(style: style).impactOccurred()
        #endif
    }
}

// MARK: - Wait entry sheet

/// Asks for the wait on a ride being logged (or corrected).
struct RideLogEntrySheet: View {
    @Environment(\.dismiss) private var dismiss
    let attractionName: String
    let title: String
    let onSave: (Int) -> Void
    @State private var minutes: Double

    init(attractionName: String, title: String, initialMinutes: Int, onSave: @escaping (Int) -> Void) {
        self.attractionName = attractionName
        self.title = title
        self.onSave = onSave
        _minutes = State(initialValue: Double(min(180, max(0, initialMinutes))))
    }

    var body: some View {
        NavigationStack {
            ZStack {
                DB.bg.ignoresSafeArea()
                VStack(alignment: .leading, spacing: 20) {
                    MonoLabel(text: title, color: DB.amber)
                    Text(attractionName)
                        .font(DB.displayTitle(24))
                        .foregroundStyle(DB.text)
                        .tracking(-0.4)

                    VStack(spacing: 16) {
                        FlapDigits(value: Int(minutes), size: 72, tone: DB.amber, label: "MIN")
                            .frame(maxWidth: .infinity)
                        Slider(value: $minutes, in: 0...180, step: 5)
                            .tint(DB.amber)
                        MonoLabel(text: "THE POSTED WAIT WHEN YOU GOT IN LINE", color: DB.dim, tracking: 1.5, size: 10)
                    }
                    .padding(20)
                    .frame(maxWidth: .infinity)
                    .background(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .fill(DB.card)
                            .overlay(
                                RoundedRectangle(cornerRadius: 18, style: .continuous)
                                    .stroke(Color.white.opacity(0.05), lineWidth: 1)
                            )
                    )

                    Button {
                        onSave(Int(minutes))
                        dismiss()
                    } label: {
                        Text("Save")
                            .font(DB.heading(16, weight: .semibold))
                            .foregroundStyle(Color(hex: 0x0A0B0D))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(DB.amber))
                    }
                    .buttonStyle(.plain)

                    Spacer()
                }
                .padding(.horizontal, 20)
                .padding(.top, 16)
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.foregroundStyle(DB.muted)
                }
            }
        }
    }
}

// MARK: - Favorites tab entry

/// Row on the Favorites tab that opens the personal-bests screen.
struct PersonalBestsEntryCard: View {
    @EnvironmentObject private var viewModel: WaitTimeViewModel
    @ObservedObject private var log = RideLogStore.shared

    private var beatableNow: Int {
        viewModel.attractionsByPark.values
            .flatMap { $0 }
            .filter { if case .beats = log.standing(for: $0) { return true } else { return false } }
            .count
    }

    private var subtitle: String {
        guard !log.entries.isEmpty else { return "LOG RIDES WITH RODE IT ON ANY RIDE PAGE" }
        let rides = log.entries.count == 1 ? "1 RIDE LOGGED" : "\(log.entries.count) RIDES LOGGED"
        let beatable = beatableNow
        return beatable > 0 ? "\(rides) · \(beatable) UNDER YOUR BEST NOW" : rides
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "medal.fill")
                .font(.system(size: 15))
                .foregroundStyle(DB.amber)
                .frame(width: 34, height: 34)
                .background(Circle().fill(DB.amber.opacity(0.12)))
            VStack(alignment: .leading, spacing: 3) {
                Text("Personal bests")
                    .font(DB.heading(15, weight: .medium))
                    .foregroundStyle(DB.text)
                Text(subtitle)
                    .font(DB.mono(10))
                    .tracking(1.2)
                    .foregroundStyle(beatableNow > 0 ? DB.green : DB.muted)
                    .lineLimit(2)
            }
            Spacer(minLength: 8)
            Text("→")
                .font(DB.mono(14, weight: .bold))
                .foregroundStyle(DB.muted)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(DB.card)
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(Color.white.opacity(0.06), lineWidth: 1)
                )
        )
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Personal bests, \(subtitle.lowercased())")
        .accessibilityIdentifier("personalBestsEntry")
    }
}

// MARK: - Personal bests screen

/// Every ride with a personal best (rides the user can beat right now
/// first), then the log itself, where a ride can be deleted.
struct RideLogView: View {
    @EnvironmentObject private var viewModel: WaitTimeViewModel
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var log = RideLogStore.shared

    private struct BestRow: Identifiable {
        let best: PersonalBest
        let live: Attraction?
        let standing: PersonalBestStanding?
        var id: Int { best.attractionId }

        /// Beatable rides first (biggest margin first), then ties, then the rest.
        var rank: Int {
            switch standing {
            case .beats(let minutes): return -1000 - minutes
            case .matches:            return -1
            case nil:                 return 0
            }
        }
    }

    private var rows: [BestRow] {
        let live = Dictionary(
            viewModel.attractionsByPark.values.flatMap { $0 }.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        return log.bests.values
            .map { best in
                let attraction = live[best.attractionId]
                return BestRow(best: best, live: attraction, standing: attraction.flatMap { log.standing(for: $0) })
            }
            .sorted { a, b in
                a.rank != b.rank ? a.rank < b.rank : a.best.attractionName < b.best.attractionName
            }
    }

    private var recent: [RideLogEntry] { Array(log.recent.prefix(40)) }

    var body: some View {
        ZStack {
            DB.bg.ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    navRow
                        .padding(.horizontal, 14)
                        .padding(.top, 8)
                    header

                    if log.entries.isEmpty {
                        emptyState.padding(.top, 30)
                    } else {
                        bestsSection
                        recentSection
                    }
                    Color.clear.frame(height: 24)
                }
            }
        }
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
        .swipeBackEnabled()
        .railBack { dismiss() }
    }

    private var navRow: some View {
        HStack {
            Button { dismiss() } label: {
                HStack(spacing: 6) {
                    Text("‹")
                    Text("FAVORITES").tracking(1.5)
                }
                .font(DB.mono(12))
                .foregroundStyle(DB.muted)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(
                    Capsule().fill(Color.white.opacity(0.05))
                        .overlay(Capsule().stroke(Color.white.opacity(0.08), lineWidth: 1))
                )
            }
            .buttonStyle(.plain)
            Spacer()
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            MonoLabel(text: log.entries.count == 1 ? "1 RIDE LOGGED" : "\(log.entries.count) RIDES LOGGED",
                      color: DB.muted)
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text("Personal bests")
                    .font(DB.displayTitle(30))
                    .foregroundStyle(DB.text)
                    .tracking(-0.8)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Text(".")
                    .font(DB.displayTitle(30))
                    .foregroundStyle(DB.amber)
            }
        }
        .padding(.horizontal, 20)
    }

    private var bestsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            MonoLabel(text: "→ YOUR BEST WAIT PER RIDE", color: DB.muted, tracking: 1.5, size: 10)
                .padding(.horizontal, 20)
            VStack(spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                    Group {
                        if let live = row.live {
                            NavigationLink(value: live) { bestRow(row) }
                                .buttonStyle(.pressable)
                        } else {
                            bestRow(row)
                        }
                    }
                    if index < rows.count - 1 {
                        Rectangle().fill(DB.line).frame(height: 1)
                    }
                }
            }
            .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(DB.card))
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(Color.white.opacity(0.05), lineWidth: 1)
            )
            .padding(.horizontal, 16)
        }
    }

    private func bestRow(_ row: BestRow) -> some View {
        let best = row.best
        let rides = best.rideCount == 1 ? "1 RIDE" : "\(best.rideCount) RIDES"
        return HStack(spacing: 12) {
            AttractionGlyph(attractionId: best.attractionId, attractionType: row.live?.type, tint: DB.amber, size: 26)
            VStack(alignment: .leading, spacing: 3) {
                Text(row.live?.name ?? best.attractionName)
                    .font(DB.heading(15, weight: .medium))
                    .foregroundStyle(DB.text)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    if case .beats = row.standing { PersonalBestBadge() }
                    // The ride count is dropped when the row is too
                    // narrow for it (the Duo's cover screen).
                    ViewThatFits(in: .horizontal) {
                        Text("BEST \(best.waitMinutes) MIN · \(rides)")
                        Text("BEST \(best.waitMinutes) MIN")
                    }
                    .font(DB.mono(10))
                    .tracking(1.2)
                    .foregroundStyle(DB.muted)
                    .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            if let live = row.live {
                WaitChip(wait: live.wait_time, isOpen: live.is_open ?? true, status: live.status)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(bestRowLabel(row))
        .accessibilityIdentifier("personalBest.\(best.attractionId)")
    }

    private func bestRowLabel(_ row: BestRow) -> String {
        var parts = [row.live?.name ?? row.best.attractionName, "personal best \(row.best.waitMinutes) minutes"]
        if let wait = row.live?.wait_time, row.live?.is_open != false { parts.append("now \(wait) minutes") }
        switch row.standing {
        case .beats(let minutes): parts.append("\(minutes) minutes under your best")
        case .matches:            parts.append("matches your best")
        case nil:                 break
        }
        return parts.joined(separator: ", ")
    }

    private var recentSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                MonoLabel(text: "→ RIDE LOG", color: DB.muted, tracking: 1.5, size: 10)
                Spacer()
                MonoLabel(text: "SWIPE LEFT TO DELETE", color: DB.dim, tracking: 1.2, size: 9)
            }
            .padding(.horizontal, 20)
            VStack(spacing: 0) {
                ForEach(Array(recent.enumerated()), id: \.element.id) { index, entry in
                    SwipeToDeleteRow {
                        log.remove(id: entry.id)
                        viewModel.refreshPersonalBestAlerts()
                    } content: {
                        logRow(entry)
                    }
                    if index < recent.count - 1 {
                        Rectangle().fill(DB.line).frame(height: 1)
                    }
                }
            }
            .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(DB.card))
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(Color.white.opacity(0.05), lineWidth: 1)
            )
            .padding(.horizontal, 16)
        }
    }

    private func logRow(_ entry: RideLogEntry) -> some View {
        let isBest = log.best(for: entry.attractionId).map {
            $0.waitMinutes == entry.waitMinutes && $0.date == entry.date
        } ?? false
        let when: String
        if entry.carriedOver == true {
            when = "SAVED \(RideLogEntry.carriedOverLabel)"
        } else {
            let time = UserPreferences.timeFormatter().string(from: entry.date).uppercased()
            when = "\(RideLogEntry.dayLabel(for: entry.date)) · \(time)"
        }
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(entry.attractionName)
                    .font(DB.heading(14, weight: .medium))
                    .foregroundStyle(DB.text)
                    .lineLimit(1)
                Text(when)
                    .font(DB.mono(10))
                    .tracking(1.2)
                    .foregroundStyle(DB.muted)
            }
            Spacer(minLength: 8)
            if isBest {
                Image(systemName: "medal.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(DB.amber)
                    .accessibilityHidden(true)
            }
            Text("\(entry.waitMinutes) MIN")
                .font(DB.mono(12, weight: .bold))
                .tracking(1.2)
                .foregroundStyle(isBest ? DB.amber : DB.text)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(entry.attractionName), \(entry.waitMinutes) minutes, \(when.lowercased())\(isBest ? ", your best" : "")")
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            Image(systemName: "medal")
                .font(.system(size: 30))
                .foregroundStyle(DB.amber.opacity(0.7))
            MonoLabel(text: "NO RIDES LOGGED YET", color: DB.muted)
            Text("Open any ride and tap Rode it after you ride. The lowest wait you log for a ride becomes your personal best.")
                .font(.system(size: 13))
                .foregroundStyle(DB.muted)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 40)
        }
        .padding(.vertical, 40)
        .frame(maxWidth: .infinity)
    }
}
