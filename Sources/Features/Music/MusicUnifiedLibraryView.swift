import SwiftUI

struct MusicUnifiedIndex {
    var albums: [MusicItem]
    var artists: [MusicItem]
    var playlists: [MusicItem]
    var songs: [MusicItem]
    var liked: [MusicItem]
    /// «Loved» as covers: loved albums first, then the albums of loved tracks.
    var lovedAlbums: [MusicItem] = []
    var collections: [String: [MusicItem]]
    var artistAlbums: [String: [MusicItem]] = [:]
    var years: [String: Int] = [:]
    var artistNames: Set<String> = []
    var albumKeys: Set<String> = []
    var recordingKeys: Set<String> = []
    static func recordingKey(_ item: MusicItem) -> String {
        MusicCatalog.key(MusicCatalogMatch.title(item), MusicCatalogMatch.artist(item))
    }
    static func key(_ item: MusicItem) -> String {
        switch item.kind {
        case .song, .video:
            return MusicCatalog.key(item.title, MusicCatalogMatch.artist(item), item.album?.title ?? "")
        case .artist, .playlist: return MusicCatalog.key(item.title)
        default: return MusicCatalog.key(item.title, MusicCatalogMatch.artist(item))
        }
    }
    static func lovedAlbums(liked: [MusicItem], albums: [MusicItem], collections: [String: [MusicItem]]) -> [MusicItem] {
        let byID = Dictionary(albums.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let byKey = Dictionary(albums.map { (MusicCatalog.key($0.title, MusicCatalogMatch.artist($0)), $0) }, uniquingKeysWith: { first, _ in first })
        let byTitle = Dictionary(grouping: albums) { MusicCatalog.key($0.title) }
        var trackAlbum: [String: String] = [:]
        for (id, tracks) in collections where byID[id] != nil {
            for track in tracks { trackAlbum[key(track)] = id }
        }
        var seen = Set<String>(), result: [MusicItem] = []
        func add(_ album: MusicItem?) {
            guard let album, seen.insert(album.id).inserted else { return }
            result.append(album)
        }
        for item in liked where item.kind == .album || item.kind == .single {
            add(byID[item.id] ?? byKey[MusicCatalog.key(item.title, MusicCatalogMatch.artist(item))] ?? item)
        }
        for item in liked where item.kind == .song || item.kind == .video {
            if let id = trackAlbum[key(item)] { add(byID[id]); continue }
            guard let ref = item.album, !ref.title.isEmpty else { continue }
            if let id = ref.id, let album = byID[id] { add(album); continue }
            if let album = byKey[MusicCatalog.key(ref.title, MusicCatalogMatch.artist(item))] { add(album); continue }
            if let same = byTitle[MusicCatalog.key(ref.title)], same.count == 1 { add(same[0]) }
        }
        return result
    }
    static func unique(_ items: [MusicItem]) -> [MusicItem] {
        var seen = Set<String>()
        return items.filter {
            let kind: MusicItemKind = $0.kind == .single ? .album : $0.kind == .video ? .song : $0.kind
            return seen.insert(kind.rawValue + "|" + key($0)).inserted
        }
    }
    init(catalog: MusicCatalogIndex, local: MusicLocalLibrary, account: [MusicItem],
         accountLikes: [MusicItem], accountTracks: [String: [MusicItem]], disk: MusicServerLibrary,
         verifiedPlaylists: Set<String> = []) {
        let localLists = local.playlists.map { p in
            MusicCatalogIndex.item(id: "local:playlist:" + p.id.uuidString, kind: .playlist, title: p.name, artist: L("My music"))
        }
        let localSongs = (local.favorites + local.playlists.flatMap(\.tracks)).filter(MusicCatalogMatch.isMusicTrack)
        let accountSongs = (account + accountTracks.values.flatMap { $0 }).filter(MusicCatalogMatch.isMusicTrack)
        let verifiedLikes = accountLikes.filter(MusicCatalogMatch.isMusicTrack)
        let allSongs = disk.tracks + localSongs + verifiedLikes + accountSongs + catalog.tracks
        songs = Self.unique(local.visible(allSongs))
        let byKey = Dictionary(songs.map { (Self.key($0), $0) }, uniquingKeysWith: { first, _ in first })
        func preferred(_ items: [MusicItem]) -> [MusicItem] {
            Self.unique(local.visible(items).map { byKey[Self.key($0)] ?? $0 })
        }
        albums = Self.unique(local.visible(disk.albums + local.albums + account.filter { $0.kind == .album || $0.kind == .single } + catalog.albums))
            .sorted {
                let left = MusicCatalogMatch.artist($0), right = MusicCatalogMatch.artist($1)
                if left.caseInsensitiveCompare(right) == .orderedSame { return $0.title.localizedStandardCompare($1.title) == .orderedAscending }
                return left.localizedStandardCompare(right) == .orderedAscending
            }
        liked = preferred(local.favorites.filter(MusicCatalogMatch.isMusicTrack) + verifiedLikes + catalog.liked)
        playlists = Self.unique(localLists + account.filter {
            guard $0.kind == .playlist else { return false }
            if let tracks = accountTracks[$0.id] { return tracks.contains(where: MusicCatalogMatch.isMusicTrack) }
            return verifiedPlaylists.contains($0.id)
        } + catalog.playlists)
        collections = catalog.collectionTracks.filter { !$0.key.hasPrefix("catalog:artist:") }.mapValues(preferred)
        years = catalog.years
        for (id, tracks) in disk.albumTracks { collections[id] = preferred(tracks) }
        for (id, tracks) in accountTracks { collections[id] = preferred(tracks.filter(MusicCatalogMatch.isMusicTrack)) }
        for p in local.playlists { collections["local:playlist:" + p.id.uuidString] = preferred(p.tracks.filter(MusicCatalogMatch.isMusicTrack)) }
        // A various-artists compilation arrives split per track artist: many
        // «albums» with the same title and one to three tracks each. Join them
        // back into one compilation (its first part keeps the id and cover).
        (albums, collections) = Self.mergingCompilations(albums, collections)
        lovedAlbums = Self.lovedAlbums(liked: liked, albums: albums, collections: collections)
        // Build artist rows from all sources, using the same deduplicated songs.
        var artistItems: [String: MusicItem] = [:]
        for artist in local.visible(catalog.artists + local.artists + account.filter({ $0.kind == .artist }))
            where MusicCatalogMatch.isArtistName(artist.title) && !MusicCatalogMatch.isCompilationArtist(artist.title) {
            artistItems[MusicCatalog.key(artist.title)] = artist
        }
        for song in songs {
            for artist in song.artists {
                let key = MusicCatalog.key(artist.name)
                guard !key.isEmpty, MusicCatalogMatch.isArtistName(artist.name),
                      !MusicCatalogMatch.isCompilationArtist(artist.name) else { continue }
                if artistItems[key] == nil {
                    artistItems[key] = MusicCatalogIndex.item(id: MusicCatalog.identifier("artist", key), kind: .artist, title: artist.name, artist: "")
                }
                if let item = artistItems[key] { collections[item.id, default: []].append(song) }
            }
        }
        artistNames = Set(artistItems.keys)
        albumKeys = Set(albums.map(Self.key))
        recordingKeys = Set(songs.map(Self.recordingKey))
        artists = artistItems.values.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        let artistIDs = Dictionary(artists.map { (MusicCatalog.key($0.title), $0.id) }, uniquingKeysWith: { first, _ in first })
        for album in albums {
            if let id = artistIDs[MusicCatalog.key(MusicCatalogMatch.artist(album))] {
                artistAlbums[id, default: []].append(album)
            }
        }
    }
    private static func mergingCompilations(_ input: [MusicItem], _ inputCollections: [String: [MusicItem]]) -> ([MusicItem], [String: [MusicItem]]) {
        var albums = input
        var collections = inputCollections
        var groups: [String: [Int]] = [:]
        for (offset, album) in albums.enumerated() { groups[MusicCatalog.key(album.title), default: []].append(offset) }
        var merged = Set<Int>()
        for offsets in groups.values where offsets.count >= 3 {
            let parts = offsets.map { albums[$0] }
            let artistKeys = Set(parts.map { MusicCatalog.key(MusicCatalogMatch.artist($0)) })
            guard artistKeys.count >= 3, parts.allSatisfy({ (collections[$0.id]?.count ?? 1) <= 3 }) else { continue }
            let first = parts[0]
            let various = L("Various Artists")
            albums[offsets[0]] = MusicItem(id: first.id, kind: .album, title: first.title, subtitle: various,
                                           artists: [MusicArtistRef(id: nil, name: various)], album: nil,
                                           thumbnail: parts.compactMap(\.thumbnail).first, duration: nil,
                                           explicit: false, playlistId: nil)
            var tracks: [MusicItem] = []
            for part in parts { tracks += collections[part.id] ?? [] }
            if !tracks.isEmpty { collections[first.id] = tracks }
            merged.formUnion(offsets.dropFirst())
        }
        if !merged.isEmpty { albums = albums.enumerated().filter { !merged.contains($0.offset) }.map(\.element) }
        return (albums, collections)
    }
    func page(_ item: MusicItem) -> MusicCollectionPage? {
        guard let tracks = collections[item.id] else { return nil }
        return .init(item: item, description: nil, year: years[item.id].map(String.init), trackCount: tracks.count, totalDuration: nil, tracks: tracks, continuation: nil)
    }
}

/// Visible album cards resolve on demand. A task is cancelled as the card leaves
/// the lazy grid; the actor caps all album and song searches at four.
/// Equatable on what it shows: the library view owns focus states and re-runs on
/// every focus move, and without this every visible card (~23) re-ran with it.
struct MusicCatalogCard: View, Equatable {
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.item == rhs.item && lhs.language == rhs.language }
    let item: MusicItem
    let language: AppLanguage
    let select: (MusicItem) -> Void
    var focus: FocusState<String?>.Binding? = nil

    var body: some View {
        let card = MusicCard(item: item) { select(item) }
            .withTrackLinks(language: language, open: select)
            .fixedCatalogCaption()
        if let focus { card.withExternalFocus(focus, key: item.id) }
        else { card }

    }
}

struct MusicCatalogShelf: View {
    let title: String
    let items: [MusicItem]
    let language: AppLanguage
    let select: (MusicItem) -> Void
    let seeAll: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(title).font(Theme.Typography.shelfTitle)
                .accessibilityAddTraits(.isHeader)
                .padding(.horizontal, Theme.Spacing.screenH)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 40) {
                    ForEach(Array(items.prefix(12))) { item in
                        MusicCatalogCard(item: item, language: language, select: select)
                    }
                    Button(action: seeAll) {
                        HStack(spacing: 12) {
                            Text(L("See All")).font(Theme.Typography.shelfName).fixedSize()
                            Image(systemName: "chevron.right").font(Theme.Typography.shelfName)
                        }
                        .frame(width: 260, height: 260)
                    }.buttonStyle(.card)
                }
                .padding(.horizontal, Theme.Spacing.screenH)
                .padding(.vertical, 30)
            }
            .scrollClipDisabled()
            .focusSection()
        }
    }
}

struct MusicUnifiedLibraryView: View {
    enum Tab: String, CaseIterable {
        case albums = "Albums", artists = "Artists", songs = "Tracks", playlists = "Playlists", liked = "Loved"
    }
    enum DiskFilter: String, CaseIterable { case all = "Show all", disk = "On disk", online = "Online only" }
    enum SortOrder: String, CaseIterable { case added = "Recently added", artist = "By artist", title = "By title", year = "By year" }
    let index: MusicUnifiedIndex
    let language: AppLanguage
    @Binding var tab: Tab
    let select: (MusicItem) -> Void
    let play: ([MusicItem], Int, String, Bool) -> Void
    var presented = true
    /// Inside the Music tab: Back from the category bar goes to the «Music
    /// Library» navigation pill (Apple TV: Back climbs to the top first).
    var backToNavigation = false
    var sources: [MusicCatalog.Source] = []
    /// Library albums, newest first (first seen in CINÉ).
    var recentlyAdded: [MusicItem] = []
    var close: () -> Void = {}
    @FocusState private var gridFocus: String?
    @FocusState private var tabFocus: Tab?
    @FocusState private var filterFocus: String?
    @State private var limits: [Tab: Int] = [:]
    @State private var scrollPositions: [Tab: ScrollPosition] = [:]
    private var limit: Int { limits[tab, default: 120] }
    /// Not observed: written on every focus move.
    @State private var lastFocusedBox = LibraryFocusMemory()
    private var lastFocused: [Tab: String] {
        get { lastFocusedBox.value }
        nonmutating set { lastFocusedBox.value = newValue }
    }
    @State private var returnItem: String?
    @State private var filter: DiskFilter = .all
    @State private var sort: SortOrder = .added
    /// Sort / source choice in a centred glass panel (never a system menu).
    @State private var choosing: String?
    @FocusState private var choiceFocus: String?
    @State private var sourceID: String?
    @State private var shown: [MusicItem] = []
    @State private var shownKey = ""
    /// Tab counts, computed off the main thread (16 000 tracks).
    @State private var counts: [Tab: Int] = [:]
    private let disk = MusicDiskIndex.shared

    private func base(_ tab: Tab) -> [MusicItem] {
        switch tab {
        case .albums: index.albums
        case .artists: index.artists
        case .playlists: index.playlists
        case .songs: index.songs
        case .liked: index.lovedAlbums
        }
    }
    private var hasFilters: Bool { tab == .albums || tab == .songs || tab == .liked }
    private var items: [MusicItem] { shownKey == currentKey ? shown : base(tab) }
    private var currentKey: String {
        [tab.rawValue, filter.rawValue, sort.rawValue, sourceID ?? "", String(index.albums.count),
         String(index.songs.count), String(disk.albumKeys.count), String(MusicArtworkGate.shared.revision)].joined(separator: "|")
    }
    private func onDisk(_ item: MusicItem) -> Bool {
        if MusicServerLibrary.isDisk(item) { return true }
        if item.kind == .song || item.kind == .video {
            guard let album = item.album else { return false }
            return disk.albumKeys.contains(MusicCatalog.key(album.title, MusicCatalogMatch.artist(item)))
        }
        return disk.contains(item)
    }
    /// Filtering and sorting thousands of items runs off the main thread, so
    /// moving focus never waits for it.
    private func recompute() async {
        let key = currentKey
        let request = LibraryQuery(
            items: base(tab), hidden: MusicArtworkGate.shared.hidden, needsArtwork: !isList,
            filter: hasFilters ? filter : .all, diskKeys: disk.albumKeys,
            sourceKeys: hasFilters ? sourceKeys() : nil, byRecording: tab == .songs,
            sort: tab == .albums ? sort : nil, rank: recentlyAdded.map(\.id), years: index.years)
        let list = await Task.detached(priority: .userInitiated) { request.run() }.value
        guard !Task.isCancelled, key == currentKey else { return }
        shown = list
        shownKey = key
        counts[tab] = list.count
    }
    private func sourceKeys() -> Set<String>? {
        guard let sourceID, let source = sources.first(where: { $0.id == sourceID }) else { return nil }
        return tab != .songs ? Set(source.albums.map { MusicCatalog.key($0.title, $0.artist) })
            : Set(source.tracks.map { MusicCatalog.key($0.title, $0.artist) })
    }
    private func recount() async {
        let hidden = MusicArtworkGate.shared.hidden
        let inputs = Tab.allCases.map { ($0, base($0), $0 != .songs) }
        let result = await Task.detached(priority: .utility) {
            var out: [Tab: Int] = [:]
            for (tab, items, art) in inputs {
                out[tab] = items.filter { !hidden.contains($0.id) && (!art || MusicCatalogArtwork.hasKnownArtwork($0)) }.count
            }
            return out
        }.value
        guard !Task.isCancelled else { return }
        for (key, value) in result where key != tab || shownKey != currentKey { counts[key] = value }
    }
    private func count(_ tab: Tab) -> String {
        (counts[tab] ?? base(tab).count).formatted(.number.locale(Localizer.language.locale))
    }
    private var isList: Bool { tab == .songs }
    private func restore(_ id: String) async {
        guard items.contains(where: { $0.id == id }) else { return }
        await Task.yield()
        guard !Task.isCancelled else { return }
        // The scroll view remains mounted. Never animate a second scroll
        // after the focus engine has already restored the selected tile.
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { gridFocus = id }
    }

    private var tabsRow: some View {
        HStack(spacing: 12) {
            ForEach(Tab.allCases, id: \.self) { category in
                Button {
                    guard tab != category else { return }
                    tab = category
                    gridFocus = nil
                    tabFocus = category
                } label: {
                    MusicLibraryChip(title: L(category.rawValue), count: count(category), selected: tab == category, large: true)
                }
                .buttonStyle(LabelOnlyButtonStyle())
                .focusEffectDisabled()
                .focused($tabFocus, equals: category)
                .accessibilityAddTraits(tab == category ? .isSelected : [])
                .accessibilityIdentifier("music.library.tab." + category.rawValue)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Theme.Spacing.screenH - 22)
        .focusSection()
    }

    private var filterRow: some View {
        HStack(spacing: 8) {
            ForEach(DiskFilter.allCases, id: \.self) { value in
                Button {
                    filter = value
                } label: {
                    MusicLibraryChip(title: value == .disk && disk.loaded ? L("On disk") + " · " + disk.albumCount.formatted(.number.locale(Localizer.language.locale)) : L(value.rawValue),
                                     count: nil, selected: filter == value, large: false)
                }
                .buttonStyle(LabelOnlyButtonStyle())
                .focusEffectDisabled()
                .focused($filterFocus, equals: value.rawValue)
                .accessibilityAddTraits(filter == value ? .isSelected : [])
                .accessibilityIdentifier("music.library.filter." + value.rawValue)
            }
            Spacer(minLength: 24)
            HStack(spacing: 24) {
            if tab == .albums {
                Button { choosing = "sort" } label: {
                    MusicLibraryMenuLabel(title: L(sort.rawValue))
                }
                .buttonStyle(LabelOnlyButtonStyle())
                .focusEffectDisabled()
                .focused($filterFocus, equals: "sort")
                .accessibilityIdentifier("music.library.sort")
            }
            if !sources.isEmpty {
                Button { choosing = "source" } label: {
                    MusicLibraryMenuLabel(title: sources.first(where: { $0.id == sourceID }).map(sourceTitle) ?? L("All accounts"))
                }
                .buttonStyle(LabelOnlyButtonStyle())
                .focusEffectDisabled()
                .focused($filterFocus, equals: "source")
                .accessibilityIdentifier("music.library.source")
            }
            }
        }
        .padding(.leading, Theme.Spacing.screenH - 20)
        .padding(.trailing, Theme.Spacing.screenH)
        .focusSection()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
                tabsRow
                    .zIndex(1)
                if hasFilters { filterRow.zIndex(1) }
                ScrollView {
                    Color.clear.frame(height: 1).id("library-top")
                    if isList {
                        LazyVStack(spacing: 12) {
                            ForEach(Array(items.prefix(limit).enumerated()), id: \.element.id) { offset, item in
                                MusicRow(item: item, number: offset + 1, trackCount: items.count, showsArtwork: true,
                                         externalFocus: $gridFocus, focusKey: item.id, menuLanguage: language, openRelated: select) {
                                    returnItem = item.id
                                    play(items, offset, L(tab.rawValue), false)
                                }
                                .id(item.id)
                                .onAppear { if offset >= limit - 18 { limits[tab] = min(items.count, limit + 120) } }
                            }
                        }.padding(.horizontal, Theme.Spacing.screenH)
                    } else {
                        LazyVGrid(columns: Array(repeating: GridItem(.fixed(260), spacing: 40), count: 6),
                                  alignment: .leading, spacing: 34) {
                            ForEach(Array(items.prefix(limit).enumerated()), id: \.element.id) { offset, item in
                                MusicCatalogCard(item: item, language: language, select: { selected in
                                    returnItem = item.id
                                    select(selected)
                                }, focus: $gridFocus)
                                .equatable()
                                .id(item.id)
                                .onAppear { if offset >= limit - 18 { limits[tab] = min(items.count, limit + 120) } }
                            }
                        }
                        .padding(.horizontal, Theme.Spacing.screenH)
                    }
                    if items.isEmpty {
                        Text(L(filter == .disk ? "Nothing on disk yet" : "No tracks"))
                            .font(Theme.Typography.detailItemMeta)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, Theme.Spacing.screenH)
                            .padding(.vertical, 40)
                    }
                }
                .contentMargins(.top, 16, for: .scrollContent)
                .contentMargins(.bottom, 100, for: .scrollContent)
                .scrollClipDisabled()
                .mask {
                    VStack(spacing: 0) {
                        LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: 20)
                        Rectangle().fill(.black)
                    }
                }
                .scrollPosition(Binding(get: { scrollPositions[tab] ?? ScrollPosition() },
                                        set: { scrollPositions[tab] = $0 }))
                .scrollIndicators(.hidden)
                .focusSection()
                .onChange(of: gridFocus) { _, id in
                    if let id { lastFocused[tab] = id }
                }
            }
            .padding(.top, 136)
            .defaultFocus($tabFocus, tab)
            .task(id: currentKey) { await recompute() }
            .task(id: String(index.albums.count) + "|" + String(index.songs.count) + "|" + String(MusicArtworkGate.shared.revision)) { await recount() }
            .task(id: tab.rawValue + filter.rawValue + sort.rawValue + (sourceID ?? "")) {
                try? await Task.sleep(for: .seconds(1))
                await MusicArtworkSweep.run(Array(items.prefix(240)))
            }
            #if DEBUG
            .task {
                if ProcessInfo.processInfo.environment["CINE_DEBUG_MUSIC"] == "ondisk" { filter = .disk }
                if ProcessInfo.processInfo.environment["CINE_DEBUG_MUSIC_TAB"] == "liked" { tab = .liked }
            }
            #endif
            .onExitCommand(perform: presented ? {
                if gridFocus != nil || filterFocus != nil {
                    gridFocus = nil
                    filterFocus = nil
                    tabFocus = tab
                    var position = scrollPositions[tab] ?? ScrollPosition()
                    position.scrollTo(edge: .top)
                    withAnimation(.easeInOut(duration: 0.35)) { scrollPositions[tab] = position }
                } else if backToNavigation {
                    tabFocus = nil
                    MusicChromeFocus.shared.navReachable = true
                    NotificationCenter.default.post(name: .musicFocusNavigation, object: nil)
                } else { close() }
            } : nil)
            .onReceive(PerfProbe.steps) { note in
                guard PerfProbe.rowsAutopilot, presented, let step = note.userInfo?["step"] as? PerfProbe.Step else { return }
                switch step {
                case .libraryFocus(let index) where index < items.count: gridFocus = items[index].id
                case .libraryTabs:
                    tabFocus = tab
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(300))
                        PerfProbe.shared.libraryFocusLog("tabs=\(tabFocus != nil) libraryTop=\(MusicChromeFocus.shared.libraryTop) libraryOpen=\(MusicChromeFocus.shared.libraryOpen)")
                    }
                default: break
                }
            }
            .onChange(of: items.count, initial: true) { _, count in PerfProbe.shared.libraryReady(count: count) }
            .onChange(of: tabFocus != nil, initial: true) { _, top in
                guard backToNavigation, MusicChromeFocus.shared.libraryTop != top else { return }
                MusicChromeFocus.shared.libraryTop = top
            }
            .task(id: presented) {
                guard presented else { return }
                if let id = returnItem {
                    await restore(id)
                    if !Task.isCancelled { returnItem = nil }
                    return
                }
                // The library appears in the same transaction that opens it, so
                // defaultFocus alone can leave nothing focused: put focus on the
                // selected category once the view is on screen.
                for _ in 0..<8 {
                    try? await Task.sleep(for: .milliseconds(120))
                    guard !Task.isCancelled else { return }
                    if tabFocus != nil || filterFocus != nil || gridFocus != nil { return }
                    tabFocus = tab
                }
            }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .blur(radius: choosing == nil ? 0 : 30)
        .disabled(choosing != nil)
        .overlay { if choosing != nil { choicePanel } }
        .animation(.easeInOut(duration: 0.22), value: choosing)
    }

    private var choices: [(id: String, title: String, selected: Bool)] {
        if choosing == "sort" {
            return SortOrder.allCases.map { ($0.rawValue, L($0.rawValue), $0 == sort) }
        }
        return [("", L("All accounts"), sourceID == nil)] + sources.map { ($0.id, sourceTitle($0), $0.id == sourceID) }
    }

    /// An imported library is named by its service, never by its file name.
    private func sourceTitle(_ source: MusicCatalog.Source) -> String {
        let machineName = !source.name.contains(" ") && source.name.contains("-")
        guard machineName else { return source.name }
        let same = sources.filter { $0.importService == source.importService }
        guard same.count > 1, let number = same.firstIndex(where: { $0.id == source.id }) else { return source.importService.title }
        return source.importService.title + " " + String(number + 1)
    }

    private func choose(_ id: String) {
        if choosing == "sort" { sort = SortOrder(rawValue: id) ?? sort } else { sourceID = id.isEmpty ? nil : id }
        let opened = choosing
        choosing = nil
        filterFocus = opened
    }

    private var choicePanel: some View {
        ZStack {
            Color.black.opacity(0.35).ignoresSafeArea()
            VStack(spacing: 4) {
                ForEach(choices, id: \.id) { choice in
                    Button { choose(choice.id) } label: {
                        HStack(spacing: 16) {
                            Text(choice.title).lineLimit(1)
                            Spacer(minLength: 16)
                            if choice.selected { Image(systemName: "checkmark").font(.system(size: 24, weight: .bold)) }
                        }
                        .font(.system(size: 29, weight: choice.selected ? .bold : .medium))
                        .foregroundStyle(choiceFocus == choice.id ? Color.black : Color.white)
                        .padding(.horizontal, 28)
                        .frame(height: 72)
                        .background { if choiceFocus == choice.id { Capsule().fill(.white) } }
                        .contentShape(.capsule)
                    }
                    .buttonStyle(LabelOnlyButtonStyle())
                    .focusEffectDisabled()
                    .focused($choiceFocus, equals: choice.id)
                }
            }
            .padding(24)
            .frame(width: 620)
            .glassEffect(.regular, in: .rect(cornerRadius: 40, style: .continuous))
            .environment(\.colorScheme, .dark)
            .focusSection()
            .defaultFocus($choiceFocus, choices.first(where: \.selected)?.id, priority: .userInitiated)
            .onAppear { choiceFocus = choices.first(where: \.selected)?.id }
            .onExitCommand {
                let opened = choosing
                choosing = nil
                filterFocus = opened
            }
        }
        .transition(.opacity)
    }
}

/// Glass capsule with the current value and a chevron (sort / source).
private struct MusicLibraryMenuLabel: View {
    let title: String
    @Environment(\.isFocused) private var focused
    var body: some View {
        HStack(spacing: 10) {
            Text(title).font(.system(size: 23, weight: .semibold)).lineLimit(1)
            Image(systemName: "chevron.down").font(.system(size: 16, weight: .bold))
                .foregroundStyle(focused ? Color.black.opacity(0.6) : Color.secondary)
        }
        .foregroundStyle(focused ? Color.black : Color.primary)
        .padding(.horizontal, 24)
        .frame(height: 52)
        .background {
            if focused { Capsule().fill(.white) }
            else { FrostedPanelSurface(focused: false, radius: 26, alwaysVisible: true) }
        }
        .scaleEffect(focused ? 1.04 : 1)
        .shadow(color: .black.opacity(focused ? 0.3 : 0), radius: 18, y: 10)
        .animation(.easeOut(duration: 0.18), value: focused)
        .contentShape(.capsule)
        .fixedSize()
    }
}

/// Settings entry uses the same browser and opens the standard music page.
struct MusicLibrarySettingsBrowser: View {
    let profileID: UUID
    let language: AppLanguage
    @Environment(\.dismiss) private var dismiss
    @Environment(MusicPlayer.self) private var player
    @State private var index: MusicUnifiedIndex?
    @State private var selected: MusicItem?
    @State private var selectionTask: Task<Void, Never>?
    @State private var tab: MusicUnifiedLibraryView.Tab = .albums

    var body: some View {
        Group {
            ZStack {
                if let index {
                    MusicUnifiedLibraryView(index: index, language: language, tab: $tab, select: select, play: { items, offset, name, shuffle in
                        player.shuffle = false
                        player.play(queue: shuffle ? items.shuffled() : items, startAt: offset, source: name)
                    }, presented: selected == nil, close: { dismiss() })
                    .opacity(selected == nil ? 1 : 0).disabled(selected != nil).accessibilityHidden(selected != nil)
                } else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
                if let item = selected {
                    MusicDestinationView(item: item, profileID: profileID, client: YTMusicClient(language: language),
                        select: select, showPlayer: {}, initialCollection: index?.page(item), initialArtistAlbums: index?.artistAlbums[item.id] ?? [], initialArtistTracks: index?.collections[item.id] ?? [])
                }
            }
        }
        .task {
            let store = MusicCatalogStore.shared(profileID)
            let local = MusicLocalLibrary.forProfile(profileID)
            let browser = BrowserMusicSnapshot.read(profileID)?.payload
            let revision = UserDefaults.standard.integer(forKey: YouTubeAccount.revisionKey(profileID))
            let account = MusicAccountSnapshot.read(profileID: profileID, revision: revision)
            let disk = await MusicServerLibrary.load()
            guard !Task.isCancelled else { return }
            MusicDiskIndex.shared.update(disk)
            var accountItems: [MusicItem] = browser?.albums ?? []
            accountItems += browser?.playlists ?? []
            if let account { accountItems += account.library.flatMap { $0.items } }
            let likes: [MusicItem] = browser?.likes ?? account?.likes ?? []
            let tracks: [String: [MusicItem]] = browser?.playlistTracks ?? [:]
            index = MusicUnifiedIndex(catalog: store.index, local: local, account: accountItems,
                                      accountLikes: likes, accountTracks: tracks, disk: disk)
        }
        .onExitCommand(perform: selected != nil ? { selected = nil } : nil)
        .onDisappear { selectionTask?.cancel() }
    }
    private func select(_ item: MusicItem) {
        selectionTask?.cancel()
        if item.kind == .song || item.kind == .video { player.play(queue: [item], startAt: 0, source: item.title); return }
        selected = item
    }
}

/// Resolves artwork ahead of the grid: anything without a picture is hidden
/// before the viewer scrolls to it.
enum MusicArtworkSweep {
    @MainActor static func run(_ items: [MusicItem]) async {
        let gate = MusicArtworkGate.shared
        let pending = items.filter { !gate.isHidden($0) && ($0.kind == .artist || MusicCoverPrefetch.url($0) == nil) }
        guard !pending.isEmpty else { return }
        let language = Localizer.language
        await withTaskGroup(of: (MusicItem, Bool).self) { group in
            var iterator = pending.makeIterator()
            func next() -> Bool {
                guard !Task.isCancelled, let item = iterator.next() else { return false }
                group.addTask(priority: .utility) {
                    let url = await MusicCatalogArtwork.shared.displayArtwork(item, language: language)
                    return (item, url != nil)
                }
                return true
            }
            for _ in 0..<3 where next() {}
            while let (item, found) = await group.next() {
                guard !Task.isCancelled else { group.cancelAll(); return }
                if found { gate.reportFound(item) } else { gate.reportMissing(item) }
                _ = next()
            }
        }
    }
}

/// Library tab and filter: bold when selected, white capsule in focus (one white focus).
private struct MusicLibraryChip: View {
    let title: String
    let count: String?
    let selected: Bool
    let large: Bool
    @Environment(\.isFocused) private var focused
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(title)
                .font(.system(size: large ? 34 : 26, weight: selected ? (large ? .heavy : .bold) : .medium))
                .foregroundStyle(focused ? Color.black : (selected ? Color.primary : Color.secondary))
                .lineLimit(1)
            if let count {
                Text(count)
                    .font(.system(size: large ? 24 : 20, weight: .medium))
                    .foregroundStyle(focused ? AnyShapeStyle(Color.black.opacity(0.55)) : AnyShapeStyle(.tertiary))
            }
        }
        .padding(.horizontal, large ? 22 : 20)
        .frame(height: large ? 68 : 52)
        .background { if focused { Capsule().fill(.white) } }
        .scaleEffect(focused ? 1.04 : 1)
        .shadow(color: .black.opacity(focused ? 0.3 : 0), radius: 16, y: 8)
        .animation(.easeOut(duration: 0.16), value: focused)
        .contentShape(.capsule)
        .fixedSize()
    }
}

/// One library list request, run off the main thread.
private struct LibraryQuery: Sendable {
    let items: [MusicItem]
    let hidden: Set<String>
    let needsArtwork: Bool
    let filter: MusicUnifiedLibraryView.DiskFilter
    let diskKeys: Set<String>
    let sourceKeys: Set<String>?
    let byRecording: Bool
    let sort: MusicUnifiedLibraryView.SortOrder?
    let rank: [String]
    let years: [String: Int]

    private func onDisk(_ item: MusicItem) -> Bool {
        if MusicServerLibrary.isDisk(item) { return true }
        switch item.kind {
        case .song, .video:
            guard let album = item.album else { return false }
            return diskKeys.contains(MusicCatalog.key(album.title, MusicCatalogMatch.artist(item)))
        case .album, .single: return diskKeys.contains(MusicUnifiedIndex.key(item))
        default: return false
        }
    }

    func run() -> [MusicItem] {
        var list = hidden.isEmpty ? items : items.filter { !hidden.contains($0.id) }
        // Albums, artists and playlists only with a known picture (board rule).
        if needsArtwork { list = list.filter(MusicCatalogArtwork.hasKnownArtwork) }
        switch filter {
        case .all: break
        case .disk: list = list.filter(onDisk)
        case .online: list = list.filter { !onDisk($0) }
        }
        if let sourceKeys {
            list = list.filter { sourceKeys.contains(byRecording ? MusicUnifiedIndex.recordingKey($0) : MusicUnifiedIndex.key($0)) }
        }
        switch sort {
        case .none: break
        case .added:
            var order: [String: Int] = [:]
            for (offset, id) in rank.enumerated() where order[id] == nil { order[id] = offset }
            list.sort { (order[$0.id] ?? .max) < (order[$1.id] ?? .max) }
        case .artist:
            // Unknown artists go last, never at the top of the library.
            list.sort { left, right in
                let l = MusicCatalogMatch.artist(left), r = MusicCatalogMatch.artist(right)
                if l.isEmpty != r.isEmpty { return !l.isEmpty }
                return l.localizedStandardCompare(r) == .orderedAscending
            }
        case .title: list.sort { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        case .year: list.sort { (years[$0.id] ?? 0) > (years[$1.id] ?? 0) }
        }
        return list
    }
}

final class LibraryFocusMemory {
    var value: [MusicUnifiedLibraryView.Tab: String] = [:]
}
