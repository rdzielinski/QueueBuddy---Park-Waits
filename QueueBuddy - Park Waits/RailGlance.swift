import SwiftUI

// On the iPhone Duo's cover screen the system puts the tab bar in a rail
// down the trailing edge, under the clock. The strip between the two is
// otherwise empty, so it carries a small live readout: the open park's
// code, average wait and open-ride count (or every park's, on the list).

struct RailGlance: View {
    @EnvironmentObject var viewModel: WaitTimeViewModel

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
        let open = rides.filter { $0.is_open == true }
        let waits = open.compactMap(\.wait_time)
        let average = waits.isEmpty ? nil : waits.reduce(0, +) / waits.count
        let longest = waits.max()

        VStack(spacing: 10) {
            MonoLabel(text: viewModel.activeParkId.map { DB.terminalCode(for: $0) } ?? "ALL",
                      color: accent, tracking: 2, size: 11)
            stat(average.map(String.init) ?? "--", "AVG")
            stat(longest.map(String.init) ?? "--", "MAX")
            stat("\(open.count)", "OPEN")
        }
        .padding(.vertical, 12)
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
                .font(DB.monoNumeral(20))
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
                    RailGlance()
                        .frame(width: RailGlanceLayout.width)
                        .position(x: geo.size.width + inset - RailGlanceLayout.railCenterFromEdge, y: RailGlanceLayout.centerY(height: height) - geo.safeAreaInsets.top)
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

    /// Midpoint of the gap between the status items at the top of the rail
    /// column and the tab rail anchored at its bottom.
    static func centerY(height: CGFloat) -> CGFloat {
        let statusBottom: CGFloat = 160
        let railTop = height - 290
        return (statusBottom + railTop) / 2
    }
}
