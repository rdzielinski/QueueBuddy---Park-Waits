import SwiftUI

// Pushed screens hide the navigation bar and draw their own back control
// at the top-left, which is a long reach when the Duo's cover screen is
// held in the right hand. Each pushed screen registers its "go back" here
// so the trailing rail can offer a second back button beside the tab bar.

@MainActor
@Observable
final class RailBackStack {
    static let shared = RailBackStack()

    private struct Entry {
        let id: UUID
        let scope: Int
        let action: () -> Void
    }

    private var entries: [Entry] = []

    func canGoBack(scope: Int) -> Bool {
        entries.contains { $0.scope == scope }
    }

    /// Runs the most recently shown screen's back action for this tab.
    func goBack(scope: Int) {
        entries.last { $0.scope == scope }?.action()
    }

    fileprivate func register(id: UUID, scope: Int, action: @escaping () -> Void) {
        entries.removeAll { $0.id == id }
        entries.append(Entry(id: id, scope: scope, action: action))
    }

    fileprivate func unregister(id: UUID) {
        entries.removeAll { $0.id == id }
    }
}

private struct RailBackScopeKey: EnvironmentKey {
    static let defaultValue = 0
}

extension EnvironmentValues {
    /// Which tab a screen belongs to, so one tab's pushed screen never
    /// shows a back button over another tab.
    var railBackScope: Int {
        get { self[RailBackScopeKey.self] }
        set { self[RailBackScopeKey.self] = newValue }
    }
}

private struct RailBackModifier: ViewModifier {
    let enabled: Bool
    let action: () -> Void
    @Environment(\.railBackScope) private var scope
    @State private var id = UUID()

    func body(content: Content) -> some View {
        content
            .onAppear {
                if enabled { RailBackStack.shared.register(id: id, scope: scope, action: action) }
            }
            .onDisappear { RailBackStack.shared.unregister(id: id) }
            .onChange(of: enabled) { _, isEnabled in
                if isEnabled {
                    RailBackStack.shared.register(id: id, scope: scope, action: action)
                } else {
                    RailBackStack.shared.unregister(id: id)
                }
            }
    }
}

extension View {
    /// Offers `action` as the rail's back button while this screen shows.
    func railBack(enabled: Bool = true, _ action: @escaping () -> Void) -> some View {
        modifier(RailBackModifier(enabled: enabled, action: action))
    }
}

// MARK: - Active park

/// Marks `parkId` as the park on screen (rail readout, tab tint) for as
/// long as this screen is the visible one. When one screen is pushed over
/// another, the outgoing screen's disappear can land after the incoming
/// screen's appear, so the visible screen re-asserts its claim.
private struct ActiveParkClaim: ViewModifier {
    let parkId: Int?
    @EnvironmentObject private var viewModel: WaitTimeViewModel
    @State private var isVisible = false

    func body(content: Content) -> some View {
        content
            .onAppear {
                isVisible = true
                if let parkId { viewModel.activeParkId = parkId }
            }
            .onDisappear {
                isVisible = false
                if let parkId, viewModel.activeParkId == parkId { viewModel.activeParkId = nil }
            }
            .onChange(of: viewModel.activeParkId) { _, current in
                if isVisible, let parkId, current != parkId { viewModel.activeParkId = parkId }
            }
            .onChange(of: parkId) { _, new in
                if isVisible, let new { viewModel.activeParkId = new }
            }
    }
}

extension View {
    func claimsActivePark(_ parkId: Int?) -> some View {
        modifier(ActiveParkClaim(parkId: parkId))
    }
}
