import SwiftUI
import SwiftData
import UIKit

struct RootView: View {
    @Environment(\.modelContext) private var context
    @State private var store: ProfileStore?
    @State private var showLaunchPicker = false
    @State private var topShelfLink: TopShelfLink?

    var body: some View {
        Group {
            if let store {
                if store.profiles.isEmpty {
                    ProfileEditorView(onSave: { name, avatar, language in
                        guard let profile = store.create(name: name, avatar: avatar, language: language) else { return false }
                        store.select(profile)
                        showLaunchPicker = false
                        return store.active != nil
                    })
                } else if showLaunchPicker || store.active == nil {
                    ProfilePickerView(store: store, onSelect: { profile in
                        store.select(profile)
                        if store.active?.id == profile.id { showLaunchPicker = false }
                    })
                } else if let profile = store.active {
                    ProfileTabs(store: store, language: profile.language, topShelfLink: $topShelfLink)
                        .id(store.active?.id)
                        .environment(\.locale, profile.language.locale)
                }
            } else {
                ProgressView()
            }
        }
        .onOpenURL { url in
            if let link = TopShelfLink(url) { topShelfLink = link }
        }
        .task {
            guard store == nil else { return }
            #if DEBUG
            // Explicit developer provisioning on a paired test device. No discovery,
            // no credential transfer, and never overwrite an existing connection.
            if let address = ProcessInfo.processInfo.environment["CINE_DEBUG_CONNECT_LOCAL_MEDIA"] {
                let credentials = ServerCredentials(kind: .torrserver)
                if credentials.address.isEmpty,
                   let url = URLComponents(string: address),
                   url.scheme == "http" || url.scheme == "https",
                   url.user == nil, url.password == nil, url.host != nil {
                    if let version = try? await ServerClient().torrserver(address: address, username: "", password: "") {
                        credentials.saveAddress(address, username: "")
                        credentials.confirmConnection()
                        credentials.saveStatus(.connected, name: version)
                    }
                }
            }
            #endif
            let fixtures = ProcessInfo.processInfo.arguments.contains("-UITestFixtures")
            let verificationLanguage = ProcessInfo.processInfo.environment["CINE_VERIFY_LANGUAGE"].flatMap(AppLanguage.init(rawValue:))
            let newStore = ProfileStore(context: context, defaults: (fixtures || verificationLanguage != nil) ? (UserDefaults(suiteName: "cine.ui-fixtures") ?? .standard) : .standard)
            if (fixtures || verificationLanguage != nil), let profile = newStore.create(name: "UI Test", avatar: 0, language: verificationLanguage ?? .en) {
                newStore.select(profile)
            }
            showLaunchPicker = !fixtures && verificationLanguage == nil && newStore.askOnLaunch
            #if DEBUG
            // Simulator screenshots: skip the picker and open a section directly.
            if ProcessInfo.processInfo.environment["CINE_DEBUG_SECTION"] != nil {
                if newStore.active == nil, let first = newStore.profiles.first { newStore.select(first) }
                showLaunchPicker = false
            }
            #endif
            store = newStore
        }
    }
}

private struct ProfileTabs: View {
    let store: ProfileStore
    let language: AppLanguage
    @Binding var topShelfLink: TopShelfLink?
    @AppStorage(TopShelfCatalog.revisionKey) private var topShelfRevision = 0
    @Environment(\.colorScheme) private var systemScheme
    @State private var selection: AppSection = .home
    @State private var search = SearchModel()
    @State private var railOpen = false
    @State private var showingMusicPlayer = false
    @State private var requestedMusicDestination: MusicItem?
    @State private var railReachable = false
    /// The exact last Home focus changes on every swipe, so it lives in a box
    /// nothing observes; only its kind (hero / poster / other) is state, which
    /// changes rarely. Measured: the State re-ran this body on every focus move.
    @State private var lastHomeFocusBox = LastHomeFocusBox()
    @State private var lastHomeKind: LastHomeFocusBox.Kind = .hero
    private var lastHomeFocus: HomeFocus { lastHomeFocusBox.value }
    @State private var railReturnFocus: HomeFocus?
    /// Home's FocusState lives in HomeFocusOwner: a view that owns @FocusState
    /// re-runs on every focus move, and here that was the whole root (every tab).
    @State private var homeFocusControl = HomeFocusControl()
    @State private var homeFocusRelay = HomeFocusRelay()
    @State private var switching = false
    @State private var showingLanguage = false
    @State private var settingsStart: SettingsView.Row = .profile
    @State private var settingsPath: [SettingsView.Row] = []
    /// True for a moment after focus comes up from the feed into the hero: one long
    /// swipe up can carry on past the buttons, and that must not open navigation.
    @State private var arrivingInHero = false
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        let _ = CineRenderTrace.log("RootView")
        let _ = homeFocusControl.changed = { old, value in
            rootFocusChanged(value)
            homeFocusRelay.handler?(old, value)
        }
        #if DEBUG
        let _ = PerfProbe.enabled ? Self._printChanges() : ()
        #endif
        LanguagePickerOverlay(selection: Binding(
            get: { store.active?.language ?? .en },
            set: { value in
                if let profile = store.active {
                    store.update(profile, name: profile.name, avatar: profile.avatar, language: value)
                }
            }
        ), isPresented: $showingLanguage) {
            if let profile = store.active {
                MusicActionsOverlay(profileID: profile.id) {
                shell.environment(\.colorScheme, systemScheme)
                    .environment(MusicPlayer.shared)
                    .task(id: language) { MusicPlayer.shared.setLanguage(language) }
                    .task(id: profile.id) { MusicPlayer.shared.historyKey = MusicShelfStore.recentKey(profile.id) }
                    .task {
                        #if DEBUG
                        if let section = ProcessInfo.processInfo.environment["CINE_DEBUG_SECTION"] {
                            selection = section == "music" ? .music : section == "settings" ? .settings : section == "search" ? .search : .home
                            if ProcessInfo.processInfo.environment["CINE_DEBUG_RAIL"] != nil {
                                try? await Task.sleep(for: .seconds(2))
                                setRailOpen(true)
                            }
                        }
                        if ProcessInfo.processInfo.arguments.contains("-CINEMusicDiagnostics") ||
                            ProcessInfo.processInfo.arguments.contains("-CINERecommendationDiagnostics") { selection = .music }
                        // Explicit fixture-only diagnostic for on-device lyric screenshots and PERF.
                        if ProcessInfo.processInfo.arguments.contains("-UITestFixtures"),
                           let query = ProcessInfo.processInfo.environment["CINE_LYRICS_TEST_QUERY"],
                           let title = ProcessInfo.processInfo.environment["CINE_LYRICS_TEST_TITLE"],
                           let artistName = ProcessInfo.processInfo.environment["CINE_LYRICS_TEST_ARTIST"] {
                            let candidates = (try? await YTMusicClient(language: language).search(query, filter: .songs)) ?? []
                            let wantedTitle = MusicCatalogMatch.normalize(title)
                            let wantedArtist = MusicCatalogMatch.normalize(artistName)
                            let matches = candidates.filter {
                                MusicCatalogMatch.normalize(MusicCatalogMatch.title($0)) == wantedTitle &&
                                MusicCatalogMatch.normalize(MusicCatalogMatch.artist($0)) == wantedArtist
                            }
                            if let item = matches.first {
                                let player = MusicPlayer.shared
                                player.autoplay = false
                                player.play(queue: [item], startAt: 0, source: item.title)
                                selection = .music
                                showingMusicPlayer = true
                                print("M3_LYRICS test track=\(item.id) duration=\(item.duration ?? 0)")
                                if let target = ProcessInfo.processInfo.environment["CINE_LYRICS_TEST_SEEK"].flatMap(Double.init) {
                                    for _ in 0..<120 {
                                        guard !Task.isCancelled, player.current?.id == item.id else { break }
                                        if player.clock.elapsed > 0.25 {
                                            player.seek(to: target)
                                            break
                                        }
                                        try? await Task.sleep(for: .milliseconds(250))
                                    }
                                }
                            } else {
                                print("M3_LYRICS test track not found")
                            }
                        }
                        if ProcessInfo.processInfo.arguments.contains("-CINEArtistDiagnostics") {
                            if let artist = (try? await YTMusicClient(language: language).search("Radiohead", filter: .artists))?.first(where: {
                                $0.kind == .artist && $0.title.caseInsensitiveCompare("Radiohead") == .orderedSame
                            }) {
                                requestedMusicDestination = artist
                                selection = .music
                            }
                        }
                        #endif
                    }
                }
            } else {
                shell
            }
        }
    }

    // No system TabView: its sidebar always takes launch focus (see NavigationRail).
    // Both sections stay alive; the hidden one and, while the rail is open, the
    // visible one are disabled so focus can only be where it belongs.
    private var shell: some View {
        ZStack(alignment: .topLeading) {
            if let profile = store.active {
                HomeFocusOwner(profileID: profile.id, language: language, active: selection == .home,
                               previewsEnabled: !showingMusicPlayer && !railOpen && railReturnFocus == nil && !switching && !showingLanguage,
                               preferredFocus: railReturnFocus ?? lastHomeFocus,
                               openNavigation: { setRailOpen(true) },
                               openSources: { row in settingsStart = row; selection = .settings },
                               topShelfLink: topShelfLink, onTopShelfLinkHandled: { topShelfLink = nil },
                               focusRelay: homeFocusRelay, control: homeFocusControl)
                .id(language)
                .opacity(selection == .home && !showingMusicPlayer ? 1 : 0)
                .disabled(selection != .home || railOpen || showingMusicPlayer)
                .accessibilityHidden(selection != .home || railOpen || showingMusicPlayer)
            }
            // Search is built only while selected: kept alive in the background its
            // focusables slowed every focus move on Music (Office: +1.5–2 fps).
            if let profile = store.active, selection == .search || MusicPerfOptions.off("searchoff") {
                SearchView(model: search, profileID: profile.id, language: language,
                           active: selection == .search && !railOpen && !showingMusicPlayer,
                           openNavigation: { setRailOpen(true) },
                           openSources: { row in settingsStart = row; selection = .settings },
                           openMusic: { item in
                               let player = MusicPlayer.shared
                               player.historyKey = MusicShelfStore.recentKey(profile.id)
                               player.play(item)
                               showingMusicPlayer = true
                           }, openPlayer: {
                               MusicPlayer.shared.historyKey = MusicShelfStore.recentKey(profile.id)
                               showingMusicPlayer = true
                           })
                    .opacity(selection == .search && !showingMusicPlayer ? 1 : 0)
                    .disabled(selection != .search || railOpen || showingMusicPlayer)
                    .accessibilityHidden(selection != .search || railOpen || showingMusicPlayer)
            }
            if selection == .music, let profile = store.active {
                MusicTab(profileID: profile.id, language: language,
                         navigationEnabled: !(railOpen || switching || showingLanguage || showingMusicPlayer),
                         requested: requestedMusicDestination,
                         openNavigation: { setRailOpen(true) },
                         openPlayer: { showingMusicPlayer = true },
                         requestedDestination: $requestedMusicDestination)
                    .equatable()
                    .id(profile.id)
                    .environment(\.musicArtworkActive, !showingMusicPlayer && !railOpen)
                    .opacity(showingMusicPlayer ? 0 : 1)
                    .disabled(railOpen || showingMusicPlayer)
                    .accessibilityHidden(showingMusicPlayer)
            }
            if selection == .settings {
                SettingsView(store: store, language: language, onSwitch: { switching = true },
                             openNavigation: railOpen || switching || showingLanguage ? nil : { setRailOpen(true) },
                             showingLanguage: $showingLanguage, startRow: settingsStart, startPath: settingsPath)
                    .opacity(showingMusicPlayer ? 0 : 1)
                    .disabled(railOpen || showingMusicPlayer)
                    .accessibilityHidden(showingMusicPlayer)
            }
            if showingMusicPlayer, let profile = store.active {
                MusicNowPlayingView(profileID: profile.id, close: { showingMusicPlayer = false },
                                    openRelated: { destination in
                                        requestedMusicDestination = destination
                                        selection = .music
                                        showingMusicPlayer = false
                                    })
                    // No fill of its own: the sections under it are hidden, so the
                    // player sits on the same system background as Home and Settings.
                    .focusSection()
            }
            // The collapsed navigation pill stays on screen over the player too
            // (same chrome as the album page), but cannot take focus there.
            Group {
                NavigationRail(selection: $selection, isOpen: Binding(get: { railOpen }, set: setRailOpen),
                           reachable: !showingMusicPlayer && ((railReachable && selection == .home && lastHomeKind == .hero && !arrivingInHero) ||
                               (selection == .music && (MusicChromeFocus.shared.navReachable || MusicChromeFocus.shared.libraryTop ||
                                (MusicChromeFocus.shared.atHome &&
                                 (MusicChromeFocus.shared.heroFocused || MusicChromeFocus.shared.pillFocused))))),
                           showsCollapsed: showsCollapsedRail,
                           profile: store.active,
                           openMusicPlayer: {
                               railOpen = false
                               showingMusicPlayer = true
                           })
            }
        }
        // While the screensaver is up nothing under it keeps focus: the
        // screensaver takes it, so every press closes it first.
        .disabled(MusicIdleMonitor.shared.showing && MusicPlayer.shared.current != nil)
        // Hidden under it too: the screensaver has no fill of its own, so the
        // shared app background shows, never the page.
        .opacity(MusicIdleMonitor.shared.showing && MusicPlayer.shared.current != nil ? 0 : 1)
        .background(MusicIdleInstaller().frame(width: 0, height: 0))
        .overlay {
            if MusicIdleMonitor.shared.showing, let item = MusicPlayer.shared.current {
                MusicIdleOverlay(item: item)
                    .transition(.opacity)
            }
        }
        .onChange(of: MusicPlayer.shared.isPlaying) { _, playing in
            if !playing { MusicIdleMonitor.shared.hide() }
        }
        .onChange(of: MusicPlayer.shared.current == nil) { _, empty in
            if empty { showingMusicPlayer = false }
        }
        .task {
            // Music screensaver: a minute without remote input while music plays.
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                let idle = MusicIdleMonitor.shared
                if MusicPlayer.shared.actualPlaying, Date().timeIntervalSince(idle.lastInteraction) > MusicIdleMonitor.delay {
                    idle.show()
                } else if !MusicPlayer.shared.actualPlaying && idle.showing {
                    idle.hide()
                }
            }
        }
        .onExitCommand(perform: selection == .music && !railOpen && !showingMusicPlayer && !switching && !showingLanguage ? {
            // The library is a page of Music: Back on the pill leaves it first.
            if MusicChromeFocus.shared.libraryOpen {
                NotificationCenter.default.post(name: .musicCloseLibrary, object: nil)
            } else {
                setRailOpen(true)
            }
        } : nil)
        .onReceive(PerfProbe.steps) { note in
            guard PerfProbe.musicAutopilot || PerfProbe.rowsAutopilot, let step = note.userInfo?["step"] as? PerfProbe.Step else { return }
            switch step {
            case .musicOpen:
                setRailOpen(false)
                selection = .music
            case .musicRail(let open):
                guard selection == .music else { return }
                setRailOpen(open)
            default: break
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIFocusSystem.movementDidFailNotification)) { note in
            guard !showingMusicPlayer, !railOpen, !switching, !showingLanguage, !arrivingInHero, selection == .home, homeFocusControl.current?.inHero == true,
                  let update = note.userInfo?[UIFocusSystem.focusUpdateContextUserInfoKey] as? UIFocusUpdateContext,
                  update.focusHeading.contains(.up) else { return }
            setRailOpen(true)
        }
        .onChange(of: selection) { _, value in
            if value != .settings { settingsStart = .profile; settingsPath = [] }
        }
        .onReceive(NotificationCenter.default.publisher(for: .musicOpenShelfSettings)) { _ in
            // Music's «Customize Shelves» opens the Settings page, not a separate screen.
            settingsStart = .musicShelves
            settingsPath = [.musicShelves]
            railOpen = false
            selection = .settings
        }
        .onChange(of: topShelfLink, initial: true) { _, link in
            guard link != nil else { return }
            railOpen = false
            selection = .home
        }
        .task(id: "\(store.active?.id.uuidString ?? ""):\(language.rawValue):\(topShelfRevision):\(scenePhase == .active)") {
            guard scenePhase == .active, let profile = store.active else { return }
            while !Task.isCancelled {
                await TopShelfCatalog.refresh(profileID: profile.id, language: language)
                try? await Task.sleep(for: .seconds(3_600))
            }
        }
        .task(id: railOpen) {
            guard !railOpen, let target = railReturnFocus else { return }
            if selection == .home { homeFocusControl.set(target) }
            railReturnFocus = nil
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active && selection == .home && homeFocusControl.current == nil && !railOpen { homeFocusControl.set(lastHomeFocus) }
        }
        .fullScreenCover(isPresented: $switching) {
            ProfilePickerView(store: store, onSelect: { profile in
                store.select(profile)
                if store.active?.id == profile.id { switching = false }
            }, onCancel: { switching = false })
        }
    }

    private func rootFocusChanged(_ value: HomeFocus?) {
        if lastHomeKind == .poster, value?.inHero == true {
            arrivingInHero = true
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(700))
                arrivingInHero = false
            }
        }
        guard !railOpen, railReturnFocus == nil, selection == .home, let value else { return }
        lastHomeFocusBox.value = value
        let kind = LastHomeFocusBox.Kind(value)
        if lastHomeKind != kind { lastHomeKind = kind }
        if !railReachable { railReachable = true }
    }

    private var showsCollapsedRail: Bool {
        if selection == .home, lastHomeKind == .poster { return false }
        if selection == .search, search.detailOpen { return false }
        // Music: the top bar goes away with the page and comes back at the top.
        if selection == .music && MusicChromeFocus.shared.atHome && MusicChromeFocus.shared.scrolled && !railOpen { return false }
        return true
    }

    private func setRailOpen(_ open: Bool) {
        guard railOpen != open else { return }
        if open {
            railReturnFocus = lastHomeFocus
            railReachable = false
        }
        railOpen = open
    }
}

/// The Music tab as RootView's child: equal inputs never re-run MusicView's
/// (large) body when RootView re-renders for something else. Closures are
/// left out of ==; `navigationEnabled` and `requested` carry what they depend on.
private struct MusicTab: View, Equatable {
    let profileID: UUID
    let language: AppLanguage
    let navigationEnabled: Bool
    let requested: MusicItem?
    let openNavigation: () -> Void
    let openPlayer: () -> Void
    let requestedDestination: Binding<MusicItem?>

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.profileID == rhs.profileID && lhs.language == rhs.language &&
            lhs.navigationEnabled == rhs.navigationEnabled && lhs.requested == rhs.requested
    }

    var body: some View {
        let _ = CineRenderTrace.log("MusicTab")
        MusicFocusOwner(profileID: profileID, language: language, navigationEnabled: navigationEnabled,
                        requested: requested, openNavigation: openNavigation, openPlayer: openPlayer,
                        requestedDestination: requestedDestination)
    }
}

/// Owns the Music page's focus states. It is re-evaluated on every focus move
/// (that is what owning @FocusState costs), but it is tiny and hands the page
/// to an Equatable host, so the page itself is not rebuilt.
private struct MusicFocusOwner: View {
    let profileID: UUID
    let language: AppLanguage
    let navigationEnabled: Bool
    let requested: MusicItem?
    let openNavigation: () -> Void
    let openPlayer: () -> Void
    let requestedDestination: Binding<MusicItem?>
    @FocusState private var customize: Bool
    @FocusState private var mood: String?
    @FocusState private var moodAnchor: Bool
    @FocusState private var moodCard: String?
    @FocusState private var perf: String?

    var body: some View {
        let _ = CineRenderTrace.log("MusicFocusOwner")
        MusicPageHost(profileID: profileID, language: language, navigationEnabled: navigationEnabled, requested: requested,
                      openNavigation: openNavigation, openPlayer: openPlayer, requestedDestination: requestedDestination,
                      focus: MusicView.Focus(customize: $customize, mood: $mood, moodAnchor: $moodAnchor,
                                             moodCard: $moodCard, perf: $perf))
            .equatable()
    }
}

private struct MusicPageHost: View, Equatable {
    let profileID: UUID
    let language: AppLanguage
    let navigationEnabled: Bool
    let requested: MusicItem?
    let openNavigation: () -> Void
    let openPlayer: () -> Void
    let requestedDestination: Binding<MusicItem?>
    let focus: MusicView.Focus

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.profileID == rhs.profileID && lhs.language == rhs.language &&
            lhs.navigationEnabled == rhs.navigationEnabled && lhs.requested == rhs.requested
    }

    var body: some View {
        let _ = CineRenderTrace.log("MusicPageHost")
        #if DEBUG
        let _ = PerfProbe.enabled ? Self._printChanges() : ()
        #endif
        MusicView(profileID: profileID, language: language,
                  openNavigation: navigationEnabled ? openNavigation : nil,
                  openPlayer: openPlayer, requestedDestination: requestedDestination, focus: focus)
    }
}

/// The movie Home as RootView's child. `preferredFocus` (the last focused
/// card) changes on every swipe and is left out of ==: it only matters when
/// focus comes back to Home, and then `active` / `previewsEnabled` change too,
/// so HomeView gets the current value exactly when it needs it.
private struct HomeTab: View, Equatable {
    let profileID: UUID
    let language: AppLanguage
    let active: Bool
    let previewsEnabled: Bool
    let preferredFocus: HomeFocus
    var focus: FocusState<HomeFocus?>.Binding
    let openNavigation: () -> Void
    let openSources: (SettingsView.Row) -> Void
    let topShelfLink: TopShelfLink?
    let onTopShelfLinkHandled: () -> Void
    let focusRelay: HomeFocusRelay

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.profileID == rhs.profileID && lhs.language == rhs.language && lhs.active == rhs.active &&
            lhs.previewsEnabled == rhs.previewsEnabled && lhs.topShelfLink == rhs.topShelfLink
    }

    var body: some View {
        let _ = CineRenderTrace.log("HomeTab")
        HomeView(profileID: profileID, language: language, active: active, previewsEnabled: previewsEnabled,
                 preferredFocus: preferredFocus, focus: focus, openNavigation: openNavigation,
                 focusRelay: focusRelay, openSources: openSources, topShelfLink: topShelfLink,
                 onTopShelfLinkHandled: onTopShelfLinkHandled)
    }
}

final class LastHomeFocusBox {
    enum Kind { case hero, poster, other
        init(_ focus: HomeFocus) {
            if focus.inHero { self = .hero } else if case .poster = focus { self = .poster } else { self = .other }
        }
    }
    var value: HomeFocus = .play
}

/// Talks to HomeFocusOwner without observing Home focus: `current` is a plain
/// mirror, `set` moves focus, `changed` hears every move.
@MainActor final class HomeFocusControl {
    var current: HomeFocus?
    var changed: ((HomeFocus?, HomeFocus?) -> Void)?
    var setter: ((HomeFocus?) -> Void)?
    func set(_ value: HomeFocus?) { setter?(value) }
}

/// Owns Home's @FocusState and nothing else, so focus moves re-run only this
/// small view (HomeTab behind it is Equatable).
private struct HomeFocusOwner: View {
    let profileID: UUID
    let language: AppLanguage
    let active: Bool
    let previewsEnabled: Bool
    let preferredFocus: HomeFocus
    let openNavigation: () -> Void
    let openSources: (SettingsView.Row) -> Void
    let topShelfLink: TopShelfLink?
    let onTopShelfLinkHandled: () -> Void
    let focusRelay: HomeFocusRelay
    let control: HomeFocusControl
    @FocusState private var homeFocus: HomeFocus?

    var body: some View {
        let _ = CineRenderTrace.log("HomeFocusOwner")
        let _ = control.setter = { homeFocus = $0 }
        NavigationStack {
            HomeTab(profileID: profileID, language: language, active: active, previewsEnabled: previewsEnabled,
                    preferredFocus: preferredFocus, focus: $homeFocus, openNavigation: openNavigation,
                    openSources: openSources, topShelfLink: topShelfLink, onTopShelfLinkHandled: onTopShelfLinkHandled,
                    focusRelay: focusRelay)
                .equatable()
                .toolbar(.hidden, for: .navigationBar)
        }
        .background { HomeFocusObserver(focus: $homeFocus) { old, value in
            control.current = value
            control.changed?(old, value)
        } }
    }
}
