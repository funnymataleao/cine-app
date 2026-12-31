import SwiftUI

struct Playlist: Codable, Identifiable, Equatable {
    let id: String
    var name: String
    var titleIDs: [String]
    let createdAt: Date
    static let watchLaterID = "watch-later"
    static var watchLater: Playlist {
        Playlist(id: watchLaterID, name: "Watch Later", titleIDs: [], createdAt: Date())
    }
    var displayName: String { id == Self.watchLaterID ? L("Watch Later") : name }
}

struct PlaylistStorage {
    let profileID: String
    var defaults: UserDefaults = .standard
    static let revisionKey = "cine.playlists.revision"
    private var key: String { "cine.playlists." + profileID }
    static var active: PlaylistStorage {
        let fixtures = ProcessInfo.processInfo.arguments.contains("-UITestFixtures") ||
            ProcessInfo.processInfo.environment["CINE_VERIFY_LANGUAGE"] != nil
        let defaults = fixtures ? (UserDefaults(suiteName: "cine.ui-fixtures") ?? .standard) : .standard
        return PlaylistStorage(profileID: defaults.string(forKey: "cine.lastProfileID") ?? "default", defaults: defaults)
    }
    func load() -> [Playlist] {
        if let data = defaults.data(forKey: key),
           let saved = try? JSONDecoder().decode([Playlist].self, from: data) {
            return saved.contains(where: { $0.id == Playlist.watchLaterID }) ? saved : [Playlist.watchLater] + saved
        }
        var watchLater = Playlist.watchLater
        if !defaults.bool(forKey: "cine.playlists.legacyMigrated") {
            if let data = defaults.data(forKey: "cine.myList"),
               let old = try? JSONDecoder().decode([String].self, from: data) {
                watchLater.titleIDs = old.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
            }
            if let data = try? JSONEncoder().encode([watchLater]) {
                defaults.set(data, forKey: key)
                defaults.set(true, forKey: "cine.playlists.legacyMigrated")
            }
        }
        return [watchLater]
    }
    func save(_ playlists: [Playlist]) {
        guard let data = try? JSONEncoder().encode(playlists) else { return }
        defaults.set(data, forKey: key)
        if !profileID.isEmpty { defaults.set(defaults.integer(forKey: Self.revisionKey) + 1, forKey: Self.revisionKey) }
        if ProcessInfo.processInfo.arguments.contains("-UITestFixtures") {
            UserDefaults.standard.set(UserDefaults.standard.integer(forKey: Self.revisionKey) + 1, forKey: Self.revisionKey)
        }
    }
    func contains(_ titleID: String) -> Bool { load().contains { $0.titleIDs.contains(titleID) } }
    func toggle(_ titleID: String, in playlistID: String) -> [Playlist] {
        var playlists = load()
        guard let i = playlists.firstIndex(where: { $0.id == playlistID }) else { return playlists }
        if playlists[i].titleIDs.contains(titleID) {
            playlists[i].titleIDs.removeAll { $0 == titleID }
        } else {
            playlists[i].titleIDs.append(titleID)
        }
        save(playlists)
        return playlists
    }
    func create(_ name: String, containing titleID: String) -> [Playlist]? {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return nil }
        var playlists = load()
        guard !playlists.contains(where: { $0.displayName.caseInsensitiveCompare(clean) == .orderedSame }) else { return nil }
        playlists.append(Playlist(id: UUID().uuidString, name: clean, titleIDs: [titleID], createdAt: Date()))
        save(playlists)
        return playlists
    }
}

struct PlaylistPicker: View {
    let title: Title
    var includesLibrary = true
    private let storage = PlaylistStorage.active
    @Environment(\.dismiss) private var dismiss
    @State private var playlists: [Playlist] = []
    @State private var creating = false
    @State private var draft = ""
    @State private var error = ""
    @FocusState private var nameFocused: Bool
    @FocusState private var firstFocused: Bool
    @State private var library: LibraryState = .unavailable
    @State private var libraryBusy = false
    @State private var choosingRelease = false
    var body: some View {
        ZStack {
            Color.black.opacity(0.4).ignoresSafeArea()
            VStack(alignment: .leading, spacing: 28) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(L(includesLibrary ? "Add to…" : "Playlists")).font(.title2.bold())
                    Text(title.name).font(.headline).foregroundStyle(.secondary).lineLimit(1)
                }
                if creating {
                    TextField(L("Playlist Name"), text: $draft)
                        .focused($nameFocused)
                        .accessibilityIdentifier("playlists.name")
                        .onSubmit { create() }
                    if !error.isEmpty { Text(error).font(.caption).foregroundStyle(.secondary) }
                    QualityRow(title: L("Create"), icon: "plus", action: create)
                        .accessibilityIdentifier("playlists.create")
                } else {
                    ScrollView {
                        VStack(spacing: 6) {
                            if includesLibrary {
                                QualityRow(title: library == .unavailable || library.canAdd ? L("Add to Library") : library.label,
                                           detail: libraryBusy ? L("Sending…") : libraryDetail,
                                           icon: "externaldrive.badge.plus", checked: library == .available) {
                                    choosingRelease = true
                                }
                                .accessibilityIdentifier("playlists.library")
                                Text(L("Playlists")).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 24).padding(.top, 16)
                            }
                            ForEach(playlists) { playlist in
                                QualityRow(title: playlist.displayName,
                                           icon: playlist.id == Playlist.watchLaterID ? "clock" : "list.bullet",
                                           checked: playlist.titleIDs.contains(title.id)) {
                                    playlists = storage.toggle(title.id, in: playlist.id)
                                }
                                .accessibilityIdentifier("playlists." + playlist.id)
                                .accessibilityValue(playlist.titleIDs.contains(title.id) ? "selected" : "not selected")
                                .modifier(FocusFirstPlaylist(enabled: playlist.id == Playlist.watchLaterID, focus: $firstFocused))
                            }
                            QualityRow(title: L("New Playlist"), icon: "plus") {
                                creating = true
                                draft = ""
                                error = ""
                            }
                            .accessibilityIdentifier("playlists.new")

                        }
                    }
                    .scrollIndicators(.hidden)
                    .frame(height: min(CGFloat(playlists.count + 1 + (includesLibrary ? 2 : 0)) * 90 + 20, 640))
                    .scrollClipDisabled()
                }
            }
            .padding(.horizontal, 48)
            .padding(.vertical, 44)
            .frame(width: 960)
            .glassEffect(.regular, in: .rect(cornerRadius: 48, style: .continuous))
            .focusSection()
        }
        .environment(\.colorScheme, .dark)
        .accessibilityAddTraits(.isModal)
        .onAppear { playlists = storage.load(); firstFocused = true }
        .fullScreenCover(isPresented: $choosingRelease) {
            LibraryReleasePicker(target: .video(title)) { library = .queued }
        }
        .task { if includesLibrary { await watchLibrary() } }
        .onChange(of: creating) { _, value in
            if value { nameFocused = true } else { firstFocused = true }
        }
        .onExitCommand { if creating { creating = false } else { dismiss() } }
        .presentationBackground(.ultraThinMaterial)
    }
    private var libraryDetail: String {
        switch library {
        case .failed(let message): message
        case .registered: L("Choose a release")
        case .absent: L("Your server downloads it to your library")
        case .unavailable: L("Connect a library manager in Settings")
        default: ""
        }
    }
    @MainActor private func watchLibrary() async {
        guard LibraryManager.available(for: title.kind) else { return }
        while !Task.isCancelled {
            let state = await LibraryManager.state(title)
            if !libraryBusy { library = state }
            try? await Task.sleep(for: .seconds(5))
        }
    }
    private func addToLibrary() {
        guard library.canAdd, !libraryBusy else { return }
        libraryBusy = true
        Task { @MainActor in
            defer { libraryBusy = false }
            do {
                try await LibraryManager.add(title)
                library = await LibraryManager.state(title)
            } catch {
                library = .failed((error as? LibraryFailure)?.message ?? (error as? TorrentFailure)?.message ?? L("Server is not responding"))
            }
        }
    }
    private func create() {
        guard let result = storage.create(draft, containing: title.id) else {
            error = L("Choose a non-empty, unique playlist name.")
            return
        }
        playlists = result
        creating = false
    }
}

private struct FocusFirstPlaylist: ViewModifier {
    let enabled: Bool
    let focus: FocusState<Bool>.Binding
    func body(content: Content) -> some View {
        if enabled { content.focused(focus) } else { content }
    }
}
