import SwiftUI

/// Music discovery, profile library and bounded Apple TV-style shelves.
struct MusicView: View {
    let language: AppLanguage
    let profileID: UUID
    @Binding private var requestedDestination: MusicItem?
    @Environment(\.musicArtworkActive) private var artworkActive
    @Namespace private var feedFocusScope
    /// Bumped to reset focus into the feed scope (see FocusResetOnRequest).
    @State private var feedFocusReset = 0
    @MusicProfileValue private var libraryData: Data
    @AppStorage private var accountRevision: Int
    @AppStorage private var browserRevision: Int
    @State private var browserSnapshot: BrowserMusicSnapshot?
    @State private var accountConnected = false
    @State private var accountLibrary: [MusicShelf] = []
    @State private var accountLikes: [MusicItem] = []
    @State private var showingAccountLikes = false
    @State private var expandedShelf: ExpandedMusicShelf?
    @State private var gridLimit = MusicCatalogMatch.gridBatchSize
    @State private var recommendationPager: MusicRecommendationPager?
    @State private var recommendationLoading = false
    @State private var recommendationTask: Task<Void, Never>?
    @State private var recommendationItems: [MusicItem] = []
    @State private var recommendationSession = UUID()
    private let recommendationKey = "cine-discovery-radio"
    @State private var discoveryShelves: [MusicShelf] = []
    @State private var relatedShelves: [MusicShelf] = []
    @State private var discoveryLoading = false
    @State private var accountFailed = false
    @State private var accountSyncing = false
    @State private var snapshot: MusicAccountSnapshot?
    @State private var snapshotRevision: Int?
    @State private var likesVerifiedByMusic = false
    @State private var hasPersonalHome = false
    @State private var personalClient: YTMusicClient?
    @State private var personalItemIDs: Set<String> = []
    @State private var localSelection: UUID?
    @State private var showingFavorites = false
    @State private var cachedLibrary: MusicLocalLibrary
    @State private var localRevision = UUID()
    @State private var verifiedAccountPlaylists: Set<String> = []
    @State private var shelfDataCache = MusicShelfDataCache()
    @State private var feed: [MusicFeedSection] = []
    @State private var shelfConfig: [MusicShelfConfig] = []
    @State private var feedRevision = UUID()
    @State private var lastArtworkRebuild = Date.distantPast
    @State private var feedFocus = MusicFeedFocusMemory()
    @State private var homeFocus = MusicHomeFocusMemory()
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage private var shelfData: Data
    @MusicProfileValue private var historyData: Data
    @State private var weeklyReleases: [MusicItem] = []
    /// His artists (strongest first) and related ones, for «New releases».
    @State private var releaseTaste: (seeds: [String], related: [String]) = ([], [])
    @State private var recentItems: [MusicItem] = []
    @State private var chartShelves: [MusicShelf] = []
    @State private var customItems: [String: [MusicItem]] = [:]
    @MusicProfileValue private var bannerSource: String
    /// Back on the home: scroll to the very top and focus the banner.
    @State private var homeTopRequest = 0
    @FocusState.Binding private var customizeFocused: Bool
    @State private var downloadItem: MusicItem?
    // YouTube Music style home.
    @State private var homePage: MusicHomePage?
    @State private var chipPage: MusicHomePage?
    @State private var selectedChip: String?
    @State private var chipLoading = false
    @State private var homeLoading = false
    /// The only home the view renders: composed in one place (composeHome),
    /// persisted per profile, shown at once on the next opening.
    @State private var composedHome: MusicComposedHome?
    /// The page opened from the saved one: refreshes are saved for the next
    /// opening and never change the cards on screen.
    @State private var homeFromSaved = false
    @State private var homeLoaded = false
    @State private var feedPrepared = false
    @State private var homeWaitOver = false
    @State private var personalTopics: [MusicHomeShelf] = []
    @State private var homeLayout: MusicHomeLayout
    @State private var rawShelfConfig: [MusicShelfConfig] = []
    @State private var homeAtTop = true
    @State private var mixTask: Task<Void, Never>?
    #if DEBUG
    @Environment(\.showMusicMenu) private var debugShowMenu
    #endif
    private var banner: MusicBannerSource { MusicBannerSource(rawValue: bannerSource) ?? .releases }
    private func feedItems(_ id: String) -> [MusicItem] { feed.first(where: { $0.id == id })?.data.items ?? [] }
    /// Banner slides taken from the releases: 20 when there are plenty, about
    /// half otherwise, so «More new this week» right below always has albums.
    private var heroReleaseCount: Int {
        // A third at most (eight): the rest lead the shelf below. With few
        // releases the banner shows new library albums and the shelf keeps all.
        let count = feedItems("releases").count
        return count >= 12 ? min(8, count / 3) : 0
    }
    /// Up to 20 slides, never one without a cover (board rule).
    private var heroItems: [MusicItem] {
        let isAlbum: (MusicItem) -> Bool = { $0.kind == .album || $0.kind == .single }
        let hasCover: (MusicItem) -> Bool = { MusicCatalogArtwork.hasKnownArtwork($0) && !MusicArtworkGate.shared.isHidden($0) }
        var slides: [MusicItem]
        switch banner {
        case .releases: slides = Array(feedItems("releases").prefix(heroReleaseCount))
        case .added: slides = Array(addedAlbums.filter { isAlbum($0) && hasCover($0) }.prefix(20))
        case .recent: slides = Array(feedItems("recent").filter { $0.kind != .song && $0.kind != .video }.prefix(20))
        case .mixes: slides = Array(feedItems("mixes").filter { $0.kind == .playlist }.prefix(20))
        }
        slides = slides.filter(hasCover)
        // Always twenty when the library allows: top up with the newest library albums.
        if slides.count < 20 {
            let known = Set(slides.map(\.id))
            slides += addedAlbums.filter { isAlbum($0) && hasCover($0) && !known.contains($0.id) }.prefix(20 - slides.count)
        }
        return slides
    }
    @State private var showingUnified = false
    @State private var unifiedTab: MusicUnifiedLibraryView.Tab = .albums
    @State private var unifiedIndex: MusicUnifiedIndex?
    @State private var addedAlbums: [MusicItem] = []
    @State private var frequentAlbums: [MusicItem] = []
    @State private var personalSuggestions: [MusicItem] = []
    @State private var pendingSuggestions: [MusicItem]?
    @State private var personalLoading = true
    @State private var personalVisible = false
    @State private var personalCacheKey = ""
    @State private var recommendationRetry = UUID()
    private let personalShelfKey = "unified-recommendations"
    private var tasteKey: String {
        MusicPersonalShelfCache.key(sources: catalogStore.catalog.sources, accountRevision: accountRevision,
                                    browserRevision: browserRevision, language: language, excluded: library.excludedArtists)
    }
    @State private var personalRevision = UUID()
    private var hasImportedTaste: Bool { !catalogStore.index.tracks.isEmpty }
    private var hasTaste: Bool { hasImportedTaste || !accountLikes.isEmpty || !accountLibrary.isEmpty || !library.favorites.isEmpty || !library.albums.isEmpty }
    private var librarySignature: String {
        [catalogStore.revision.uuidString, String(accountRevision), String(browserRevision),
         accountLibrary.map { $0.id + ":" + String($0.items.count) }.joined(separator: "|"),
         String(accountLikes.count), localRevision.uuidString, String(diskLibrary.tracks.count), String(verifiedAccountPlaylists.count)].joined(separator: ";")
    }
    @State private var diskLibrary = MusicServerLibrary()
    @State private var catalogSelection: Task<Void, Never>?
    private var catalogStore: MusicCatalogStore { MusicCatalogStore.shared(profileID) }

    private var feedActive: Bool {
        artworkActive && destinations.isEmpty && expandedShelf == nil && selectedMood == nil && !showingUnified
    }
    private var canWork: Bool { feedActive && scenePhase == .active }
    private var shouldRefreshPersonal: Bool {
        shelfConfig.contains { $0.enabled && [.mixes, .discoveryTracks, .discoveryAlbums, .discoveryArtists, .newThisWeek].contains($0.kind) }
    }
    private var library: MusicLocalLibrary { cachedLibrary }
    private var customSignature: String {
        shelfConfig.filter { $0.enabled && ($0.isCustom || $0.genreID != nil) }.map(\.id).joined(separator: "|") + language.rawValue
    }
    private var playlistValidationKey: String {
        if !canWork { return "" }
        return snapshot.map { "\($0.revision):\($0.fetchedAt.timeIntervalSince1970)" } ?? ""
    }
    private var emptyAccountLibrary: Bool {
        guard accountConnected, let snapshot else { return false }
        return !snapshot.partial && snapshot.likes.isEmpty && snapshot.library.allSatisfy { $0.items.isEmpty }
    }
    let openNavigation: (() -> Void)?
    let openPlayer: () -> Void
    @Environment(MusicPlayer.self) private var player
    @State private var releaseMemo = ReleaseMemo()
    @State private var client: YTMusicClient
    @State private var releases: [MusicItem] = []
    @State private var moods: [MusicMood] = []
    @State private var shelves: [MusicShelf] = []
    @State private var continuation: String?
    @State private var loading = true
    @State private var loadingMore = false
    @State private var loadFailed = false
    @State private var requestID = UUID()
    @State private var destinations: [MusicItem] = []
    @State private var selectedMood: MusicMood?
    @State private var returningMoodID: String?
    @FocusState.Binding private var moodFocus: String?
    /// Holds focus on a genre page while it loads or has nothing to show:
    /// with nothing focused, Back would leave the app instead of the page.
    @FocusState.Binding private var moodAnchorFocused: Bool
    @FocusState.Binding private var moodCardFocus: String?
    @State private var moodFocusPlaced = false
    @State private var moodShelves: [MusicShelf] = []
    @State private var moodLoading = false
    @State private var moodFailed = false
    @FocusState.Binding private var perfFocus: String?
    @State private var perfRow: String?
    @State private var perfColumn = 0
    #if DEBUG
    @State private var testSong: MusicItem?
    #endif

    /// The page's focus states live in a small owner view (MusicFocusOwner):
    /// a view that owns @FocusState is re-evaluated on every focus move in the
    /// app (measured on Office: this whole page 3 times per swipe).
    struct Focus {
        let customize: FocusState<Bool>.Binding
        let mood: FocusState<String?>.Binding
        let moodAnchor: FocusState<Bool>.Binding
        let moodCard: FocusState<String?>.Binding
        let perf: FocusState<String?>.Binding
    }

    init(profileID: UUID, language: AppLanguage, openNavigation: (() -> Void)?, openPlayer: @escaping () -> Void,
         requestedDestination: Binding<MusicItem?> = .constant(nil), focus: Focus) {
        _customizeFocused = focus.customize
        _moodFocus = focus.mood
        _moodAnchorFocused = focus.moodAnchor
        _moodCardFocus = focus.moodCard
        _perfFocus = focus.perf
        self.profileID = profileID
        MusicShelfStore.migrateToApprovedLayout(profileID)
        let savedHome = MusicComposedHome.load(profileID)
        _composedHome = State(initialValue: savedHome)
        _homeFromSaved = State(initialValue: savedHome != nil)
        _requestedDestination = requestedDestination
        _libraryData = MusicProfileValue(MusicLocalLibrary.key(profileID), fallback: Data())
        _shelfData = AppStorage(wrappedValue: Data(), MusicShelfStore.key(profileID))
        _historyData = MusicProfileValue(MusicShelfStore.recentKey(profileID), fallback: Data())
        _bannerSource = MusicProfileValue(MusicBannerSource.key(profileID), fallback: MusicBannerSource.releases.rawValue)
        _cachedLibrary = State(initialValue: MusicLocalLibrary.forProfile(profileID))
        _homeLayout = State(initialValue: MusicHomeLayoutStore.load(profileID, config: MusicShelfStore.load(profileID)))
        _accountRevision = AppStorage(wrappedValue: 0, YouTubeAccount.revisionKey(profileID))
        _browserRevision = AppStorage(wrappedValue: 0, BrowserMusicSnapshot.revisionKey(profileID))
        self.language = language
        self.openNavigation = openNavigation
        self.openPlayer = openPlayer
        _client = State(initialValue: YTMusicClient(language: language))
        let revision = UserDefaults.standard.integer(forKey: YouTubeAccount.revisionKey(profileID))
        _verifiedAccountPlaylists = State(initialValue: MusicShelfStore.verifiedPlaylistIDs(profileID, revision: revision))
        let initialKey = MusicPersonalShelfCache.key(sources: MusicCatalogStore.shared(profileID).catalog.sources,
            accountRevision: revision, browserRevision: UserDefaults.standard.integer(forKey: BrowserMusicSnapshot.revisionKey(profileID)), language: language, excluded: MusicLocalLibrary.forProfile(profileID).excludedArtists)
        _personalCacheKey = State(initialValue: initialKey)
        if let saved = MusicPersonalShelfCache.read(profileID, key: initialKey) {
            _personalSuggestions = State(initialValue: MusicLocalLibrary.forProfile(profileID).visible(saved.items))
            _personalLoading = State(initialValue: false)
        }
        if let saved = BrowserMusicSnapshot.read(profileID) {
            _browserSnapshot = State(initialValue: saved)
            _accountConnected = State(initialValue: true)
            _accountLikes = State(initialValue: saved.payload.likes)
            _accountLibrary = State(initialValue: Self.browserLibrary(saved.payload))
            _shelves = State(initialValue: Self.browserHome(saved.payload))
            let cachedDiscovery = MusicAccountSnapshot.read(profileID: profileID, revision: revision)?.discovery
            _discoveryShelves = State(initialValue: cachedDiscovery?.shelves ?? [])
            _releases = State(initialValue: cachedDiscovery?.releases ?? [])
            _moods = State(initialValue: cachedDiscovery?.moods ?? [])
            _likesVerifiedByMusic = State(initialValue: true)
            _hasPersonalHome = State(initialValue: !saved.payload.home.isEmpty)
            _loading = State(initialValue: false)
        } else if let saved = MusicAccountSnapshot.read(profileID: profileID, revision: revision) {
            _snapshot = State(initialValue: saved)
            _snapshotRevision = State(initialValue: revision)
            _accountConnected = State(initialValue: true)
            _accountLikes = State(initialValue: saved.likes)
            _accountLibrary = State(initialValue: MusicCatalogMatch.deduplicatedLibrary(saved.library, likes: saved.likes))
            _discoveryShelves = State(initialValue: saved.discovery?.shelves ?? [])
            _releases = State(initialValue: saved.discovery?.algorithmVersion == MusicDiscovery.version ? (saved.discovery?.releases ?? []) : [])
            _shelves = State(initialValue: saved.home)
            _moods = State(initialValue: saved.moods)
            _accountFailed = State(initialValue: saved.partial)
            _likesVerifiedByMusic = State(initialValue: saved.likesVerifiedByMusic)
            _hasPersonalHome = State(initialValue: !saved.home.isEmpty)
            _loading = State(initialValue: false)
        }
    }

    private var perfRows: [(String, [MusicItem])] {
        guard PerfProbe.musicAutopilot else { return [] }
        var rows: [(String, [MusicItem])] = []
        if !releases.isEmpty { rows.append((accountConnected ? "releases" : L("New Releases"), releases)) }
        if accountConnected {
            if !accountLikes.isEmpty { rows.append(("likes", accountLikes)) }
            rows += discoveryShelves.map { ($0.id, $0.id == recommendationKey && !recommendationItems.isEmpty ? recommendationItems : $0.items) }
            rows += accountLibrary.map { ($0.id, $0.items) }
        }
        rows += shelves.map { ($0.id, $0.items) }
        return rows.map { ($0.0, library.visible($0.1)) }.filter { !$0.1.isEmpty }
    }

    private func perfStep(_ step: PerfProbe.Step?, reader: ScrollViewProxy) {
        if PerfProbe.rowsAutopilot, case .libraryOpen? = step { openUnified(.albums); return }
        guard PerfProbe.musicAutopilot else { return }
        switch step {
        case .musicRight(let column):
            guard let (key, index) = PerfProbe.shared.musicHorizontalTarget(column: column) else { return }
            if column == 0 { reader.scrollTo(key, anchor: .center) }
            perfRow = key
            perfColumn = index
            perfFocus = key + "|" + String(index)
        case .musicDown(let row):
            guard let (key, index) = PerfProbe.shared.musicTarget(row: row, column: 0) else { return }
            withAnimation(.easeInOut(duration: 0.22)) { reader.scrollTo(key, anchor: .center) }
            perfRow = key
            perfColumn = index
            perfFocus = key + "|0"
        case .musicAlbum:
            if let album = PerfProbe.shared.musicAlbumTarget() { selectItem(album) }
        case .musicBack:
            if !destinations.isEmpty { destinations.removeLast() }
        default: break
        }
    }

    private var feedDebugSong: MusicItem? {
        #if DEBUG
        return testSong
        #else
        return nil
        #endif
    }

    private var musicScreen: some View {
        let rows = homeRows
        return ZStack(alignment: .topTrailing) {
            ScrollViewReader { perfReader in
            MusicFrozenFeed(frozen: !feedActive) {
            ScrollView {
                // A plain VStack (about ten rows, each lazy inside): exact content
                // height, so the end of the page never shows empty space.
                VStack(alignment: .leading, spacing: MusicHomeMetrics.betweenShelves) {
                    if showingAccountLikes {
                        accountTrackList(title: L("Liked music"), tracks: accountLikes)
                    } else if showingFavorites {
                        if !library.albums.isEmpty { itemShelf(L("Albums"), items: library.albums) }
                        localTracks(title: L("Favorites"), tracks: library.favorites)
                    } else if let id = localSelection, let playlist = library.playlists.first(where: { $0.id == id }) {
                        localTracks(title: playlist.name, tracks: playlist.tracks)
                    } else if composedHome == nil && selectedChip == nil {
                        // First opening without a saved home: a still skeleton of the same layout.
                        MusicHomeSkeleton()
                    } else {
                        MusicHomeFeedView(chips: homeChips, selectedChip: selectedChip, rows: rows,
                                          loadingChip: chipLoading, language: language, libraryRevision: localRevision,
                                          emptyAccount: accountConnected && emptyAccountLibrary,
                                          focus: MusicHomeRowFocus(memory: homeFocus, openNavigation: openNavigation),
                                          selectChip: selectChip, select: homeSelect, openRelated: selectItem) {
                            localLibraryShelf(includeFavorites: !shelfConfig.contains { $0.kind == .likes && $0.enabled })
                        }
                        .equatable()
                        Button {
                            NotificationCenter.default.post(name: .musicOpenShelfSettings, object: nil)
                        } label: {
                            MusicPillLabel(title: L("Customize Shelves"), symbol: "slider.horizontal.3")
                        }
                        .buttonStyle(LabelOnlyButtonStyle())
                        .focusEffectDisabled()
                        .accessibilityIdentifier("music.customizeShelves")
                        .focused($customizeFocused)
                        .id("music.customize")
                        .padding(.horizontal, Theme.Spacing.screenH)
                        // Full width: Down from any card of the row above lands here.
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .focusSection()
                        if loadFailed && (!accountConnected || (accountLikes.isEmpty && accountLibrary.isEmpty &&
                            discoveryShelves.isEmpty && shelves.isEmpty && !accountSyncing)) {
                            retryView { Task { await load(force: true) } }
                        }
                    }
                    if let error = player.lastError, !error.isEmpty {
                        Text(error).font(Theme.Typography.detailItemMeta)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, Theme.Spacing.screenH)
                    }
                }
                .padding(.top, 136)
                .padding(.bottom, 96)
                .id("music.top")
            }
            .scrollClipDisabled()
            .onScrollGeometryChange(for: Bool.self, of: { $0.contentOffset.y + $0.contentInsets.top < 60 }) { _, top in
                if homeAtTop != top { homeAtTop = top }
                if MusicChromeFocus.shared.scrolled == top { MusicChromeFocus.shared.scrolled = !top }
            }
            }
            .equatable()
            .overlay(alignment: .topTrailing) {
                // Fixed at the navigation level, like the section capsule (board 1).
                // A full-width section so Up from the banner and Right from
                // the «Music» pill both land on it.
                let homeFeed = !homeChips.isEmpty && !showingAccountLikes && !showingFavorites && localSelection == nil
                MusicLibraryPill(homeFeed: homeFeed) { openUnified(.albums) }
                    // Leaves with the page when it scrolls, back at the top: never over a shelf.
                    .opacity(homeFeed && !homeAtTop ? 0 : 1)
                    .disabled(homeFeed && !homeAtTop)
                    .animation(.easeInOut(duration: 0.25), value: homeAtTop)
                    .padding(.top, 48)
                    .padding(.trailing, Theme.Spacing.screenH)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .focusSection()
            }
            .onChange(of: homeTopRequest) { _, _ in
                withAnimation(.easeInOut(duration: 0.35)) { perfReader.scrollTo("music.top", anchor: .top) }
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(60))
                    NotificationCenter.default.post(name: .musicFocusHero, object: nil)
                }
            }
            #if DEBUG
            .task {
                // Screenshots of lower shelves without a remote: CINE_DEBUG_MUSIC_SCROLL=<row id>.
                guard let row = ProcessInfo.processInfo.environment["CINE_DEBUG_MUSIC_SCROLL"] else { return }
                try? await Task.sleep(for: .seconds(8))
                let parts = row.split(separator: "@")
                if parts[0] == "end" {
                    // Walk the lazy feed so every row exists, then go to the end.
                    for section in feed {
                        perfReader.scrollTo(section.id, anchor: .top)
                        try? await Task.sleep(for: .milliseconds(250))
                    }
                    perfReader.scrollTo("music.customize", anchor: .bottom)
                    try? await Task.sleep(for: .milliseconds(400))
                    customizeFocused = true
                    return
                }
                perfReader.scrollTo(String(parts[0]), anchor: parts.count > 1 ? .bottom : .top)
                if row == "music.moods" {
                    try? await Task.sleep(for: .milliseconds(500))
                    moodFocus = moods.first?.id
                }
            }
            #endif
            .onReceive(PerfProbe.steps) { note in
                perfStep(note.userInfo?["step"] as? PerfProbe.Step, reader: perfReader)
            }
            .task(id: returningMoodID) {
                guard let id = returningMoodID, selectedMood == nil else { return }
                // The original feed and its horizontal grid remain mounted.
                // Restore the exact originating button after reenabling the feed.
                await Task.yield()
                guard !Task.isCancelled, selectedMood == nil else { return }
                moodFocus = id
                try? await Task.sleep(for: .milliseconds(120))
                guard !Task.isCancelled, selectedMood == nil else { return }
                if moodFocus != id {
                    perfReader.scrollTo("music.moods")
                    await Task.yield()
                    guard !Task.isCancelled, selectedMood == nil else { return }
                    moodFocus = id
                }
                returningMoodID = nil
            }
            }
            .environment(\.musicArtworkActive, artworkActive && destinations.isEmpty && expandedShelf == nil && selectedMood == nil && !showingUnified)
            .opacity(destinations.isEmpty && expandedShelf == nil && selectedMood == nil && !showingUnified ? 1 : 0)
            .disabled(!destinations.isEmpty || expandedShelf != nil || selectedMood != nil || showingUnified)
            .accessibilityHidden(!destinations.isEmpty || expandedShelf != nil || selectedMood != nil || showingUnified)
            if let selectedMood {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 68) {
                        moodContent(selectedMood)
                    }
                    .padding(.top, 136)
                    .padding(.bottom, 132)
                }
                .scrollClipDisabled()
                .musicBackToTop()
                .id(selectedMood.id)
                .environment(\.musicArtworkActive, artworkActive && destinations.isEmpty && expandedShelf == nil)
                .opacity(destinations.isEmpty && expandedShelf == nil ? 1 : 0)
                .disabled(!destinations.isEmpty || expandedShelf != nil)
                .accessibilityHidden(!destinations.isEmpty || expandedShelf != nil)
                .focusSection()
            }
            if let expandedShelf {
                expandedGrid(expandedShelf)
                    .environment(\.musicArtworkActive, artworkActive && destinations.isEmpty)
                    .opacity(destinations.isEmpty ? 1 : 0)
                    .disabled(!destinations.isEmpty)
                    .accessibilityHidden(!destinations.isEmpty)
            }
            if showingUnified, let index = unifiedIndex {
                MusicUnifiedLibraryView(index: index, language: language, tab: $unifiedTab, select: selectItem, play: { items, offset, title, shuffle in
                    player.shuffle = false
                    player.play(queue: shuffle ? items.shuffled() : items, startAt: offset, source: title)
                    openPlayer()
                }, presented: destinations.isEmpty && artworkActive, backToNavigation: true, sources: catalogStore.catalog.sources, recentlyAdded: addedAlbums, close: { showingUnified = false })
                .environment(\.musicArtworkActive, artworkActive && destinations.isEmpty)
                .opacity(destinations.isEmpty ? 1 : 0)
                .disabled(!destinations.isEmpty)
                .accessibilityHidden(!destinations.isEmpty)
            }
            if let destination = destinations.last {
                MusicDestinationView(item: destination, profileID: profileID,
                                     client: client,
                                     select: selectItem,
                                     showPlayer: openPlayer,
                                     initialCollection: importedCollection(destination),
                                     initialArtistAlbums: unifiedIndex?.artistAlbums[destination.id] ?? catalogStore.index.artistAlbums[destination.id] ?? [],
                                     initialArtistTracks: unifiedIndex?.collections[destination.id] ?? catalogStore.index.collectionTracks[destination.id] ?? [],
                                     televisionLibrary: browserSnapshot == nil && accountConnected && personalItemIDs.contains(destination.id) &&
                                         (destination.kind == .playlist || destination.kind == .album || destination.kind == .single))
                    .id(destination)
            }

        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea()
        .focusSection()
        .focusScope(feedFocusScope)
        .background { FocusResetOnRequest(trigger: feedFocusReset, scope: feedFocusScope) }
        .onMoveCommand { _ in
            // Library, album pages and the feed alike: background artwork work pauses.
            if feedActive { feedFocus.lastMove = Date(); MusicArtworkGate.shared.noteNavigation() }
            Task { await MusicCatalogArtwork.shared.noteNavigation() }
        }
        .onChange(of: feedActive, initial: true) { _, active in
            if !active { feedFocus.suspend() }
        }
        .task(id: feedActive) {
            guard feedActive else { return }
            guard returningMoodID == nil, feedFocus.beginRestore() else {
                feedFocus.finishRestore()
                // The YouTube Music home: back on the card that had focus.
                guard returningMoodID == nil else { return }
                await Task.yield()
                homeFocus.restoreLast()
                try? await Task.sleep(for: .milliseconds(120))
                guard !Task.isCancelled else { return }
                homeFocus.restoreLast()
                homeFocus.finish()
                return
            }
            defer { feedFocus.finishRestore() }
            await Task.yield()
            guard !Task.isCancelled else { return }
            feedFocus.restore()
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            feedFocus.restore()
        }
        .onChange(of: artworkActive) { wasActive, active in
            guard !wasActive, active, feedActive, feedFocus.lastID == nil, homeFocus.lastRow == nil else { return }
            // The full-screen player removes the focused view. Restore the
            // existing feed's focus scope after it becomes enabled again.
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(120))
                guard artworkActive else { return }
                feedFocusReset += 1
            }
        }
        .onExitCommand(perform: openNavigation == nil || (showingUnified && destinations.isEmpty) ? nil : {
            if !destinations.isEmpty {
                destinations.removeLast()
            } else if showingUnified {
                // The library owns Back: first return to its category bar.
                return
            } else if expandedShelf != nil {
                stopRecommendationLoading()
                expandedShelf = nil
            } else if showingAccountLikes {
                showingAccountLikes = false
            } else if showingFavorites || localSelection != nil {
                showingFavorites = false
                localSelection = nil
            } else if let mood = selectedMood {
                selectedMood = nil
                moodShelves = []
                returningMoodID = mood.id
            } else { homeBack() }
        })
        #if DEBUG
        .task {
            // Back chain without a remote: CINE_DEBUG_MUSIC_BACK=<presses>.
            if ProcessInfo.processInfo.environment["CINE_DEBUG_MUSIC_FOCUS"] == "openShelves" {
                try? await Task.sleep(for: .seconds(9))
                NotificationCenter.default.post(name: .musicOpenShelfSettings, object: nil)
            }
            if ProcessInfo.processInfo.environment["CINE_DEBUG_MUSIC_FOCUS"] == "customize" {
                try? await Task.sleep(for: .seconds(9))
                customizeFocused = true
            }
            guard let count = ProcessInfo.processInfo.environment["CINE_DEBUG_MUSIC_BACK"].flatMap(Int.init) else { return }
            try? await Task.sleep(for: .seconds(11))
            for _ in 0..<count {
                homeBack()
                try? await Task.sleep(for: .seconds(2))
            }
        }
        #endif
    }

    /// Back chain on the Music home (Apple TV): 1) to the top of the page and
    /// the chips, 2) to the «Music» navigation pill (Right reaches the
    /// library), 3) Back there opens the navigation (RootView).
    private func homeBack() {
        let chrome = MusicChromeFocus.shared
        if !homeAtTop || (!homeChips.isEmpty && !chrome.heroFocused && !chrome.pillFocused) {
            homeTopRequest += 1
        } else {
            chrome.navReachable = true
            NotificationCenter.default.post(name: .musicFocusNavigation, object: nil)
        }
    }

    private var synchronizedScreen: some View {
        musicScreen.task(id: "\(language.rawValue):\(accountRevision):\(browserRevision)") {
            #if DEBUG
            await load(force: ProcessInfo.processInfo.arguments.contains("-CINEMusicDiagnostics"))
            #else
            await load()
            #endif
        }
        #if DEBUG
        .task(id: discoveryShelves.first(where: { $0.id == recommendationKey })?.items.count) {
            guard ProcessInfo.processInfo.arguments.contains("-CINERecommendationDiagnostics"),
                  expandedShelf == nil,
                  let shelf = discoveryShelves.first(where: { $0.id == recommendationKey }),
                  !accountLikes.isEmpty else { return }
            openShelf(title: L(shelf.title), key: shelf.id, items: shelf.items, queuePlayback: true)
        }
        #endif
        .task(id: PerfProbe.musicAutopilot ? perfRows.map { $0.0 + ":" + String($0.1.count) }.joined(separator: "|") : "") {
            if PerfProbe.musicAutopilot { PerfProbe.shared.setMusicRows(perfRows) }
        }
        .task(id: PerfProbe.rowsAutopilot ? (composedHome?.shelves.map(\.key).joined(separator: "|") ?? "") : "") {
            // The rows autopilot walks the shelves of the Music home as shown.
            if PerfProbe.rowsAutopilot, let shelves = composedHome?.shelves {
                PerfProbe.shared.setMusicRows(shelves.map { ($0.key, Array($0.items.prefix(MusicHomeMetrics.cardRowLimit))) })
            }
        }
        .onChange(of: requestedDestination, initial: true) { _, destination in
            guard let destination else { return }
            selectItem(destination)
            requestedDestination = nil
        }
        .onChange(of: libraryData, initial: true) { _, value in
            cachedLibrary = MusicLocalLibrary.forProfile(profileID, data: value)
            localRevision = UUID()
        }
        .onDisappear { stopRecommendationLoading(); catalogSelection?.cancel() }
        .task(id: librarySignature) { await rebuildUnifiedIndex() }
        .task(id: unifiedIndex?.artists.count ?? 0) { await refreshReleases() }
        .task {
            let disk = await MusicServerLibrary.load()
            guard !Task.isCancelled else { return }
            diskLibrary = disk
            MusicDiskIndex.shared.update(disk)
        }
    }

    private var recommendationsScreen: some View {
        synchronizedScreen.task(id: personalRevision.uuidString + recommendationRetry.uuidString + String(canWork) + String(shouldRefreshPersonal)) { await refreshPersonalShelves() }
    }

    private var feedSignals: MusicFeedSignals {
        MusicFeedSignals(config: shelfConfig, weekly: weeklyReleases, recent: recentItems,
                         frequent: frequentAlbums, personal: personalSuggestions, custom: customItems,
                         moods: !moods.isEmpty, home: shelves, charts: chartShelves,
                         related: relatedShelves, discovery: discoveryShelves)
    }

    private var feedObservationScreen: some View {
        recommendationsScreen
            .onChange(of: shelfData, initial: true) { _, value in
                rawShelfConfig = MusicShelfStore.decode(value)
                shelfConfig = effectiveConfig(rawShelfConfig, layout: homeLayout)
            }
            .onChange(of: homeLayout) { _, layout in shelfConfig = effectiveConfig(rawShelfConfig, layout: layout) }
            .onReceive(NotificationCenter.default.publisher(for: MusicHomeLayoutStore.changed)) { note in
                guard note.object as? UUID == profileID else { return }
                let saved = MusicHomeLayoutStore.load(profileID, config: rawShelfConfig)
                if saved != homeLayout { homeLayout = saved }
            }
            .task(id: "\(language.rawValue):\(accountRevision)") { await loadHome() }
            .task {
                // First opening: the composed page after 3 s at the latest.
                try? await Task.sleep(for: .seconds(3))
                guard !Task.isCancelled else { return }
                homeWaitOver = true
                composeHome()
            }
            .onChange(of: personalTopics) { _, _ in composeHome() }
            .task(id: selectedChip) { await loadChip() }
            .onChange(of: feedSignals) { _, _ in feedRevision = UUID() }
    }

    private var feedScreen: some View {
        let artworkRevision = personalRevision.uuidString + String(canWork)
        return feedObservationScreen
            .task(id: feedRevision) { await prepareFeed() }
            .onReceive(NotificationCenter.default.publisher(for: .musicShowPlayer)) { _ in openPlayer() }
            .onChange(of: showingUnified && destinations.isEmpty, initial: true) { _, library in
                NavigationPillOverride.shared.set(library ? L("Music Library") : nil, symbol: library ? "books.vertical.fill" : nil)
                let chrome = MusicChromeFocus.shared
                if chrome.libraryOpen != library { chrome.libraryOpen = library }
                if !library && chrome.libraryTop { chrome.libraryTop = false }
            }
            .onReceive(NotificationCenter.default.publisher(for: .musicCloseLibrary)) { _ in
                guard showingUnified, destinations.isEmpty else { return }
                showingUnified = false
            }
            .onDisappear { NavigationPillOverride.shared.set(nil) }
            .onChange(of: MusicArtworkGate.shared.revision) { _, _ in feedRevision = UUID() }
            .onReceive(NotificationCenter.default.publisher(for: MusicCatalogArtwork.confirmed)) { _ in
                // Newly confirmed covers join the shelves at most every 30 s:
                // rebuilding the whole feed more often makes scrolling stutter.
                guard Date().timeIntervalSince(lastArtworkRebuild) > 30 else { return }
                lastArtworkRebuild = Date()
                feedRevision = UUID()
            }
            .onChange(of: destinations.isEmpty && expandedShelf == nil && selectedMood == nil && !showingUnified, initial: true) { _, home in
                MusicChromeFocus.shared.atHome = home
                if !home {
                    MusicChromeFocus.shared.heroFocused = false
                    MusicChromeFocus.shared.pillFocused = false
                    MusicChromeFocus.shared.navReachable = false
                }
            }
            .task(id: artworkRevision, priority: .utility) { await restoreLibraryArtwork() }
            .task(id: playlistValidationKey) { await verifyAccountPlaylists() }
            .task(id: canWork) { await repairListeningHistory() }
    }

    var body: some View {
        let _ = CineRenderTrace.log("MusicView")
        #if DEBUG
        let _ = PerfProbe.enabled ? Self._printChanges() : ()
        #endif
        feedScreen
        .fullScreenCover(item: $downloadItem) { item in
            LibraryReleasePicker(target: .music(item)) {}
        }
        .onChange(of: feed.filter { $0.group == MusicFeedInput.historyGroup }.map(\.id)) { _, _ in rememberHome() }
        .onChange(of: releases, initial: true) { _, value in
            // Restore before the first discovery update can overwrite the cache.
            if weeklyReleases.isEmpty, let data = MusicProfileFiles.value(for: Self.releaseCacheKey(profileID)) as? Data,
               let cached = try? JSONDecoder().decode([MusicItem].self, from: data) {
                mergeReleases(cached)
            }
            mergeReleases(value)
        }
        .onAppear {
            player.historyKey = MusicShelfStore.recentKey(profileID)
            recentItems = MusicRecentHistory.read(MusicShelfStore.recentKey(profileID))
        }
        .onChange(of: historyData) { _, _ in
            recentItems = MusicRecentHistory.read(MusicShelfStore.recentKey(profileID))
        }
        .task(id: player.current?.id) {
            guard let index = unifiedIndex else { return }
            let profile = profileID
            let frequent = await Task.detached(priority: .utility) {
                MusicAlbumActivity.frequent(index.albums, profileID: profile)
            }.value
            if !Task.isCancelled { frequentAlbums = frequent }
        }
        .task(id: shelfConfig.contains { $0.kind == .charts && $0.enabled } ? language.rawValue : "") {
            guard shelfConfig.contains(where: { $0.kind == .charts && $0.enabled }), chartShelves.isEmpty else { return }
            await loadCharts()
        }
        .task(id: customSignature) { await loadCustomShelves() }
        #if DEBUG
        .task { await debugOpen() }
        #endif
        .task(id: selectedMood?.id) {
            guard let mood = selectedMood else { return }
            await loadMood(mood)
        }
    }

    @MainActor private func rebuildUnifiedIndex() async {
        let catalog = catalogStore.index
        let local = library
        let account = accountLibrary.flatMap(\.items)
        let likes = accountLikes
        let tracks = browserSnapshot?.payload.playlistTracks ?? [:]
        let disk = diskLibrary
        let verified = verifiedAccountPlaylists
        let profile = profileID
        let preparation = Task.detached(priority: .userInitiated) {
            let index = MusicUnifiedIndex(catalog: catalog, local: local, account: account, accountLikes: likes, accountTracks: tracks, disk: disk, verifiedPlaylists: verified)
            return (index, MusicAlbumActivity.recent(index.albums, profileID: profile),
                    MusicAlbumActivity.frequent(index.albums, profileID: profile))
        }
        let (index, added, frequent) = await preparation.value
        guard !Task.isCancelled else { return }
        unifiedIndex = index
        addedAlbums = added
        frequentAlbums = frequent
        feedRevision = UUID()
        let key = tasteKey
        if personalCacheKey != key {
            personalCacheKey = key
            personalSuggestions = library.visible(MusicPersonalShelfCache.latest(profileID)?.items ?? [])
            pendingSuggestions = nil
        }
        personalRevision = UUID()
    }

    @MainActor private func refreshPersonalShelves() async {
        guard canWork, shouldRefreshPersonal, let index = unifiedIndex, !index.songs.isEmpty else { return }
        relatedShelves = MusicPersonalShelfCache.related(profileID)
        let key = tasteKey
        var refreshDate = MusicPersonalShelfCache.read(profileID, key: key)?.date
        while !Task.isCancelled {
            let elapsed = refreshDate.map { Date().timeIntervalSince($0) } ?? MusicPersonalShelfCache.interval
            if elapsed < MusicPersonalShelfCache.interval {
                try? await Task.sleep(for: .seconds(MusicPersonalShelfCache.interval - max(0, elapsed)))
                guard !Task.isCancelled else { return }
            }
            // Yield network work while the user is in the player or a detail view.
            while !artworkActive || !destinations.isEmpty || expandedShelf != nil || showingUnified {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled else { return }
            }
            guard key == tasteKey else { return }
            personalLoading = true
            let sources = catalogStore.catalog.sources
            let exclusions = library
            let recent = exclusions.visible(MusicRecentHistory.read(MusicShelfStore.recentKey(profileID)))
            let youtube = exclusions.visible(accountLikes + accountLibrary.flatMap(\.items).filter { $0.kind == .song || $0.kind == .video })
            let rotation = Int(Date().timeIntervalSince1970 / MusicPersonalShelfCache.interval)
            let seeds = await Task.detached(priority: .utility) {
                let appleIndex = MusicCatalogIndex(.init(sources: sources.filter { $0.importService == .appleMusic }))
                let spotifyIndex = MusicCatalogIndex(.init(sources: sources.filter { $0.importService == .spotify }))
                return MusicDiscovery.balancedSeeds(liked: index.liked, recent: recent, all: index.songs,
                    apple: exclusions.visible(appleIndex.liked.isEmpty ? appleIndex.tracks : appleIndex.liked),
                    spotify: exclusions.visible(spotifyIndex.liked.isEmpty ? spotifyIndex.tracks : spotifyIndex.liked),
                    youtube: youtube, rotation: rotation)
            }.value
            guard !Task.isCancelled else { return }
            let suggestions = exclusions.visible(await MusicDiscovery.personalRecommendations(seeds: seeds, library: index.songs, language: language))
            let related = await Task.detached(priority: .utility) {
                MusicDiscovery.relatedShelves(tracks: suggestions, library: index)
            }.value
            guard !Task.isCancelled, key == tasteKey else { return }
            personalLoading = false
            if !suggestions.isEmpty {
                MusicPersonalShelfCache.save(suggestions, profileID: profileID, key: key)
                MusicPersonalShelfCache.saveRelated(related, profileID: profileID)
                relatedShelves = MusicPersonalShelfCache.related(profileID)
                if personalSuggestions.isEmpty || !personalVisible { personalSuggestions = suggestions }
                else { pendingSuggestions = suggestions }
                refreshDate = Date()
            } else {
                // Preserve last good result and retry failures without clearing the row.
                try? await Task.sleep(for: .seconds(900))
                guard !Task.isCancelled else { return }
            }
        }
    }

    @MainActor private func restoreLibraryArtwork() async {
        guard canWork, let index = unifiedIndex else { return }
        let worker: MusicCatalogArtwork = .shared
        await worker.warmLibrary(index, profileID: profileID, language: language)
    }

    @MainActor private func verifyAccountPlaylists() async {
        guard canWork, browserSnapshot == nil, let snapshot else { return }
        var verified = MusicShelfStore.verifiedPlaylistIDs(profileID, revision: snapshot.revision)
        let lists = snapshot.library.flatMap(\.items).filter { $0.kind == .playlist && !verified.contains($0.id) }
        for item in lists {
            guard !Task.isCancelled else { return }
            let isMusic: Bool
            do { isMusic = try await YouTubeAccount.shared.tvPlaylistHasMusic(item, profile: profileID, language: language) }
            catch { continue }
            guard !Task.isCancelled else { return }
            if isMusic {
                verified.insert(item.id)
                MusicShelfStore.saveVerifiedPlaylists(verified, profileID: profileID, revision: snapshot.revision)
            }
        }
        if !Task.isCancelled { verifiedAccountPlaylists = verified }
    }

    @MainActor private func repairListeningHistory() async {
        guard canWork else { return }
        let key = MusicShelfStore.recentKey(profileID)
        while !Task.isCancelled {
            for item in MusicRecentHistory.read(key) where MusicRecentHistory.needsRepair(item) {
                guard !Task.isCancelled else { return }
                if let repaired = await MusicCoverLookup.shared.resolve(item), !Task.isCancelled {
                    MusicRecentHistory.repair(repaired, key: key)
                }
            }
            do { try await Task.sleep(for: .seconds(900)) } catch { return }
        }
    }

    @MainActor private func loadCustomShelves() async {
        for config in shelfConfig where config.enabled && customItems[config.id] == nil {
            let items: [MusicItem]
            switch config.kind {
            case .custom(let query, let tracksOnly):
                items = await MusicCustomShelfLoader.shared.items(query: query, tracksOnly: tracksOnly, content: config.content, language: language)
            case .genre(let id):
                guard let genre = MusicGenre.named(id) else { continue }
                items = await MusicCustomShelfLoader.shared.genre(genre, language: language)
            default:
                continue
            }
            guard !Task.isCancelled else { return }
            customItems[config.id] = items
        }
    }

    private func loadCharts() async {
        guard let result = try? await YTMusicClient(language: language).charts(), !Task.isCancelled else { return }
        chartShelves = result.shelves.filter { !$0.items.isEmpty }
    }

    private func prepareFeed() async {
        let input = MusicFeedInput(config: shelfConfig, index: unifiedIndex, library: library,
                                   weekly: weeklyReleases, recent: recentItems, added: addedAlbums,
                                   frequent: frequentAlbums, personal: personalSuggestions,
                                   discovery: discoveryShelves + relatedShelves, home: shelves, charts: chartShelves, custom: customItems,
                                   history: accountLibrary.first(where: { $0.id == "browser-library-history" })?.items ?? [],
                                   moods: !moods.isEmpty, accountConnected: accountConnected,
                                   likesVerified: likesVerifiedByMusic, hasTaste: hasTaste,
                                   hidden: MusicArtworkGate.shared.hidden)
        releaseTaste = input.releaseTaste()
        let next = await Task.detached(priority: .userInitiated) { input.sections() }.value
        while !feed.isEmpty && Date().timeIntervalSince(feedFocus.lastMove) < 1.2 {
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
        }
        guard !Task.isCancelled else { return }
        if feed != next { feed = next }
        if !feedPrepared { feedPrepared = true }
        composeHome()
    }

    #if DEBUG
    /// Screenshot hooks: CINE_DEBUG_MUSIC=library|artists|ondisk|album|localalbum|player|queue|idle.
    @MainActor private func debugOpen() async {
        guard let target = ProcessInfo.processInfo.environment["CINE_DEBUG_MUSIC"] else { return }
        for _ in 0..<40 where unifiedIndex == nil { try? await Task.sleep(for: .milliseconds(500)) }
        try? await Task.sleep(for: .seconds(2))
        var albums = unifiedIndex?.albums ?? []
        if albums.isEmpty {
            // Simulator has no imported library: fall back to albums from the feed.
            for _ in 0..<30 where feed.isEmpty { try? await Task.sleep(for: .milliseconds(500)) }
            albums = feed.flatMap(\.data.items).filter { $0.kind == .album || $0.kind == .single }
            if albums.isEmpty { albums = ((try? await YTMusicClient(language: language).newReleases())?.shelves.flatMap(\.items) ?? []).filter { $0.kind == .album } }
        }
        switch target {
        case "library", "ondisk": openUnified(.albums)
        case "artists": openUnified(.artists)
        case "artist":
            let name = ProcessInfo.processInfo.environment["CINE_DEBUG_MUSIC_ARTIST"] ?? "Moderat"
            if let artist = (try? await YTMusicClient(language: language).search(name, filter: .artists))?.first(where: { $0.kind == .artist }) {
                selectItem(artist)
            }
        case "menu":
            if let album = albums.first {
                debugShowMenu?(MusicMenuRequest(item: album, language: language, open: selectItem, remove: nil))
            }
        case "album": if let album = albums.first(where: { !MusicDiskIndex.shared.contains($0) }) { selectItem(album) }
        case "localalbum": if let album = albums.first(where: { MusicDiskIndex.shared.contains($0) }) { selectItem(album) }
        case "player", "queue", "clip", "idle":
            var debugTracks: [MusicItem] = []
            let album = albums.first(where: { MusicDiskIndex.shared.contains($0) }) ?? albums.first
            if let album { debugTracks = unifiedIndex?.collections[album.id] ?? [] }
            if debugTracks.isEmpty, let album { debugTracks = ((try? await YTMusicClient(language: language).album(album.id).tracks) ?? []).map { $0.withArtwork(from: album) } }
            if let album, case let tracks = debugTracks, !tracks.isEmpty {
                player.play(queue: tracks, startAt: 0, source: album.title)
                if target != "idle" { openPlayer() }
                if target == "idle" {
                    try? await Task.sleep(for: .seconds(4))
                    MusicIdleMonitor.shared.show()
                }
            }
        default: break
        }
    }
    #endif

    /// Play the hero album from its first track (the banner has no separate page link).
    private func playRelease(_ item: MusicItem) {
        catalogSelection?.cancel()
        if let local = unifiedIndex?.collections[item.id], !local.isEmpty {
            // Library album (banner «Recently added»): play it from the library.
            player.shuffle = false
            player.play(queue: local, startAt: 0, source: item.title, continueWithRadio: false)
            openPlayer()
            return
        }
        catalogSelection = Task { @MainActor in
            guard let page = try? await client.album(item.id), !Task.isCancelled, !page.tracks.isEmpty else {
                if !Task.isCancelled { selectItem(item) }
                return
            }
            player.shuffle = false
            player.play(queue: page.tracks, startAt: 0, source: item.title, continueWithRadio: false)
            openPlayer()
        }
    }

    @ViewBuilder private func feedSection(_ section: MusicFeedSection) -> some View {
        // A shelf whose items all went hidden renders nothing at all (a
        // zero-height row would still add the stack spacing: empty space).
        if section.id != "music.moods" && !section.data.items.contains(where: { !MusicArtworkGate.shared.isHidden($0) && !library.isHidden($0) }) {
            EmptyView()
        } else if section.id == "releases" {
            let skip = banner == .releases ? heroReleaseCount : 0
            let rest = Array(section.data.items.dropFirst(skip))
            if !rest.isEmpty {
                MusicShelfRow(title: L(skip > 0 ? "More new this week" : "New this week"), rowKey: section.id,
                              data: MusicShelfData(items: rest, preview: Array(section.data.preview.dropFirst(skip))),
                              queuePlayback: false, language: language, showTitle: true,
                              perfFocus: nil, perfColumn: nil,
                              select: { selectItem($0) },
                              openRelated: selectItem, feedFocus: feedFocus,
                              seeAll: { openShelf(title: L("More new this week"), key: section.id, items: rest, queuePlayback: false) })
                    .equatable()
            }
        } else if section.id == "music.moods" {
            moodShelf
        } else if section.id == "local-library" {
            localLibraryShelf(includeFavorites: !shelfConfig.contains { $0.kind == .likes && $0.enabled })
        } else {
            MusicShelfRow(title: section.title, rowKey: section.id, data: section.data,
                          queuePlayback: section.queue, language: language, showTitle: true,
                          perfFocus: PerfProbe.musicAutopilot ? $perfFocus : nil,
                          perfColumn: PerfProbe.musicAutopilot && perfRow == section.id ? perfColumn : nil,
                          select: { selectFromShelf($0, items: section.data.items, title: section.title, queuePlayback: section.queue) },
                          openRelated: selectItem, feedFocus: feedFocus, compact: section.compact,
                          seeAll: {
                              if let tab = section.tab { openUnified(tab) }
                              else { openShelf(title: section.title, key: section.id, items: section.data.items, queuePlayback: section.queue) }
                          })
                .equatable()
                .onScrollVisibilityChange(threshold: 0.01) { visible in
                    guard section.id == personalShelfKey else { return }
                    personalVisible = visible
                    if !visible, let next = pendingSuggestions {
                        personalSuggestions = next
                        pendingSuggestions = nil
                    }
                }
                .task(id: section.id == shelves.last?.id && canWork ? continuation : nil) {
                    guard section.id == shelves.last?.id, canWork else { return }
                    await loadMore()
                }
        }
    }

    private struct ExpandedMusicShelf {
        let title: String
        let key: String
        let items: [MusicItem]
        let queuePlayback: Bool
    }

    private func selectFromShelf(_ item: MusicItem, items: [MusicItem], title: String, queuePlayback: Bool) {
        if queuePlayback, let index = items.firstIndex(where: { $0.id == item.id }) {
            player.play(queue: items, startAt: index, source: title)
            openPlayer()
        } else {
            selectItem(item)
        }
    }

    private func expandedGrid(_ shelf: ExpandedMusicShelf) -> some View {
        let items = library.visible(shelf.key == recommendationKey ? recommendationItems : shelf.items)
        return ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 30) {
                HStack(alignment: .firstTextBaseline, spacing: 24) {
                    Text(shelf.title).font(Theme.Typography.shelfTitle)
                    Text(L(shelf.queuePlayback ? "%d tracks" : "%d items", items.count))
                        .font(Theme.Typography.detailItemMeta).foregroundStyle(.secondary)
                        .accessibilityIdentifier("music.grid.count")
                }
                if shelf.queuePlayback && !items.isEmpty {
                    HStack(spacing: 24) {
                        MusicActionButton(title: L("Listen"), symbol: "play.fill") {
                            player.shuffle = false
                            player.play(queue: items, startAt: 0, source: shelf.title)
                            openPlayer()
                        }
                        MusicActionButton(title: L("Shuffle"), symbol: "shuffle") {
                            player.shuffle = false
                            player.play(queue: items.shuffled(), startAt: 0, source: shelf.title)
                            openPlayer()
                        }
                    }
                }
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(260), spacing: 36), count: 6),
                          alignment: .leading, spacing: 48) {
                    ForEach(Array(cardEntries(Array(items.prefix(gridLimit))).enumerated()), id: \.element.id) { index, entry in
                        MusicCard(item: entry.item) {
                            selectFromShelf(entry.item, items: items, title: shelf.title, queuePlayback: shelf.queuePlayback)
                        }
                        .withTrackLinks(language: language, open: selectItem)
                        .fixedCatalogCaption()
                        .onAppear {
                            if index >= min(gridLimit, items.count) - 12 {
                                if gridLimit < items.count {
                                    gridLimit += MusicCatalogMatch.gridBatchSize
                                } else if shelf.key == recommendationKey {
                                    requestMoreRecommendations()
                                }
                            }
                        }
                    }
                }
                if shelf.key == recommendationKey {
                    if recommendationLoading {
                        ProgressView().frame(maxWidth: .infinity)
                    } else if recommendationPager?.hasMore == true {
                        MusicActionButton(title: L("Load more"), symbol: "arrow.down") { requestMoreRecommendations() }
                    }
                }
            }
            .padding(.horizontal, Theme.Spacing.screenH)
            .padding(.top, 136)
            .padding(.bottom, 132)
        }
        .scrollClipDisabled()
        .scrollIndicators(.hidden)
        .musicBackToTop()
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .focusSection()
        .accessibilityIdentifier("music.grid." + shelf.key)
    }

    private func accountTrackList(title: String, tracks rawTracks: [MusicItem]) -> some View {
        let tracks = library.visible(rawTracks)
        let activeID = player.current?.id
        return LazyVStack(alignment: .leading, spacing: 18) {
            Text(title).font(Theme.Typography.shelfTitle)
            if tracks.isEmpty { Text(L("No tracks")).foregroundStyle(.secondary) }
            ForEach(tracks.enumerated(), id: \.offset) { index, track in
                MusicRow(item: track, number: index + 1, trackCount: tracks.count, active: activeID == track.id, showsArtwork: true, menuLanguage: language, openRelated: selectItem) {
                    player.play(queue: tracks, startAt: index, source: title)
                    openPlayer()
                }
            }
        }.padding(.horizontal, Theme.Spacing.screenH)
    }

    private func libraryCard(id: String, title: String, tracks: [MusicItem]) -> MusicItem {
        MusicItem(id: id, kind: .playlist, title: title,
                  subtitle: L("%d tracks", tracks.count), artists: [], album: nil,
                  thumbnail: tracks.compactMap(\.thumbnail).first, duration: nil, explicit: false, playlistId: nil)
    }

    @ViewBuilder private func localLibraryShelf(includeFavorites: Bool) -> some View {
        let saved = library
        if !saved.albums.isEmpty || !saved.artists.isEmpty || (includeFavorites && !saved.favorites.isEmpty) || !saved.playlists.isEmpty {
            VStack(alignment: .leading, spacing: 18) {
                Text(L("My music"))
                    .font(Theme.Typography.shelfTitle)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.horizontal, Theme.Spacing.screenH)
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: 36) {
                        ForEach(cardEntries(saved.visible(saved.artists))) { entry in
                            MusicCard(item: entry.item) { selectItem(entry.item) }
                        }
                        ForEach(cardEntries(saved.visible(saved.albums))) { entry in
                            MusicCard(item: entry.item) { selectItem(entry.item) }
                                .withTrackLinks(language: language, open: selectItem)
                        }
                        ForEach(cardEntries(includeFavorites ? saved.visible(saved.favorites) : [])) { entry in
                            MusicCard(item: entry.item) {
                                let tracks = library.visible(library.favorites)
                                guard let index = tracks.firstIndex(where: { $0.id == entry.item.id }) else { return }
                                player.play(queue: tracks, startAt: index, source: L("Favorites"))
                                openPlayer()
                            }
                            .withTrackLinks(language: language, open: selectItem, remove: {
                                var value = library
                                value.favorites.removeAll { $0.id == entry.item.id }
                                libraryData = value.data
                            })
                        }
                        ForEach(saved.playlists) { playlist in
                            MusicCard(item: libraryCard(id: "local-playlist." + playlist.id.uuidString,
                                                        title: playlist.name, tracks: playlist.tracks)) {
                                localSelection = playlist.id
                            }
                        }
                    }
                    .padding(.horizontal, Theme.Spacing.screenH)
                    .padding(.vertical, 16)
                }
                .scrollClipDisabled()
                .focusSection()
            }
        }
    }

    private func localTracks(title: String, tracks rawTracks: [MusicItem]) -> some View {
        let tracks = library.visible(rawTracks)
        let activeID = player.current?.id
        return LazyVStack(alignment: .leading, spacing: 18) {
            Text(title).font(Theme.Typography.shelfTitle)
            if tracks.isEmpty { Text(L("No tracks")).foregroundStyle(.secondary) }
            ForEach(tracks.enumerated(), id: \.offset) { index, track in
                MusicRow(item: track, number: index + 1, trackCount: tracks.count,
                         active: activeID == track.id, showsArtwork: true, menuLanguage: language,
                         openRelated: selectItem, remove: {
                    var value = library
                    if showingFavorites { value.favorites.removeAll { $0.id == track.id } }
                    else if let id = localSelection, let p = value.playlists.firstIndex(where: { $0.id == id }) {
                        value.playlists[p].tracks.removeAll { $0.id == track.id }
                    }
                    libraryData = value.data
                }) {
                    player.play(queue: tracks, startAt: index, source: title)
                    openPlayer()
                }
            }
        }.padding(.horizontal, Theme.Spacing.screenH)
    }

    private func itemShelf(_ title: String, items rawItems: [MusicItem], key: String? = nil, queuePlayback: Bool = false, showTitle: Bool = true,
                           cardFocus: FocusState<String?>.Binding? = nil) -> some View {
        let rowKey = key ?? title
        let data = shelfDataCache.data(key: rowKey, raw: rawItems, library: library)
        return MusicShelfRow(title: title, rowKey: rowKey, data: data, queuePlayback: queuePlayback,
                             language: language, showTitle: showTitle,
                             perfFocus: PerfProbe.musicAutopilot ? $perfFocus : nil,
                             perfColumn: PerfProbe.musicAutopilot && perfRow == rowKey ? perfColumn : nil,
                             select: { selectFromShelf($0, items: data.items, title: title, queuePlayback: queuePlayback) },
                             openRelated: selectItem,
                             cardFocus: cardFocus,
                             seeAll: { openShelf(title: title, key: rowKey, items: data.items, queuePlayback: queuePlayback) })
            .equatable()
    }

    private func openShelf(title: String, key: String, items: [MusicItem], queuePlayback: Bool) {
        gridLimit = MusicCatalogMatch.gridBatchSize
        expandedShelf = ExpandedMusicShelf(title: title, key: key, items: items, queuePlayback: queuePlayback || key == recommendationKey)
        if key == recommendationKey {
            if recommendationPager == nil {
                recommendationItems = items
                recommendationPager = MusicRecommendationPager(likes: accountLikes, existing: items)
            }
            requestMoreRecommendations()
        }
    }

    private func stopRecommendationLoading() {
        recommendationTask?.cancel()
        recommendationTask = nil
        recommendationSession = UUID()
        recommendationLoading = false
    }

    @MainActor private func requestMoreRecommendations() {
        guard expandedShelf?.key == recommendationKey, !recommendationLoading,
              recommendationPager?.hasMore == true else { return }
        let session = recommendationSession
        let catalog = YTMusicClient(language: language)
        recommendationLoading = true
        recommendationTask = Task { @MainActor in
            defer {
                if recommendationSession == session { recommendationLoading = false; recommendationTask = nil }
            }
            // Bound each fetch burst, not the size of the full shelf.
            // Reaching the end requests the next burst.
            let initialCount = recommendationItems.count
            for _ in 0..<3 {
                guard !Task.isCancelled, recommendationSession == session,
                      var pager = recommendationPager, pager.hasMore else { return }
                let batch = pager.takeSources()
                let results = await withTaskGroup(of: (Int, [MusicItem]?, String?).self) { group in
                    for (index, source) in batch.enumerated() {
                        group.addTask {
                            do {
                                let result: (tracks: [MusicItem], continuation: String?)
                                switch source {
                                case .seed(let id): result = try await catalog.radio(for: id, recommendationsOnly: true)
                                case .continuation(let token): result = try await catalog.radioContinuation(token, recommendationsOnly: true)
                                }
                                return (index, result.tracks, result.continuation)
                            } catch { return (index, nil, nil) }
                        }
                    }
                    var output: [(Int, [MusicItem]?, String?)] = []
                    for await result in group { output.append(result) }
                    return output.sorted { $0.0 < $1.0 }
                }
                guard !Task.isCancelled, recommendationSession == session else { return }
                var fresh: [MusicItem] = []
                for (index, tracks, continuation) in results {
                    if let tracks { fresh += pager.append(tracks, continuation: continuation) }
                    else { pager.retry(batch[index]) }
                }
                recommendationPager = pager
                recommendationItems += library.visible(fresh)
                musicSyncDiagnostic("recommendations-added", count: fresh.count)
                musicSyncDiagnostic("recommendations-total", count: recommendationItems.count)
                if recommendationItems.count - initialCount >= 24 { break }
            }
        }
    }

    /// Supplement a sparse monthly feed from the same artists' current-year
    /// catalog. Never wait for the full, rate-limited library walk.
    @MainActor private func refillReleases(_ index: MusicUnifiedIndex) async {
        let seeds = index.artists.map(\.title)
        func count() -> Int {
            MusicHomeStructure.releases(weeklyReleases, seeds: seeds, related: []).count
        }
        guard count() < MusicHomeStructure.minimumCards else { return }
        let year = Calendar(identifier: .gregorian).component(.year, from: Date())
        let client = YTMusicClient(language: language)
        let names = Array(index.artists.sorted {
            (index.artistAlbums[$0.id]?.count ?? 0) > (index.artistAlbums[$1.id]?.count ?? 0)
        }.prefix(32).map(\.title))
        for start in stride(from: 0, to: names.count, by: 4) {
            guard !Task.isCancelled, scenePhase == .active else { return }
            let items = await withTaskGroup(of: [MusicItem].self) { group in
                for name in names[start..<min(start + 4, names.count)] {
                    group.addTask {
                        let found = try? await client.search(name + " " + String(year), filter: .albums)
                        return MusicHomeStructure.recentSearchResults(found ?? [], artist: name)
                    }
                }
                var found: [MusicItem] = []
                for await batch in group { found += batch }
                return found
            }
            guard !Task.isCancelled else { return }
            mergeReleases(library.visible(items))
            if count() >= MusicHomeMetrics.cardRowLimit { break }
        }
    }

    /// Your artists' releases of the last month (iTunes dates, YouTube Music
    /// albums with covers), refreshed every six hours, kept between launches.
    @MainActor private func refreshReleases() async {
        guard scenePhase == .active, let index = unifiedIndex, !index.artists.isEmpty else { return }
        let profile = profileID.uuidString
        await refillReleases(index)
        guard !Task.isCancelled else { return }
        // Lidarr's calendar: releases of every artist it follows, every 3 hours.
        let lidarrKey = "music.releases.lidarrAt.v1." + profile
        let lidarrAge = Date().timeIntervalSince1970 - (MusicProfileFiles.value(for: lidarrKey) as? Double ?? 0)
        if lidarrAge > 3 * 3600 {
            let found = await MusicLidarrReleases.load(language: language)
            guard !Task.isCancelled else { return }
            if !found.isEmpty {
                mergeReleases(library.visible(found))
                MusicProfileFiles.set(Date().timeIntervalSince1970, for: lidarrKey)
            }
        }
        // Every artist of the library (most listened first), each checked at
        // most once a day. Release dates come from a rate-limited catalogue, so
        // this walks the list in the background; progress survives relaunches
        // and every find shows up on the shelf right away.
        let checkedKey = "music.releases.checked.v1." + profile
        var checked = MusicProfileFiles.value(for: checkedKey) as? [String: Double] ?? [:]
        var plays: [String: Int] = [:]
        for track in recentItems { plays[MusicCatalog.key(MusicCatalogMatch.artist(track)), default: 0] += 1 }
        func score(_ artist: MusicItem) -> Int {
            (plays[MusicCatalog.key(artist.title)] ?? 0) * 6 + (index.artistAlbums[artist.id]?.count ?? 0)
        }
        let now = Date().timeIntervalSince1970
        let names = index.artists
            .filter { score($0) > 0 }
            .sorted { score($0) > score($1) }
            .map(\.title)
            .filter { now - (checked[MusicCatalog.key($0)] ?? 0) > 86400 }
        // Finds are shown in groups (every fourth batch), so the feed is not
        // rebuilt under the remote every few seconds.
        var pending: [MusicItem] = []
        for (number, start) in stride(from: 0, to: names.count, by: 8).enumerated() {
            guard !Task.isCancelled, scenePhase == .active else { break }
            let batch = Array(names[start..<min(start + 8, names.count)])
            let found = await MusicDiscovery.weeklyReleases(seeds: [], artists: batch, language: language)
            guard !Task.isCancelled else { break }
            pending += found
            if !pending.isEmpty, number % 4 == 0 || start + 8 >= names.count {
                mergeReleases(library.visible(pending))
                pending = []
            }
            let stamp = Date().timeIntervalSince1970
            for name in batch { checked[MusicCatalog.key(name)] = stamp }
            MusicProfileFiles.set(checked, for: checkedKey)
            try? await Task.sleep(for: .seconds(2))
        }
        if !pending.isEmpty { mergeReleases(library.visible(pending)) }
    }

    /// New releases from every source join one list (newest batch first),
    /// limited to the release window, and are kept for the next launch.
    private func mergeReleases(_ incoming: [MusicItem]) {
        var seen = Set<String>()
        let combined = (incoming + weeklyReleases).filter { seen.insert($0.id).inserted }
        let next = MusicReleaseLedger.filter(combined, profileID: profileID)
        guard next != weeklyReleases else { return }
        weeklyReleases = next
        if let data = try? JSONEncoder().encode(next) {
            MusicProfileFiles.set(data, for: Self.releaseCacheKey(profileID))
        }
    }
    private static func releaseCacheKey(_ profileID: UUID) -> String { "music.releases.cache.v1." + profileID.uuidString }

    // MARK: YouTube Music style home

    /// CINÉ shelves are on when the home layout says so; YouTube rows, charts
    /// and the old mood grid are replaced by YouTube Music's own home.
    private func effectiveConfig(_ config: [MusicShelfConfig], layout: MusicHomeLayout) -> [MusicShelfConfig] {
        let cine = Set(MusicHomeLayoutStore.cineShelves(config).map(\.id))
        return config.map { shelf in
            var copy = shelf
            // The structure's own shelves are always computed; the layout decides if they show.
            if MusicHomeLayoutStore.structureKinds.contains(shelf.kind) { copy.enabled = true; return copy }
            copy.enabled = cine.contains(shelf.id) && layout.isVisible(MusicHomeShelfRef(
                key: MusicHomeLayoutStore.cineKey(shelf.id), source: .cine, defaultVisible: false))
            return copy
        }
    }

    private var homeChips: [MusicHomeChip] { composedHome?.chips ?? homePage?.chips ?? [] }

    /// Composes the home from every source at once and publishes only the
    /// result. Nothing is published before the first-screen sources are in
    /// (YouTube home and CINÉ's own shelves) or 3 s have passed.
    @MainActor private func composeHome() {
        let complete = homeLoaded && feedPrepared
        // Never published without CINÉ's own data: «New releases» with one
        // card for seconds, then twenty, was exactly that. YouTube's shelves
        // may follow later (after the gate), below the own ones.
        guard complete || (homeWaitOver && feedPrepared) else { return }
        let fresh = MusicComposedHome(chips: homePage?.chips ?? [], shelves: structuredShelves)
        guard !fresh.shelves.isEmpty || complete else { return }
        let next = MusicComposedHome.merge(shown: composedHome, fresh: fresh, complete: complete)
        if homeFromSaved, let shown = composedHome {
            if complete { MusicComposedHome.save(next, profileID: profileID) }
            let filled = shown.fillingReleases(from: next)
            if filled != shown { composedHome = filled }
            return
        }
        guard next != composedHome else { return }
        // One plain update: no animation of the page when data is published.
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { composedHome = next }
        if complete { MusicComposedHome.save(next, profileID: profileID) }
        #if DEBUG
        // Pullable check of «New releases»: each card and the library artist that let it in.
        let seeds = Set(releaseTaste.seeds.map { MusicCatalog.key($0) })
        let rows = (next.shelves.first { $0.key == MusicHomeStructure.key("releases") }?.items ?? []).map { item -> [String: String] in
            let names = item.artists.map(\.name) + [MusicCatalogMatch.artist(item)]
            let artist = names.first { seeds.contains(MusicCatalog.key($0)) } ?? "?"
            return ["title": item.title, "artist": artist, "reason": "library artist", "id": item.id]
        }
        if let data = try? JSONSerialization.data(withJSONObject: rows, options: .prettyPrinted),
           let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first {
            try? data.write(to: caches.appendingPathComponent("music-home-new-releases.json"))
        }
        #endif
    }

    /// «Listen again» and «Recently listened» from CINÉ's own play history:
    /// in the editor, off by default (not part of the YouTube Music structure).
    private var historyShelves: [MusicHomeShelf] {
        feed.filter { $0.group == MusicFeedInput.historyGroup }.map { section in
            MusicHomeShelf(key: MusicHomeShelfSource.personal.rawValue + ":cards:" + section.id, title: section.title,
                           strapline: nil, avatar: nil, layout: .cards, rows: 4,
                           items: Array(section.data.items.prefix(MusicHomeMetrics.cardRowLimit)),
                           source: .personal, hiddenByDefault: true)
        }
    }

    private func feedItems(_ ids: Set<String>) -> [MusicItem] {
        feed.filter { ids.contains($0.id) }.flatMap(\.data.items)
    }

    /// Every home shelf in the YouTube Music order (MusicHomeStructure), then history.
    private var structuredShelves: [MusicHomeShelf] {
        let releases = tasteReleases
        let releaseIDs = Set(releases.map(\.id))
        let playlists = feed.filter { $0.group == MusicShelfStore.builtInID(.playlists) }.flatMap(\.data.items)
        let forgotten = feed.filter { $0.group == MusicShelfStore.builtInID(.forgotten) }.flatMap(\.data.items)
        let own = MusicHomeStructure.Own(
            releases: releases,
            library: playlists.filter { $0.kind == .playlist || $0.kind == .album },
            mixes: feedItems(["mixes"]),
            albums: feedItems(["cine-discovery-albums", "cine-discovery-year"]).filter { !releaseIDs.contains($0.id) },
            forgotten: forgotten,
            daily: feedItems(["cine-discovery-radio"]))
        return (MusicHomeStructure.arrange(youtube: homePage?.shelves ?? [], own: own) + historyShelves)
            .filter { !MusicHomeStructure.hidesShort($0) }
    }

    /// «New releases» to his taste: releases found for his artists (library,
    /// history, likes) and related artists, plus YouTube's new-releases shelf
    /// kept only where the artist is one of those. Never a generic pick.
    /// Memoized: ranking thousands of library artists took ~1 s on Office, and
    /// it ran several times per compose (measured with the Time Profiler).
    private var tasteReleases: [MusicItem] {
        let youtube = (homePage?.shelves ?? []).filter { MusicHomeStructure.slot(of: $0) == "releases" }.flatMap(\.items)
        let candidates = feedItems(["releases"]) + youtube
        var hasher = Hasher()
        for item in candidates { hasher.combine(item.id) }
        hasher.combine(releaseTaste.seeds)
        hasher.combine(releaseTaste.related)
        let key = hasher.finalize()
        if let cached = releaseMemo.value, releaseMemo.key == key { return cached }
        let value = MusicHomeStructure.releases(candidates, seeds: releaseTaste.seeds, related: releaseTaste.related)
        releaseMemo.key = key
        releaseMemo.value = value
        return value
    }

    private func homeShelf(_ shelf: MusicHomeShelf) -> MusicHomeShelf? {
        var copy = shelf
        copy.items = library.visible(shelf.items)
        return copy.items.isEmpty ? nil : copy
    }

    private func homeTitle(_ shelf: MusicHomeShelf) -> String {
        shelf.title.isEmpty && shelf.source == .personal ? L("Your playlists")
            : MusicHomeStructure.displayTitle(shelf.title, language: language)
    }

    /// CINÉ rows of one shelf setting; neighbours with the same title and kind join.
    private func cineShelves(_ sections: [MusicFeedSection]) -> [MusicHomeRow] {
        var rows: [MusicHomeRow] = []
        var pending: (section: MusicFeedSection, items: [MusicItem])?
        func flush() {
            guard let current = pending else { return }
            var seen = Set<String>()
            let items = current.items.filter { seen.insert($0.kind.rawValue + ":" + $0.id).inserted }
            let songs = current.section.queue
            let shelf = MusicHomeShelf(key: MusicHomeLayoutStore.cineKey(current.section.id), title: current.section.title,
                                       strapline: nil, avatar: nil, layout: songs ? .songs : .cards, rows: 4,
                                       items: Array(items.prefix(songs ? 48 : MusicHomeMetrics.cardRowLimit)),
                                       source: .cine, hiddenByDefault: false)
            rows.append(.shelf(shelf, title: shelf.title))
            pending = nil
        }
        for section in sections {
            if section.id == "local-library" { flush(); rows.append(.local); continue }
            if let current = pending, current.section.title == section.title, current.section.queue == section.queue {
                pending?.items += section.data.items
            } else {
                flush()
                pending = (section, section.data.items)
            }
        }
        flush()
        return rows
    }

    /// Personal shelves, then YouTube Music's, with the CINÉ shelves placed
    /// by the profile's home layout. A selected chip shows its feed alone.
    private var homeRows: [MusicHomeRow] {
        if selectedChip != nil {
            return (chipPage?.shelves ?? []).filter { !$0.hiddenByDefault }.compactMap(homeShelf).map { .shelf($0, title: homeTitle($0)) }
        }
        let youtube = (composedHome?.shelves ?? []).compactMap(homeShelf)
        let byKey = Dictionary(youtube.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        let groups = Dictionary(grouping: feed, by: \.group)
        let refs = youtube.map { MusicHomeShelfRef(key: $0.key, source: $0.source, defaultVisible: !$0.hiddenByDefault) }
        var rows: [MusicHomeRow] = []
        for key in homeLayout.visibleKeys(youtube: refs, cine: MusicHomeLayoutStore.cineRefs(rawShelfConfig)) {
            if let shelf = byKey[key] {
                rows.append(.shelf(shelf, title: homeTitle(shelf)))
            } else if key.hasPrefix(MusicHomeLayoutStore.cineKey("")), let sections = groups[String(key.dropFirst(MusicHomeLayoutStore.cineKey("").count))] {
                rows += cineShelves(sections)
            }
        }
        return rows
    }

    @MainActor private func loadHome() async {
        homeLoading = true
        defer { homeLoading = false }
        let catalog = YTMusicClient(language: language)
        let loaded = try? await catalog.homePage()
        guard !Task.isCancelled else { return }
        // Short shelves are filled up BEFORE the page is published: rows never grow on screen.
        if let loaded { homePage = await Self.filledHome(loaded, client: catalog) }
        guard !Task.isCancelled else { return }
        homeLoaded = true
        rememberHome()
        composeHome()
        // The TV account topics no longer feed any shelf: they never hold the page back.
        let connected = await YouTubeAccount.shared.connected(profileID)
        let topics = connected ? ((try? await YouTubeAccount.shared.tvHomeTopics(profile: profileID, language: language)) ?? []) : []
        guard !Task.isCancelled else { return }
        // A failed account request keeps the shelves already shown.
        if !topics.isEmpty || !connected { personalTopics = topics }
        personalItemIDs.formUnion(personalTopics.flatMap(\.items).map(\.id))
    }

    /// Short YouTube shelves filled up to a full row from their «More» page.
    private static func filledHome(_ page: MusicHomePage, client: YTMusicClient) async -> MusicHomePage {
        let limit = MusicHomeMetrics.cardRowLimit
        let short = page.shelves.filter { $0.items.count < limit && $0.moreBrowseID != nil && !$0.hiddenByDefault }
        let extra = await withTaskGroup(of: (String, [MusicItem]).self) { group in
            for shelf in short {
                group.addTask { (shelf.key, (try? await client.homeShelfMore(shelf, limit: limit - shelf.items.count)) ?? []) }
            }
            var result: [String: [MusicItem]] = [:]
            for await (key, items) in group where !items.isEmpty { result[key] = items }
            return result
        }
        var current = page
        for index in current.shelves.indices {
            guard let more = extra[current.shelves[index].key] else { continue }
            var seen = Set(current.shelves[index].items.map { $0.kind.rawValue + ":" + $0.id })
            current.shelves[index].items += more.filter { seen.insert($0.kind.rawValue + ":" + $0.id).inserted }
        }
        return current
    }

    @MainActor private func loadChip() async {
        guard let params = selectedChip else { chipPage = nil; return }
        chipLoading = true
        defer { if selectedChip == params { chipLoading = false } }
        let page = try? await YTMusicClient(language: language).homePage(params: params, pages: 3)
        guard !Task.isCancelled, selectedChip == params else { return }
        chipPage = page
    }

    /// New YouTube shelves are recorded once, with the profile's rules applied.
    @MainActor private func rememberHome() {
        let shelves = structuredShelves
        guard !shelves.isEmpty else { return }
        var next = homeLayout
        next.remember(shelves, cine: MusicHomeLayoutStore.cineRefs(rawShelfConfig))
        guard next != homeLayout else { return }
        homeLayout = next
        MusicHomeLayoutStore.save(next, profileID: profileID)
    }

    private func selectChip(_ chip: MusicHomeChip) {
        chipPage = nil
        selectedChip = selectedChip == chip.id ? nil : chip.id
    }

    private func homeSelect(_ item: MusicItem, items: [MusicItem], shelf: MusicHomeShelf) {
        if shelf.layout == .songs {
            selectFromShelf(item, items: items, title: shelf.title, queuePlayback: true)
        } else {
            selectItem(item)
        }
    }

    private func playMix(_ item: MusicItem) {
        mixTask?.cancel()
        let recent = recentItems
        mixTask = Task { @MainActor in
            if await MusicHomeMix.play(item, recent: recent, player: player, language: language), !Task.isCancelled {
                openPlayer()
            }
        }
    }

    private func openUnified(_ tab: MusicUnifiedLibraryView.Tab) {
        unifiedTab = tab
        showingUnified = true
    }
    private func selectItem(_ item: MusicItem) {
        guard !library.isHidden(item) else { return }
        catalogSelection?.cancel()
        if MusicHomeMix.isMix(item) { playMix(item); return }
        if item.destination != nil || item.kind == .station {
            destinations.append(item)
        } else {
            player.play(item)
            openPlayer()
        }
    }

    private struct CardEntry: Identifiable {
        let id: String
        let item: MusicItem
    }

    private func cardEntries(_ items: [MusicItem]) -> [CardEntry] {
        var occurrences: [String: Int] = [:]
        return items.map { item in
            let key = item.kind.rawValue + ":" + item.id
            let occurrence = occurrences[key, default: 0]
            occurrences[key] = occurrence + 1
            return CardEntry(id: key + ":" + String(occurrence), item: item)
        }
    }

    /// 24 album covers from the user's own library, spread evenly, for the mood fans.
    private var moodCovers: [MusicItem] {
        let albums = unifiedIndex?.albums ?? []
        // Only covers that really exist: never a placeholder square in a fan.
        let pool = MusicArtworkGate.shared.visible(albums.filter(MusicCatalogArtwork.hasKnownArtwork))
        guard pool.count >= 3 else { return [] }
        let step = max(1, pool.count / 24)
        return Array(stride(from: 0, to: pool.count, by: step).prefix(24).map { pool[$0] })
    }

    /// Board order: everyday moods and big genres first, seasonal ones
    /// (Christmas, Hanukkah…) and niche ones only to fill the eight tiles.
    private var shownMoods: [MusicMood] {
        let preferred = ["chill", "relax", "focus", "workout", "party", "sleep", "jazz", "electronic", "dance",
                         "classical", "feel good", "romance", "energize", "commute", "rock", "hip-hop", "pop"]
        let seasonal = ["christmas", "hanukkah", "halloween", "holiday", "gaming", "kids", "family"]
        func rank(_ mood: MusicMood) -> Int {
            let title = mood.title.lowercased()
            if let index = preferred.firstIndex(where: { title.contains($0) }) { return index }
            return seasonal.contains(where: { title.contains($0) }) ? 1_000 : 500
        }
        return Array(moods.enumerated().sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }
            .map(\.element).prefix(8))
    }

    private var moodShelf: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(L("Moods & Genres"))
                .font(Theme.Typography.shelfTitle)
                .accessibilityAddTraits(.isHeader)
                .padding(.horizontal, Theme.Spacing.screenH)
            let covers = moodCovers
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(416), spacing: 32), count: 4), alignment: .leading, spacing: 32) {
                ForEach(Array(shownMoods.enumerated()), id: \.element.id) { offset, mood in
                    MusicMoodTile(mood: mood, palette: offset,
                                  covers: covers.isEmpty ? [] : (0..<3).map { covers[(offset * 3 + $0) % covers.count] }) {
                        returningMoodID = nil
                        moodShelves = []
                        moodFailed = false
                        moodLoading = true
                        moodFocusPlaced = false; selectedMood = mood
                    }
                    .focused($moodFocus, equals: mood.id)
                    .accessibilityIdentifier("music.mood." + mood.id)
                }
            }
            .padding(.horizontal, Theme.Spacing.screenH)
            .padding(.vertical, 12)
            .focusSection()
        }
        .id("music.moods")
    }

    @ViewBuilder private func moodContent(_ mood: MusicMood) -> some View {
        let rows = moodShelves.map { (key: $0.title.isEmpty ? mood.title : $0.title, items: $0.items) }
        let first = rows.lazy.compactMap { row in
            shelfDataCache.data(key: row.key, raw: row.items, library: library).preview.first.map { row.key + "|" + $0.id }
        }.first
        let empty = !moodLoading && !moodFailed && first == nil
        if moodLoading || empty || !moodFocusPlaced {
            Color.clear.frame(width: 1, height: 1)
                .focusable()
                .focused($moodAnchorFocused)
                .accessibilityHidden(true)
                .task(id: mood.id + String(moodLoading) + (first ?? "")) {
                    await Task.yield()
                    guard !Task.isCancelled else { return }
                    if let first, !moodLoading {
                        // Move into the first card before the anchor goes away.
                        moodCardFocus = first
                        try? await Task.sleep(for: .milliseconds(150))
                        if moodCardFocus != nil { moodFocusPlaced = true } else { moodAnchorFocused = true }
                    } else if moodCardFocus == nil {
                        moodAnchorFocused = true
                    }
                }
        }
        if moodLoading { skeleton(title: mood.title) }
        else if moodFailed { retryView { Task { await loadMood(mood) } } }
        else {
            Text(mood.title)
                .font(Theme.Typography.shelfTitle)
                .padding(.horizontal, Theme.Spacing.screenH)
                .accessibilityIdentifier("music.moodContent")
            ForEach(moodShelves) { shelf in
                itemShelf(shelf.title.isEmpty ? mood.title : shelf.title, items: shelf.items, cardFocus: $moodCardFocus)
            }
            if empty {
                Text(L("Nothing here yet"))
                    .font(Theme.Typography.detailItemMeta)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, Theme.Spacing.screenH)
            }
        }
    }

    private var recommendationPlaceholder: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(L("Based on your audio library")).font(Theme.Typography.shelfTitle)
            if personalLoading {
                HStack(spacing: 36) {
                    ForEach(0..<6, id: \.self) { _ in
                        VStack(alignment: .leading, spacing: 12) {
                            MusicArtworkPlaceholder().frame(width: 260, height: 260)
                            RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(0.12)).frame(width: 180, height: 16)
                            RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(0.08)).frame(width: 120, height: 12)
                        }
                    }
                }.accessibilityHidden(true)
                Text(L("Preparing your music")).font(Theme.Typography.detailItemMeta).foregroundStyle(.secondary)
            } else {
                Text(L("No recommendations yet")).font(Theme.Typography.detailItemMeta).foregroundStyle(.secondary)
                MusicActionButton(title: L("Retry"), symbol: "arrow.clockwise") {
                    personalLoading = true
                    recommendationRetry = UUID()
                }
            }
        }
        .padding(.horizontal, Theme.Spacing.screenH)
    }

    private func skeleton(title: String) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(title).font(Theme.Typography.shelfTitle)
            HStack(spacing: 36) {
                ForEach(0..<6, id: \.self) { _ in
                    VStack(alignment: .leading, spacing: 12) {
                        MusicArtworkPlaceholder().frame(width: 260, height: 260)
                        RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(0.12)).frame(width: 180, height: 16)
                        RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(0.08)).frame(width: 120, height: 12)
                    }
                }
            }
        }
        .padding(.horizontal, Theme.Spacing.screenH)
        .accessibilityHidden(true)
    }

    private func retryView(_ retry: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 20) {
            Text(L("Unable to load music")).font(Theme.Typography.shelfTitle)
            Button(L("Retry"), action: retry)
                .buttonStyle(.borderless)
        }
        .padding(.horizontal, Theme.Spacing.screenH)
    }

    @MainActor private func load(force: Bool = false) async {
        let id = UUID()
        requestID = id
        let revision = accountRevision
        if let imported = BrowserMusicSnapshot.read(profileID) {
            applyBrowserSnapshot(imported)
            return
        }
        if browserSnapshot != nil {
            browserSnapshot = nil
            snapshotRevision = nil
        }
        let connected = await YouTubeAccount.shared.connected(profileID)
        guard !Task.isCancelled, requestID == id, revision == accountRevision else { return }
        let identityChanged = snapshotRevision != revision || accountConnected != connected
        accountConnected = connected
        loadingMore = false
        continuation = nil
        if identityChanged {
            accountLibrary = []
            accountLikes = []
            shelves = []
            releases = []
            moods = []
            discoveryShelves = []
            discoveryLoading = false
            stopRecommendationLoading()
            recommendationItems = []
            recommendationPager = nil
            expandedShelf = nil
            personalItemIDs = []
            personalClient = nil
            snapshot = nil
            snapshotRevision = revision
            verifiedAccountPlaylists = MusicShelfStore.verifiedPlaylistIDs(profileID, revision: revision)
            accountFailed = false
            likesVerifiedByMusic = false
            hasPersonalHome = false
        }
        if connected {
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-CINEMusicDiagnostics") {
                let upgraded = await YouTubeAccount.shared.hasMusicPermission(profileID)
                musicSyncDiagnostic(upgraded ? "expanded permission present" : "read-only permission present")
            }
            #endif
            let catalog = YTMusicClient(language: language)
            let personal = YTMusicClient(language: language, profileID: profileID)
            self.client = catalog
            personalClient = personal
            if let saved = snapshot ?? MusicAccountSnapshot.read(profileID: profileID, revision: revision) {
                applySnapshot(saved)
                if !force && (emptyAccountLibrary || saved.library.contains(where: { $0.id == "FEmusic_liked_videos" || $0.id == "FEmusic_liked_albums" })) && Date().timeIntervalSince(saved.fetchedAt) < 30 * 60 {
                    accountSyncing = false
                    loading = false
                    if emptyAccountLibrary {
                        discoveryShelves = []
                        await loadPublicFeed(request: id, revision: revision)
                    } else if saved.discovery?.algorithmVersion != MusicDiscovery.version ||
                        saved.discovery?.shelves.isEmpty == true ||
                        Date().timeIntervalSince(saved.discovery?.refreshedAt ?? .distantPast) > 6 * 3600 {
                        await refreshDiscovery(saved, request: id, revision: revision)
                    }
                    return
                }
            }
            // Keep the previous snapshot visible. Stage all new data before a
            // single publication; no asynchronous requests mutate visible shelves.
            accountSyncing = true
            loading = snapshot == nil && library.albums.isEmpty && library.favorites.isEmpty && library.playlists.isEmpty
            var next = snapshot ?? MusicAccountSnapshot(revision: revision, fetchedAt: .distantPast,
                likes: [], library: [], home: [], moods: [], partial: true, likesVerifiedByMusic: false)
            next.partial = false
            // The TV authorization path supports library tabs, not the web Home.
            // Never fabricate a personalized Home or show generic YouTube playlists.
            next.home = []
            next.partial = false
            var networkFailed = false
            let groups: [(String, String, Set<MusicItemKind>)] = [
                ("FEmusic_liked_videos", "Saved songs", [.song, .video]),
                ("FEmusic_liked_albums", "Albums", [.album, .single]),
                ("FEmusic_liked_playlists", "Playlists", [.playlist]),
                ("FEmusic_library_corpus_artists", "Artists", [.artist])
            ]
            for (browseID, title, kinds) in groups {
                guard !Task.isCancelled, requestID == id, revision == accountRevision else { return }
                do {
                    let items = try await YouTubeAccount.shared.tvLibrary(browseID, allowedKinds: kinds,
                                                                         profile: profileID, language: language)
                    let usable = items.filter { $0.id != "LM" }
                    next.library.removeAll { $0.id == browseID }
                    if !usable.isEmpty {
                        next.library.append(MusicShelf(id: browseID, title: title, subtitle: nil, style: .cards,
                                                       items: usable, moods: [], more: nil))
                    }
                    musicSyncDiagnostic("tv-" + browseID, count: usable.count)
                } catch {
                    next.partial = true
                    networkFailed = networkFailed || Self.isNetworkFailure(error)
                    musicSyncDiagnostic("tv-" + browseID, error: error)
                }
            }
            do {
                let item = MusicItem(id: "LM", kind: .playlist, title: L("Liked music"), subtitle: "",
                                     artists: [], album: nil, thumbnail: nil, duration: nil, explicit: false, playlistId: "LM")
                let collection = try await YouTubeAccount.shared.tvPlaylist(item, profile: profileID, language: language)
                // Liked videos can include ordinary YouTube videos. Only show items
                // also present in the authenticated music songs tab or already verified.
                let savedIDs = Set(next.library.filter { $0.id == "FEmusic_liked_videos" }.flatMap(\.items).map(\.id))
                let likes = collection.tracks.filter { savedIDs.contains($0.id) || $0.album != nil }
                next.likes = likes
                next.likesVerifiedByMusic = true
                musicSyncDiagnostic("tv-liked-playlist", count: likes.count)
            } catch {
                next.partial = true
                networkFailed = networkFailed || Self.isNetworkFailure(error)
                musicSyncDiagnostic("tv-liked-playlist", error: error)
            }
            guard !Task.isCancelled, requestID == id, revision == accountRevision else { return }
            next.fetchedAt = Date()
            next.save(profileID: profileID)
            applySnapshot(next)
            accountSyncing = false
            loading = false
            if emptyAccountLibrary {
                discoveryShelves = []
                await loadPublicFeed(request: id, revision: revision)
            } else {
                await refreshDiscovery(next, request: id, revision: revision)
                if requestID == id { loadFailed = networkFailed }
            }
            return
        }
        snapshot = nil
        MusicAccountSnapshot.clear(profileID: profileID)
        loading = true
        await loadPublicFeed(request: id, revision: revision)
    }

    private static func isNetworkFailure(_ error: Error) -> Bool {
        if let error = error as? URLError { return error.code != .cancelled }
        if let error = error as? MusicError, case .network = error { return true }
        if let error = error as? HTTPFailure, case .invalidResponse = error { return true }
        if let error = error as? YouTubeAccountError {
            switch error {
            case .network: return true
            case .httpStatus(let code): return code == 408 || code == 429 || code >= 500
            default: break
            }
        }
        return false
    }

    /// Public WEB_REMIX catalogue, also used for a verified but empty account.
    /// Never save anonymous shelves into the personal snapshot.
    @MainActor private func loadPublicFeed(request id: UUID, revision: Int) async {
        loadFailed = false
        let client = YTMusicClient(language: language)
        self.client = client
        var networkFailed = false
        var releaseFeed: MusicFeed?
        var moodList: [MusicMood]?
        var home: MusicFeed?
        do { releaseFeed = try await client.newReleases() }
        catch { networkFailed = networkFailed || Self.isNetworkFailure(error) }
        guard !Task.isCancelled, requestID == id, revision == accountRevision else { return }
        do { moodList = try await client.moods() }
        catch { networkFailed = networkFailed || Self.isNetworkFailure(error) }
        guard !Task.isCancelled, requestID == id, revision == accountRevision else { return }
        do { home = try await client.home() }
        catch { networkFailed = networkFailed || Self.isNetworkFailure(error) }
        guard !Task.isCancelled, requestID == id, revision == accountRevision else { return }
        let allReleases = releaseFeed?.shelves.flatMap(\.items) ?? []
        let albums = allReleases.filter { $0.kind == .album || $0.kind == .single }
        var seen = Set<String>()
        releases = (albums.isEmpty ? allReleases : albums).filter { seen.insert($0.id).inserted }
        moods = moodList ?? []
        shelves = filtered(home?.shelves ?? [])
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-UITestMusicSong") {
            testSong = try? await client.search("Daft Punk", filter: .songs).first
        }
        #endif
        continuation = home?.continuation
        loadFailed = networkFailed
        loading = false
    }

    private static func browserLibrary(_ payload: BrowserMusicPayload) -> [MusicShelf] {
        let sections: [(String, String, [MusicItem])] = [
            ("albums", L("Albums"), payload.albums),
            ("playlists", L("Playlists"), payload.playlists.filter {
                $0.id != "LM" && payload.playlistTracks[$0.id]?.contains(where: MusicCatalogMatch.isMusicTrack) == true
            }),
            ("history", L("Recently played"), payload.history)
        ]
        return sections.compactMap { id, title, items in
            guard !items.isEmpty else { return nil }
            return MusicShelf(id: "browser-library-" + id, title: title, subtitle: nil, style: .cards,
                              items: items, moods: [], more: nil)
        }
    }

    private static func browserHome(_ payload: BrowserMusicPayload) -> [MusicShelf] {
        payload.home.enumerated().compactMap { index, shelf in
            guard !shelf.items.isEmpty else { return nil }
            return MusicShelf(id: "browser-home-" + String(index), title: shelf.title, subtitle: nil,
                              style: .cards, items: shelf.items, moods: [], more: nil)
        }
    }

    @MainActor private func applyBrowserSnapshot(_ saved: BrowserMusicSnapshot) {
        browserSnapshot = saved
        let cachedDiscovery = MusicAccountSnapshot.read(profileID: profileID, revision: accountRevision)?.discovery
        discoveryShelves = cachedDiscovery?.shelves ?? []
        discoveryLoading = false
        accountConnected = true
        snapshot = nil
        snapshotRevision = nil
        accountLikes = saved.payload.likes
        likesVerifiedByMusic = true
        accountLibrary = Self.browserLibrary(saved.payload)
        shelves = Self.browserHome(saved.payload)
        moods = cachedDiscovery?.moods ?? []
        releases = cachedDiscovery?.releases ?? []
        personalItemIDs = []
        personalClient = nil
        client = YTMusicClient(language: language)
        hasPersonalHome = !shelves.isEmpty
        accountFailed = false
        accountSyncing = false
        loading = false
        loadFailed = false
        loadingMore = false
        continuation = nil
    }

    private func importedCollection(_ item: MusicItem) -> MusicCollectionPage? {
        if item.kind == .artist, MusicCatalog.isCatalog(item) { return nil }
        if let page = unifiedIndex?.page(item) ?? catalogStore.index.page(item) ?? diskLibrary.page(item) { return page }
        guard item.kind == .playlist, let saved = browserSnapshot else { return nil }
        let tracks = item.id == "LM" ? saved.payload.likes : saved.payload.playlistTracks[item.id]
        guard let tracks else { return nil }
        return MusicCollectionPage(item: item, description: nil, year: nil, trackCount: tracks.count,
                                   totalDuration: nil, tracks: tracks, continuation: nil)
    }

    @MainActor private func applySnapshot(_ saved: MusicAccountSnapshot) {
        snapshot = saved
        snapshotRevision = saved.revision
        accountLikes = saved.likes
        likesVerifiedByMusic = saved.likesVerifiedByMusic
        accountLibrary = MusicCatalogMatch.deduplicatedLibrary(saved.library, likes: saved.likes)
        shelves = saved.home
        discoveryShelves = saved.discovery?.shelves ?? []
        moods = saved.discovery?.moods.isEmpty == false ? (saved.discovery?.moods ?? []) : saved.moods
        releases = saved.discovery?.algorithmVersion == MusicDiscovery.version ? (saved.discovery?.releases ?? []) : []
        hasPersonalHome = !saved.home.isEmpty
        personalItemIDs = Set((saved.library + saved.home).flatMap(\.items).map(\.id))
        accountFailed = saved.partial
        loadFailed = false
        continuation = nil
        loading = false
    }

    @MainActor private func refreshDiscovery(_ current: MusicAccountSnapshot, request: UUID, revision: Int) async {
        if hasImportedTaste, current.discovery?.shelves.isEmpty == false { return }
        let seeds = current.likes.isEmpty
            ? current.library.filter { $0.id == "FEmusic_liked_videos" }.flatMap(\.items)
            : current.likes
        discoveryLoading = true
        defer { if requestID == request { discoveryLoading = false } }
        if moods.isEmpty {
            let available = (try? await YTMusicClient(language: language).moods()) ?? []
            guard !Task.isCancelled, requestID == request, revision == accountRevision else { return }
            if !available.isEmpty { moods = available }
        }
        // Yield resources to the foreground page while opening an artist or player.
        while !destinations.isEmpty || expandedShelf != nil || !artworkActive {
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled, requestID == request, revision == accountRevision else { return }
        }
        let result = await MusicDiscovery.build(likes: seeds, language: language)
        guard !Task.isCancelled, requestID == request, revision == accountRevision else { return }
        var updated = current
        let prior = current.discovery?.algorithmVersion == MusicDiscovery.version ? current.discovery : nil
        let merged = MusicDiscoveryResult(
            shelves: (prior?.shelves ?? []).filter { old in !result.shelves.contains { $0.id == old.id } } + result.shelves,
            releases: result.releases.isEmpty ? (prior?.releases ?? []) : result.releases,
            moods: result.moods.isEmpty ? (prior?.moods ?? moods) : result.moods,
            algorithmVersion: MusicDiscovery.version,
            refreshedAt: Date()
        )
        updated.discovery = merged
        updated.moods = merged.moods
        updated.save(profileID: profileID)
        applySnapshot(updated)
        musicSyncDiagnostic("cine-discovery-shelves", count: merged.shelves.count)
        musicSyncDiagnostic("cine-discovery-releases", count: merged.releases.count)
        musicSyncDiagnostic("cine-discovery-genres", count: merged.moods.count)
    }

    private func filtered(_ shelves: [MusicShelf]) -> [MusicShelf] {
        #if DEBUG
        let omitted = shelves.filter(\.isCountryPopularity).map(\.title)
        if !omitted.isEmpty { print("YTMusic omitted shelves: " + omitted.joined(separator: ", ")) }
        #endif
        return shelves.filter { !$0.isCountryPopularity && !$0.items.isEmpty }
    }

    @MainActor private func loadMore() async {
        guard (!accountConnected || emptyAccountLibrary), !loading, !loadingMore, selectedMood == nil, var next = continuation else { return }
        let id = requestID
        loadingMore = true
        defer { if requestID == id { loadingMore = false } }
        var visited = Set<String>()
        for _ in 0..<3 {
            guard visited.insert(next).inserted else { continuation = nil; return }
            do {
                let feed = try await (hasPersonalHome ? (personalClient ?? client) : client).home(continuation: next)
                guard !Task.isCancelled, requestID == id, selectedMood == nil else { return }
                var existing = Set(shelves.map(\.id))
                let fresh = (accountConnected && !emptyAccountLibrary ? feed.shelves.filter { !$0.items.isEmpty && $0.style != .chart } : filtered(feed.shelves)).filter { existing.insert($0.id).inserted }
                shelves += fresh
                if hasPersonalHome { personalItemIDs.formUnion(fresh.flatMap(\.items).map(\.id)) }
                continuation = feed.continuation
                guard fresh.isEmpty, let token = feed.continuation else { return }
                next = token
            } catch {
                if !Task.isCancelled && requestID == id { loadFailed = true }
                return
            }
        }
    }

    @MainActor private func loadMood(_ mood: MusicMood) async {
        moodLoading = true
        moodFailed = false
        do {
            let feed = try await client.mood(params: mood.params)
            guard !Task.isCancelled, selectedMood?.id == mood.id else { return }
            moodShelves = filtered(feed.shelves)
            moodFailed = moodShelves.isEmpty
        } catch {
            guard !Task.isCancelled, selectedMood?.id == mood.id else { return }
            moodFailed = true
        }
        moodLoading = false
    }
}

private struct MusicMoodLabel: View {
    let mood: MusicMood

    var body: some View {
        Text(mood.title)
            .font(Theme.Typography.cardGenre)
            .foregroundStyle(Theme.pageText)
            .lineLimit(1)
            .minimumScaleFactor(23.0 / 27.0)
            .padding(.horizontal, 18)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            // Same frosted glass as the other panels; no per-genre colours.
            .background { FrostedPanelSurface(focused: false, radius: 24, alwaysVisible: true) }
    }
}

private struct MusicShelfEntry: Identifiable, Equatable {
    let id: String
    let item: MusicItem
}
private struct MusicShelfData: Equatable {
    let items: [MusicItem]
    let preview: [MusicShelfEntry]
}
private final class MusicShelfDataCache {
    private struct Entry {
        let raw: [MusicItem]
        let hiddenIDs: Set<String>
        let excludedArtists: Set<String>
        let value: MusicShelfData
    }
    private var entries: [String: Entry] = [:]
    func data(key: String, raw: [MusicItem], library: MusicLocalLibrary) -> MusicShelfData {
        if let hit = entries[key], hit.raw == raw, hit.hiddenIDs == library.hiddenIDs, hit.excludedArtists == library.excludedArtists { return hit.value }
        let items = library.visible(raw)
        var occurrences: [String: Int] = [:]
        let preview = items.prefix(MusicPerfOptions.previewLimit).map { item in
            let key = item.kind.rawValue + ":" + item.id
            let occurrence = occurrences[key, default: 0]
            occurrences[key] = occurrence + 1
            return MusicShelfEntry(id: key + ":" + String(occurrence), item: item)
        }
        let value = MusicShelfData(items: items, preview: preview)
        if entries.count >= 128 && entries[key] == nil { entries.removeAll(keepingCapacity: true) }
        entries[key] = Entry(raw: raw, hiddenIDs: library.hiddenIDs, excludedArtists: library.excludedArtists, value: value)
        return value
    }
}

/// Keep the same scroll view mounted, but don't rebuild its descendants while another
/// screen covers it. On return the newest inputs are presented in the existing view.
private struct MusicFrozenFeed<Content: View>: View, Equatable {
    let frozen: Bool
    @ViewBuilder let content: () -> Content
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.frozen && rhs.frozen }
    var body: some View { content() }
}

private enum MusicHomeRow: Identifiable, Equatable {
    case shelf(MusicHomeShelf, title: String)
    case local
    var id: String {
        switch self {
        case .shelf(let shelf, _): return shelf.key
        case .local: return "local-library"
        }
    }
}

/// The YouTube Music style home: chips, then the shelves in layout order.
private struct MusicHomeFeedView<Local: View>: View, Equatable {
    let chips: [MusicHomeChip]
    let selectedChip: String?
    let rows: [MusicHomeRow]
    let loadingChip: Bool
    let language: AppLanguage
    let libraryRevision: UUID
    let emptyAccount: Bool
    let focus: MusicHomeRowFocus
    let selectChip: (MusicHomeChip) -> Void
    let select: (MusicItem, [MusicItem], MusicHomeShelf) -> Void
    let openRelated: (MusicItem) -> Void
    @ViewBuilder let local: () -> Local

    static func == (a: Self, b: Self) -> Bool {
        a.chips == b.chips && a.selectedChip == b.selectedChip && a.rows == b.rows && a.loadingChip == b.loadingChip &&
        a.language == b.language && a.libraryRevision == b.libraryRevision && a.emptyAccount == b.emptyAccount
    }

    var body: some View {
        let _ = CineRenderTrace.log("MusicHomeFeedView")
        Group {
            // 40 pt from the chips to the first shelf's header (the chip row's own
            // 14 pt under the capsules count in).
            VStack(alignment: .leading, spacing: MusicHomeMetrics.underChips - MusicHomeChipsRow.verticalInset) {
                if !chips.isEmpty {
                    MusicHomeChipsRow(chips: chips, selected: selectedChip, select: selectChip)
                        .equatable()
                }
                if let first = rows.first { row(first) }
            }
            if emptyAccount && selectedChip == nil {
                Text(L("Your YouTube Music library is empty"))
                    .font(Theme.Typography.detailItemMeta)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, Theme.Spacing.screenH)
                    .accessibilityIdentifier("music.library.empty")
            }
            if loadingChip {
                ProgressView().padding(.horizontal, Theme.Spacing.screenH)
                    .accessibilityLabel(L("Loading"))
            }
            // Not lazy: every shelf exists, so Down always lands on the next one.
            VStack(alignment: .leading, spacing: MusicHomeMetrics.betweenShelves) {
                ForEach(rows.dropFirst()) { row($0) }
            }
        }
    }

    @ViewBuilder private func row(_ row: MusicHomeRow) -> some View {
        switch row {
        case .shelf(let shelf, let title):
            MusicHomeShelfView(shelf: shelf, title: title, language: language, focus: focus,
                               select: { item, items in select(item, items, shelf) }, openRelated: openRelated)
                .equatable()
        case .local:
            local()
        }
    }
}

private struct MusicShelfRow: View, Equatable {
    let title: String
    let rowKey: String
    let data: MusicShelfData
    let queuePlayback: Bool
    let language: AppLanguage
    let showTitle: Bool
    let perfFocus: FocusState<String?>.Binding?
    let perfColumn: Int?
    let select: (MusicItem) -> Void
    let openRelated: (MusicItem) -> Void
    var cardFocus: FocusState<String?>.Binding? = nil
    var feedFocus: MusicFeedFocusMemory? = nil
    var compact = false
    let seeAll: () -> Void
    @Environment(\.musicArtworkActive) private var artworkActive
    private var items: [MusicItem] { data.items }
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.title == rhs.title && lhs.rowKey == rhs.rowKey && lhs.data == rhs.data &&
        lhs.queuePlayback == rhs.queuePlayback && lhs.language == rhs.language &&
        lhs.showTitle == rhs.showTitle && lhs.perfColumn == rhs.perfColumn && lhs.compact == rhs.compact
    }
    var body: some View {
        let _ = CineRenderTrace.log("MusicShelfRow")
        let diskIDs = Set(data.preview.filter { MusicDiskIndex.shared.contains($0.item) }.map(\.id))
        VStack(alignment: .leading, spacing: 18) {
            if showTitle && !items.isEmpty {
                Text(title)
                    .font(Theme.Typography.shelfTitle)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.horizontal, Theme.Spacing.screenH)
            }
            ScrollViewReader { rowReader in
            ScrollView(.horizontal) {
                // Board Main: covers 260 with 40 between them, artist circles 210 with 44.
                LazyHStack(alignment: .top, spacing: artistRow ? 44 : 40) {
                    ForEach(Array(data.preview.enumerated()), id: \.element.id) { index, entry in
                        let card = MusicCard(item: entry.item) {
                            select(entry.item)
                        }
                        .withTrackLinks(language: language, open: openRelated)
                        .artistShelfSize(width: cardSide, widescreen: false)
                        .fixedCatalogCaption()
                        .withDiskPresence(diskIDs.contains(entry.id))
                        .onCardFocus {
                            guard artworkActive else { return }
                            let next = Array(data.preview.dropFirst(index + 1).prefix(6).map(\.item))
                            await MusicCoverPrefetch.prefetch(next)
                        }
                        if let perfFocus {
                            card.withExternalFocus(perfFocus, key: rowKey + "|" + String(index))
                                .environment(\.musicPerfCover, MusicPerfCover(row: rowKey, index: index, key: entry.id))
                                .id(index)
                                .onAppear { PerfProbe.shared.musicCardMounted(row: rowKey, index: index) }
                        } else if let feedFocus {
                            card.withFeedFocus(feedFocus, key: rowKey + "|" + entry.id)
                        } else if let cardFocus {
                            card.withExternalFocus(cardFocus, key: rowKey + "|" + entry.id)
                        } else {
                            card
                        }
                    }
                    if items.count > data.preview.count {
                        if let feedFocus {
                            MusicFeedFocusTarget(memory: feedFocus, key: rowKey + "|all") { allButton }
                        } else if let cardFocus {
                            allButton.focused(cardFocus, equals: rowKey + "|all")
                        } else {
                            allButton
                        }
                    }
                }
                .padding(.horizontal, Theme.Spacing.screenH)
                .padding(.vertical, 16)
            }
            .scrollClipDisabled()
            .musicShelfPrefetch(data.preview.map(\.item))
            .focusSection()
            .onChange(of: perfColumn) { _, value in
                guard !MusicPerfOptions.off("scroll"), let value else { return }
                withAnimation(.easeInOut(duration: 0.22)) { rowReader.scrollTo(value, anchor: .center) }
            }
            }
        }
        .id(rowKey)
        .accessibilityIdentifier("music.shelf." + rowKey)
        .opacity(items.isEmpty ? 0 : 1)
        .frame(height: items.isEmpty ? 0 : nil)
        .disabled(items.isEmpty)
    }

    private var artistRow: Bool { !data.preview.isEmpty && data.preview.allSatisfy { $0.item.kind == .artist } }
    private var cardSide: CGFloat { artistRow ? 210 : (compact ? 176 : 260) }

    /// «See All» has the shape of the row's cards: a circle after artists.
    @ViewBuilder private var allButton: some View {
        if artistRow {
            Button(action: seeAll) {
                MusicRoundTilt { MusicSeeAllCircle(side: cardSide) }
            }
            .buttonStyle(LabelOnlyButtonStyle())
            .accessibilityLabel(L("See All"))
            .accessibilityIdentifier("music.shelf." + rowKey + ".all")
        } else {
            Button(action: seeAll) {
                HStack(spacing: 12) {
                    Text(L("See All")).font(Theme.Typography.detailItemTitle)
                    Image(systemName: "chevron.right").font(Theme.Typography.detailItemTitle)
                }
                .frame(width: cardSide, height: cardSide)
            }
            .buttonStyle(.card)
            .accessibilityIdentifier("music.shelf." + rowKey + ".all")
        }
    }
}

/// Round «See All» for artist rows: glass at rest, white in focus.
private struct MusicSeeAllCircle: View {
    let side: CGFloat
    @Environment(\.isFocused) private var focused
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "chevron.right").font(.system(size: 34, weight: .semibold))
            Text(L("See All")).font(Theme.Typography.detailItemTitle)
        }
        .foregroundStyle(focused ? Color.black : Color.primary)
        .frame(width: side, height: side)
        .background {
            if focused { Circle().fill(.white) }
            else { FrostedPanelSurface(focused: false, radius: side / 2, alwaysVisible: true).clipShape(Circle()) }
        }
        .animation(.easeOut(duration: 0.2), value: focused)
        .contentShape(Circle())
    }
}

@MainActor final class MusicFeedFocusMemory {
    static let restoreNotification = Notification.Name("cine.music.restoreFeedCard")
    var lastID: String?
    var lastMove = Date.distantPast
    private(set) var restoring = false
    private(set) var targetID: String?
    private var suspended = false
    func remember(_ id: String) {
        guard !suspended, !restoring else { return }
        lastID = id
        lastMove = Date()
        MusicArtworkGate.shared.noteNavigation()
        Task { await MusicCatalogArtwork.shared.noteNavigation() }
    }
    func suspend() {
        suspended = true
        restoring = false
        targetID = lastID
    }
    func beginRestore() -> Bool {
        suspended = false
        restoring = targetID != nil
        return restoring
    }
    func restore() {
        guard restoring else { return }
        NotificationCenter.default.post(name: Self.restoreNotification, object: self)
    }
    func finishRestore() {
        suspended = false
        restoring = false
        targetID = nil
    }
    func probeFocus(_ id: String) {
        lastID = id
        targetID = id
        restoring = true
        restore()
    }
}

private struct MusicFeedFocusTarget<Content: View>: View {
    let memory: MusicFeedFocusMemory
    let key: String
    @ViewBuilder let content: () -> Content
    @FocusState private var focused: Bool
    var body: some View {
        content().focused($focused)
            .onChange(of: focused) { _, value in if value { memory.remember(key) } }
            .onReceive(NotificationCenter.default.publisher(for: MusicFeedFocusMemory.restoreNotification)) { note in
                if note.object as? MusicFeedFocusMemory === memory && memory.targetID == key { focused = true }
            }
    }
}

private struct MusicFeedSignals: Equatable {
    let config: [MusicShelfConfig]
    let weekly: [MusicItem]
    let recent: [MusicItem]
    let frequent: [MusicItem]
    let personal: [MusicItem]
    let custom: [String: [MusicItem]]
    let moods: Bool
    let home: [MusicShelf]
    let charts: [MusicShelf]
    let related: [MusicShelf]
    let discovery: [MusicShelf]
}

private struct MusicFeedSection: Identifiable, Equatable {
    let id: String
    let title: String
    let data: MusicShelfData
    var queue = false
    var compact = false
    var tab: MusicUnifiedLibraryView.Tab?
    /// The shelf setting (`MusicShelfConfig.id`) this row belongs to.
    var group = ""
}

private struct MusicFeedInput {
    let config: [MusicShelfConfig]
    let index: MusicUnifiedIndex?
    let library: MusicLocalLibrary
    let weekly: [MusicItem]
    let recent: [MusicItem]
    let added: [MusicItem]
    let frequent: [MusicItem]
    let personal: [MusicItem]
    let discovery: [MusicShelf]
    let home: [MusicShelf]
    let charts: [MusicShelf]
    let custom: [String: [MusicItem]]
    let history: [MusicItem]
    let moods: Bool
    let accountConnected: Bool
    let likesVerified: Bool
    let hasTaste: Bool
    /// Items with no artwork anywhere: never shown in Music.
    let hidden: Set<String>

    /// Your artists, most listened first: recent plays weigh most, then how many
    /// of their albums are in the library. Never alphabetical.
    func favouriteArtists() -> [MusicItem] {
        guard let index else { return [] }
        var plays: [String: Int] = [:]
        for track in recent { plays[MusicCatalog.key(MusicCatalogMatch.artist(track)), default: 0] += 1 }
        for album in frequent { plays[MusicCatalog.key(MusicCatalogMatch.artist(album)), default: 0] += 2 }
        func score(_ artist: MusicItem) -> Int {
            (plays[MusicCatalog.key(artist.title)] ?? 0) * 6 + (index.artistAlbums[artist.id]?.count ?? 0)
        }
        var scored: [(item: MusicItem, score: Int)] = []
        for artist in index.artists {
            let value = score(artist)
            if value > 0 { scored.append((artist, value)) }
        }
        scored.sort { left, right in
            if left.score != right.score { return left.score > right.score }
            return left.item.title.localizedStandardCompare(right.item.title) == .orderedAscending
        }
        return scored.prefix(60).map { $0.item }
    }

    /// Mix seeds: library artists by plays, then every artist of the play
    /// history and the liked songs (plays weigh 3, history 2, likes 1).
    /// Only the artists of his own library (most played first). No related
    /// artists and no listening history: YouTube history and radio picks
    /// brought in unrelated pop.
    func releaseTaste() -> (seeds: [String], related: [String]) {
        (favouriteArtists().map(\.title) + (index?.artists.map(\.title) ?? []), [])
    }

    func mixArtists() -> [MusicItem] {
        var result = favouriteArtists()
        var known = Set(result.map { MusicCatalog.key($0.title) })
        var score: [String: (name: String, value: Int)] = [:]
        func count(_ tracks: [MusicItem], _ weight: Int) {
            for track in tracks {
                let name = MusicCatalogMatch.artist(track)
                let key = MusicCatalog.key(name)
                guard !name.isEmpty, !known.contains(key), MusicCatalogMatch.isArtistName(name) else { continue }
                score[key] = (name, (score[key]?.value ?? 0) + weight)
            }
        }
        count(recent, 3)
        count(history, 2)
        count(index?.liked ?? [], 1)
        for (key, entry) in score.sorted(by: { $0.value.value != $1.value.value ? $0.value.value > $1.value.value : $0.key < $1.key })
        where known.insert(key).inserted {
            result.append(MusicItem(id: "cine-artist:" + key, kind: .artist, title: entry.name, subtitle: "", artists: [],
                                    album: nil, thumbnail: nil, duration: nil, explicit: false, playlistId: nil))
        }
        return result
    }

    /// Albums you played before but not lately, then other library albums you
    /// have not played recently (a stable pick that changes once a day).
    func forgottenAlbums() -> [MusicItem] {
        guard let index else { return [] }
        let recentAlbums = Set(recent.compactMap { track in
            track.album.map { MusicCatalog.key($0.title, MusicCatalogMatch.artist(track)) }
        })
        func fresh(_ album: MusicItem) -> Bool { !recentAlbums.contains(MusicCatalog.key(album.title, MusicCatalogMatch.artist(album))) }
        var result = frequent.filter(fresh)
        if result.count < 30 {
            let day = Int(Date().timeIntervalSince1970 / 86_400)
            let known = Set(result.map(\.id))
            let pool = index.albums.filter { !known.contains($0.id) && fresh($0) }
            if !pool.isEmpty {
                let step = max(1, pool.count / 30)
                let offset = day % max(1, step)
                result += stride(from: offset, to: pool.count, by: step).prefix(30 - result.count).map { pool[$0] }
            }
        }
        return result
    }

    /// Recently played tracks folded into their albums (library albums first),
    /// keeping the order of the most recent play.
    func listeningContexts(_ tracks: [MusicItem]) -> [MusicItem] {
        let albums = index?.albums ?? []
        let byKey = Dictionary(albums.map { (MusicCatalog.key($0.title, MusicCatalogMatch.artist($0)), $0) },
                               uniquingKeysWith: { first, _ in first })
        let byTitle = Dictionary(albums.map { (MusicCatalog.key($0.title), $0) }, uniquingKeysWith: { first, _ in first })
        var seen = Set<String>()
        var output: [MusicItem] = []
        for track in tracks {
            var context = track
            if let name = track.album?.title, !name.isEmpty {
                if let album = byKey[MusicCatalog.key(name, MusicCatalogMatch.artist(track))] ?? byTitle[MusicCatalog.key(name)] {
                    context = album
                } else if let id = track.album?.id, !id.isEmpty {
                    context = MusicItem(id: id, kind: .album, title: name, subtitle: MusicCatalogMatch.artist(track),
                                        artists: track.artists, album: nil, thumbnail: track.thumbnail,
                                        duration: nil, explicit: false, playlistId: nil)
                }
            }
            if seen.insert(context.kind.rawValue + ":" + context.id).inserted { output.append(context) }
        }
        return output
    }

    /// YouTube Music mix playlists from the personal home (ids «RD…»).
    func mixPlaylists() -> [MusicItem] {
        var seen = Set<String>()
        return home.flatMap(\.items).filter { item in
            item.kind == .playlist && (item.id.hasPrefix("RD") || item.id.hasPrefix("VLRD")) && seen.insert(item.id).inserted
        }
    }

    static let historyGroup = "history"

    func sections() -> [MusicFeedSection] {
        var output: [MusicFeedSection] = []
        var group = Self.historyGroup
        var recommended = index?.recordingKeys ?? []
        recommended.formUnion(recent.map(MusicUnifiedIndex.recordingKey))
        var releaseKeys = Set(weekly.map(MusicUnifiedIndex.key))

        func add(_ id: String, _ title: String, _ items: [MusicItem], queue: Bool = false,
                 compact: Bool = false, tab: MusicUnifiedLibraryView.Tab? = nil) {
            // Only items whose picture is already known: no cover, no card.
            let visible = MusicUnifiedIndex.unique(library.visible(items)).filter {
                !hidden.contains($0.id) && MusicCatalogArtwork.hasKnownArtwork($0)
            }
            guard !visible.isEmpty else { return }
            let preview = visible.prefix(MusicPerfOptions.previewLimit).map {
                MusicShelfEntry(id: $0.kind.rawValue + ":" + $0.id, item: $0)
            }
            output.append(.init(id: id, title: title, data: .init(items: visible, preview: preview),
                                queue: queue, compact: compact, tab: tab, group: group))
        }
        func discover(_ items: [MusicItem]) -> [MusicItem] {
            library.visible(items).filter {
                MusicCatalogMatch.isRecommendation($0) && recommended.insert(MusicUnifiedIndex.recordingKey($0)).inserted
            }
        }

        let combinedDiscovery = Dictionary(grouping: discovery, by: \.id)
        let orderedDiscovery = ["cine-discovery-radio", "cine-discovery-year", "cine-discovery-albums", "cine-discovery-artists"].compactMap {
            combinedDiscovery[$0]?.first
        }

        // Personal history shelves lead the home whenever there is history.
        add("history.again", L("Listen again"), frequent)
        add("history.recent", L("Recently listened"),
            listeningContexts(recent.map(MusicCatalogMatch.cleanMetadata) + history.filter(MusicCatalogMatch.isMusicTrack)))

        for shelf in config where shelf.enabled {
            group = shelf.id
            switch shelf.kind {
            case .newThisWeek:
                // Releases of his artists and related ones only: never a general chart.
                let taste = releaseTaste()
                let year = combinedDiscovery["cine-discovery-year"]?.first?.items ?? []
                add("releases", shelf.title, MusicHomeStructure.releases(weekly + year, seeds: taste.seeds, related: taste.related))
            case .recent:
                // Board Main: what you listened to as albums (the track's album
                // from the library), a track only when it has no known album.
                let items = recent.map(MusicCatalogMatch.cleanMetadata) + history.filter(MusicCatalogMatch.isMusicTrack)
                add("recent", shelf.title, listeningContexts(items))
            case .likes:
                add("likes", accountConnected && !likesVerified ? L("Verified liked songs") : shelf.title, index?.liked ?? [], queue: true)
            case .mixes:
                // «Mixes for you»: radios of the most listened artists, with
                // generated «Mix 01» covers; suggestions while there are none.
                let liked = index?.liked ?? []
                let mixes = MusicHomeMix.items(artists: mixArtists(), albums: index?.artistAlbums ?? [:],
                                               recent: recent + history + liked)
                if !mixes.isEmpty { add("mixes", shelf.title, mixes) }
                else { add("unified-recommendations", shelf.title, discover(personal), queue: true) }
            case .discoveryTracks, .discoveryAlbums, .discoveryArtists:
                for suggestion in orderedDiscovery {
                    let allSuggestions = combinedDiscovery[suggestion.id]?.flatMap(\.items) ?? suggestion.items
                    switch shelf.kind {
                    case .discoveryTracks: guard suggestion.id == "cine-discovery-radio" else { continue }
                    case .discoveryAlbums: guard ["cine-discovery-albums", "cine-discovery-year"].contains(suggestion.id) else { continue }
                    case .discoveryArtists: guard suggestion.id == "cine-discovery-artists" else { continue }
                    default: continue
                    }
                    let items: [MusicItem]
                    if suggestion.id == "cine-discovery-radio" {
                        items = discover(allSuggestions)
                    } else {
                        items = library.visible(allSuggestions).filter { item in
                            if item.kind == .artist {
                                return MusicCatalogMatch.isArtistName(item.title) && item.id.hasPrefix("UC") &&
                                    index?.artistNames.contains(MusicCatalog.key(item.title)) != true
                            }
                            guard item.kind == .album || item.kind == .single, !MusicCatalogMatch.artist(item).isEmpty,
                                  index?.albumKeys.contains(MusicUnifiedIndex.key(item)) != true else { return false }
                            return releaseKeys.insert(MusicUnifiedIndex.key(item)).inserted
                        }
                    }
                    let title = suggestion.id == "cine-discovery-artists" || shelf.kind == .discoveryAlbums ? shelf.title : L(suggestion.title)
                    // Artist circles carry only the name (YouTube subtitles are audience counts).
                    let shown = items.map { item in
                        item.kind != .artist ? item : MusicItem(id: item.id, kind: .artist, title: item.title, subtitle: "",
                                                               artists: item.artists, album: nil, thumbnail: item.thumbnail,
                                                               duration: nil, explicit: false, playlistId: nil)
                    }
                    add(suggestion.id, title, shown, queue: suggestion.id == "cine-discovery-radio")
                }
            case .playlists: add(shelf.id, shelf.title, index?.playlists ?? [], tab: .playlists)
            case .artists:
                // Board Main: round portrait, name, «N albums».
                let artists = favouriteArtists().map { artist in
                    let count = index?.artistAlbums[artist.id]?.count ?? 0
                    return MusicItem(id: artist.id, kind: .artist, title: artist.title,
                                     subtitle: count > 0 ? L("%d albums", count) : "", artists: artist.artists,
                                     album: nil, thumbnail: artist.thumbnail, duration: nil, explicit: false, playlistId: nil)
                }
                add(shelf.id, shelf.title, artists, tab: .artists)
            case .forgotten: add(shelf.id, shelf.title, forgottenAlbums())
            case .appleLibrary:
                add("library-albums", L("Albums in your audio library"), index?.albums ?? [], tab: .albums)
                add("library-songs", L("Songs in your audio library"), index?.songs ?? [], queue: true, tab: .songs)
            case .recentAlbums: add(shelf.id, shelf.title, added, tab: .albums)
            case .frequentAlbums: add(shelf.id, shelf.title, frequent)
            case .moods:
                if moods { output.append(.init(id: "music.moods", title: shelf.title, data: .init(items: [], preview: []))) }
            case .myMusic:
                if !library.albums.isEmpty || !library.artists.isEmpty || !library.playlists.isEmpty ||
                    (!library.favorites.isEmpty && !config.contains { $0.kind == .likes && $0.enabled }) {
                    output.append(.init(id: "local-library", title: shelf.title, data: .init(items: [], preview: []), group: group))
                }
            case .youtube:
                for row in home where !row.isCountryPopularity {
                    add(row.id, row.title.isEmpty ? L("Music") : row.title, row.items.filter { candidate in
                        switch candidate.kind {
                        case .song, .video: return MusicCatalogMatch.isMusicTrack(candidate)
                        case .playlist: return index?.collections[candidate.id]?.isEmpty == false
                        case .artist: return MusicCatalogMatch.isArtistName(candidate.title)
                        default: return true
                        }
                    })
                }
            case .charts:
                for row in charts { add("charts." + row.id, row.title.isEmpty ? shelf.title : L(row.title), row.items) }
            case .custom(_, let tracksOnly):
                add(shelf.id, shelf.title, custom[shelf.id] ?? [], queue: shelf.content == .tracks || tracksOnly)
            case .genre:
                add(shelf.id, shelf.title, custom[shelf.id] ?? [])
            }
        }
        return output
    }
}

/// Not observed: a cache for MusicView.tasteReleases.
final class ReleaseMemo {
    var key = 0
    var value: [MusicItem]?
}
