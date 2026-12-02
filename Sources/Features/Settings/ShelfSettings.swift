import SwiftUI

/// Show/hide and reorder shelves. Select toggles a shelf; press and hold
/// (or Play/Pause) lifts it, up/down moves it, Select puts it down.
struct ShelfArrangeList<Footer: View>: View {
    let title: String
    let hint: String
    @Binding var entries: [ShelfEntry]
    let name: (String) -> String
    var badge: (String) -> String? = { _ in nil }
    let save: ([ShelfEntry]) -> Void
    var reset: (() -> Void)? = nil
    /// Rows that Play/Pause removes while lifted (custom music shelves).
    var removable: (String) -> Bool = { _ in false }
    var remove: ((String) -> Void)? = nil
    @ViewBuilder var footer: Footer
    @State private var lifted: String?
    @State private var skipTap: String?
    @FocusState private var focus: String?

    var body: some View {
        SettingsLayout(title: title) {
            ForEach(entries) { entry in
                let isLifted = lifted == entry.id
                let state = L(entry.enabled ? "On" : "Off")
                let canRemove = remove != nil && removable(entry.id)
                SettingsRow(title: name(entry.id),
                            icon: isLifted ? "arrow.up.arrow.down" : "line.3.horizontal",
                            value: isLifted && canRemove ? L("Play/Pause to remove")
                                : badge(entry.id).map { $0 + " · " + state } ?? state,
                            lifted: isLifted, dimmed: !entry.enabled) {
                    if skipTap == entry.id { skipTap = nil; return }
                    if isLifted { lifted = nil } else { toggle(entry.id) }
                }
                .focused($focus, equals: entry.id)
                .accessibilityIdentifier("settings.shelf." + entry.id)
                .accessibilityValue(state)
                .accessibilityAction(named: L("Move")) { lift(entry.id) }
                .onPlayPauseCommand {
                    if isLifted, canRemove {
                        lifted = nil
                        entries.removeAll { $0.id == entry.id }
                        remove?(entry.id)
                    } else if isLifted { lifted = nil } else { lift(entry.id) }
                }
                .simultaneousGesture(LongPressGesture(minimumDuration: 0.6).onEnded { _ in
                    guard lifted != entry.id else { return }
                    lift(entry.id)
                    skipTap = entry.id
                })
                .modifier(LiftedMove(enabled: isLifted) { direction in move(entry.id, direction) })
            }
            footer
            if let reset {
                SettingsRow(title: L("Restore Defaults"), icon: "arrow.counterclockwise") {
                    lifted = nil
                    reset()
                }
                .padding(.top, 12)
            }
            Text(hint)
                .font(.callout).foregroundStyle(.secondary).padding(.horizontal, 24).padding(.top, 8)
        }
        .defaultFocus($focus, entries.first?.id)
        .onChange(of: focus) { _, value in
            guard let lifted, value != lifted else { return }
            focus = lifted
        }
    }

    private func lift(_ id: String) {
        lifted = id
        focus = id
    }

    private func toggle(_ id: String) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[index].enabled.toggle()
        save(entries)
    }

    private func move(_ id: String, _ direction: MoveCommandDirection) {
        guard lifted == id, let index = entries.firstIndex(where: { $0.id == id }) else { return }
        let next = index + (direction == .up ? -1 : direction == .down ? 1 : 0)
        guard entries.indices.contains(next), next != index else { return }
        entries.swapAt(index, next)
        save(entries)
        focus = id
    }
}

extension ShelfArrangeList where Footer == EmptyView {
    init(title: String, hint: String, entries: Binding<[ShelfEntry]>, name: @escaping (String) -> String,
         save: @escaping ([ShelfEntry]) -> Void, reset: (() -> Void)? = nil) {
        self.init(title: title, hint: hint, entries: entries, name: name, save: save, reset: reset) { EmptyView() }
    }
}

struct HomeShelfSettings: View {
    let profileID: UUID
    @State private var entries: [ShelfEntry] = []
    private static let titles = Dictionary(uniqueKeysWithValues: HomeShelf.all.map { ($0.id, $0.titleKey) })

    var body: some View {
        ShelfArrangeList(title: L("Home Shelves"),
                         hint: L("Select shows or hides a shelf. Press and hold to move it, then Select to put it down."),
                         entries: $entries,
                         name: { L(Self.titles[$0] ?? $0) },
                         save: { HomeShelfPreferences.save($0, profileID: profileID) },
                         reset: {
                             HomeShelfPreferences.reset(profileID)
                             entries = HomeShelfPreferences.entries(profileID)
                         })
        .onAppear { entries = HomeShelfPreferences.entries(profileID) }
    }
}
