import SwiftUI

// The Parks list ships in alphabetical order. This stores the user's own
// order for the resorts and for the parks inside each one, and the sheet
// for changing it.

enum ParkOrder {
    private static let resortKey = "qb.settings.resortOrder"
    private static let parkKey = "qb.settings.parkOrder"

    static var isCustomized: Bool {
        UserDefaults.standard.object(forKey: resortKey) != nil
            || UserDefaults.standard.object(forKey: parkKey) != nil
    }

    /// Re-sorts `groups` to the saved order. Resorts or parks the saved
    /// order has never seen keep their place after the known ones.
    static func apply(to groups: [ResortGroup], defaults: UserDefaults = .standard) -> [ResortGroup] {
        let resorts = defaults.stringArray(forKey: resortKey) ?? []
        let parks = (defaults.array(forKey: parkKey) as? [Int]) ?? []
        return sorted(groups, resortOrder: resorts, parkOrder: parks)
    }

    static func sorted(_ groups: [ResortGroup], resortOrder: [String], parkOrder: [Int]) -> [ResortGroup] {
        func rank<T: Equatable>(_ value: T, in order: [T]) -> Int {
            order.firstIndex(of: value) ?? Int.max
        }
        return stableSort(groups) { rank($0.name, in: resortOrder) }
            .map { group in
                ResortGroup(name: group.name,
                            parks: stableSort(group.parks) { rank($0.id, in: parkOrder) })
            }
    }

    static func save(_ groups: [ResortGroup], defaults: UserDefaults = .standard) {
        defaults.set(groups.map(\.name), forKey: resortKey)
        defaults.set(groups.flatMap(\.parks).map(\.id), forKey: parkKey)
    }

    static func reset(defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: resortKey)
        defaults.removeObject(forKey: parkKey)
    }

    private static func stableSort<T>(_ items: [T], by rank: (T) -> Int) -> [T] {
        items.enumerated()
            .sorted { a, b in
                let ra = rank(a.element), rb = rank(b.element)
                return ra != rb ? ra < rb : a.offset < b.offset
            }
            .map(\.element)
    }
}

extension WaitTimeViewModel {
    /// Adopts a new park order and remembers it.
    func setParkOrder(_ groups: [ResortGroup]) {
        ParkOrder.save(groups)
        resortGroups = groups
        updateSharedCache()
    }

    /// Back to the alphabetical order the app ships with.
    func resetParkOrder() {
        ParkOrder.reset()
        resortGroups = StaticData.buildResortGroups()
        updateSharedCache()
    }
}

/// Drag-to-reorder sheet for the resorts and their parks.
struct ParkOrderView: View {
    @EnvironmentObject private var viewModel: WaitTimeViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var canReset = ParkOrder.isCustomized

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(viewModel.resortGroups, id: \.name) { group in
                        Text(group.name)
                            .font(DB.heading(15, weight: .medium))
                            .foregroundStyle(DB.text)
                    }
                    .onMove { from, to in
                        var groups = viewModel.resortGroups
                        groups.move(fromOffsets: from, toOffset: to)
                        commit(groups)
                    }
                    .listRowBackground(DB.card)
                } header: {
                    Text("Resorts")
                } footer: {
                    Text("Drag the handles to put the resort and parks you visit most at the top.")
                }

                ForEach(viewModel.resortGroups, id: \.name) { group in
                    Section(group.name) {
                        ForEach(group.parks) { park in
                            HStack(spacing: 12) {
                                ParkGlyph(parkId: park.id, tint: DB.accent(for: park.id), size: 20)
                                    .frame(width: 26)
                                Text(park.name)
                                    .font(DB.heading(15, weight: .medium))
                                    .foregroundStyle(DB.text)
                            }
                        }
                        .onMove { from, to in
                            var parks = group.parks
                            parks.move(fromOffsets: from, toOffset: to)
                            commit(viewModel.resortGroups.map {
                                $0.name == group.name ? ResortGroup(name: $0.name, parks: parks) : $0
                            })
                        }
                        .listRowBackground(DB.card)
                    }
                }
            }
            .environment(\.editMode, .constant(.active))
            .scrollContentBackground(.hidden)
            .background(DB.bg.ignoresSafeArea())
            .navigationTitle("Park Order")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Reset") {
                        viewModel.resetParkOrder()
                        canReset = false
                    }
                    .disabled(!canReset)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .foregroundStyle(DB.text)
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private func commit(_ groups: [ResortGroup]) {
        viewModel.setParkOrder(groups)
        canReset = true
    }
}
