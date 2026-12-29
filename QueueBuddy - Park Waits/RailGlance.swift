import SwiftUI
import UIKit

// On the iPhone Duo's cover screen the system puts the tab bar in a rail
// down the trailing edge, under the clock. The strip between the two is
// otherwise empty, so it carries a small live readout: the open park's
// code, average wait and open-ride count (or every park's, on the list).

struct RailGlance: View {
    @EnvironmentObject var viewModel: WaitTimeViewModel
    @Environment(\.railBackScope) private var scope
    /// Height of the strip between the status items and the tab rail.
    var height: CGFloat = 160

    private var parkIds: [Int] {
        if let id = viewModel.activeParkId { return [id] }
        return viewModel.resortGroups.flatMap(\.parks).map(\.id)
    }

    private var rides: [Attraction] {
        parkIds.flatMap { viewModel.attractionsByPark[$0] ?? [] }
            .filter { !$0.name.localizedCaseInsensitiveContains("single rider") }
    }

    private var accent: Color {
        viewModel.activeParkId.map { DB.accent(for: $0) } ?? DB.amber
    }

    var body: some View {
        let canGoBack = RailBackStack.shared.canGoBack(scope: scope)
        VStack(spacing: 8) {
            // With the back button showing there is only room for two
            // readings; the longest wait is the one to drop.
            card(compact: canGoBack)
            if canGoBack {
                backButton
                    .transition(.scale(scale: 0.6).combined(with: .opacity))
            }
        }
        .frame(height: height, alignment: canGoBack ? .bottom : .center)
        .animation(.easeInOut(duration: 0.2), value: canGoBack)
    }

    private var backButton: some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            RailBackStack.shared.goBack(scope: scope)
        } label: {
            Image(systemName: "chevron.left")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(DB.text)
                .frame(width: RailGlanceLayout.width, height: 42)
                .background(DB.card2, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(accent.opacity(0.45)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Back")
        .accessibilityIdentifier("railBackButton")
    }

    private func card(compact: Bool) -> some View {
        let open = rides.filter { $0.is_open == true }
        let waits = open.compactMap(\.wait_time)
        let average = waits.isEmpty ? nil : waits.reduce(0, +) / waits.count
        let longest = waits.max()

        return VStack(spacing: compact ? 5 : 7) {
            MonoLabel(text: viewModel.activeParkId.map { DB.terminalCode(for: $0) } ?? "ALL",
                      color: accent, tracking: 2, size: 11)
            stat(average.map(String.init) ?? "--", "AVG")
            if !compact { stat(longest.map(String.init) ?? "--", "MAX") }
            stat("\(open.count)", "OPEN")
        }
        .padding(.vertical, compact ? 8 : 10)
        .frame(maxWidth: .infinity)
        .background(DB.card, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(DB.line))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            "\(viewModel.activeParkId == nil ? "All parks" : "This park"): "
            + "average wait \(average.map { "\($0) minutes" } ?? "unknown"), "
            + "longest \(longest.map { "\($0) minutes" } ?? "unknown"), \(open.count) open"
        )
    }

    private func stat(_ value: String, _ label: String) -> some View {
        VStack(spacing: 1) {
            Text(value)
                .font(DB.monoNumeral(18))
                .foregroundStyle(DB.text)
                .minimumScaleFactor(0.6)
                .lineLimit(1)
                .contentTransition(.numericText())
            MonoLabel(text: label, color: DB.muted, tracking: 1.5, size: 9)
        }
    }
}

extension View {
    /// Shows `RailGlance` in the trailing strip when the system tab rail is
    /// there (a wide trailing safe-area inset on a portrait phone screen).
    func railGlance() -> some View {
        overlay {
            GeometryReader { geo in
                let inset = geo.safeAreaInsets.trailing
                let height = geo.size.height + geo.safeAreaInsets.top + geo.safeAreaInsets.bottom
                if inset >= 70, height > geo.size.width {
                    let strip = RailGlanceLayout.strip(height: height)
                    RailGlance(height: strip.height)
                        .frame(width: RailGlanceLayout.width)
                        .position(x: geo.size.width + inset - RailGlanceLayout.railCenterFromEdge,
                                  y: strip.midY - geo.safeAreaInsets.top)
                        .transition(.opacity)
                }
            }
        }
    }
}

enum RailGlanceLayout {
    static let width: CGFloat = 62
    /// The system rail's centre line, measured from the screen's trailing edge.
    static let railCenterFromEdge: CGFloat = 48

    /// The free strip in the rail column, in screen coordinates. It starts
    /// below the clock, the signal ring and the Dynamic Island (which grows
    /// to about 222pt when it holds an activity) and ends above the tab rail.
    static func strip(height: CGFloat) -> (midY: CGFloat, height: CGFloat) {
        let top: CGFloat = 230
        let bottom = height - 294
        let h = max(bottom - top, 110)
        return (bottom - h / 2, h)
    }
}
