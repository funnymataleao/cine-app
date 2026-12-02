import SwiftUI
import UIKit

struct SearchView: View {
    @Bindable var model: SearchModel
    let profileID: UUID
    let language: AppLanguage
    let active: Bool
    let openNavigation: () -> Void
    let openSources: (SettingsView.Row) -> Void
    let openMusic: (MusicItem) -> Void
    let openPlayer: () -> Void
    @Environment(Kinopub.self) private var kinopub
    @AppStorage(ServerCredentials.revisionKey) private var serverRevision = 0
    @AppStorage("cine.kinopub.enabled") private var kinoEnabled = true
    @FocusState private var focused: String?
    @State private var keyboardRequest = 0
    @State private var detail: DetailsSelection?
    @State private var scrollProxy: ScrollViewProxy?
    /// Search hides under an open title page once its opening animation has finished.
    @State private var detailCovers = false
    @State private var musicPath: [MusicItem] = []
    @State private var musicOrigin: String?
    @State private var detailLane = ""
    @State private var frames: [String: CGRect] = [:]
    @State private var returnFocus: String?
    @State private var bestDetails: Title?
    @State private var pageRequest: Task<Void, Never>?
    @State private var visibleRows = Set<String>()
    @State private var keyboardBackRequested = false
    private var fixtures: Bool { ProcessInfo.processInfo.arguments.contains("-UITestFixtures") }
    private var key: SearchModel.Key { model.key(language) }
    private var availabilityKey: String { "\(serverRevision):\(kinoEnabled):\(kinopub.connected)" }
    private let columns = Array(repeating: GridItem(.fixed(260), spacing: 40), count: 6)

    private struct Request: Hashable {
        let key: SearchModel.Key
        let active: Bool
        let retry: Int
    }

    var body: some View {
        ZStack {
        NavigationStack {
            ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 34) {
                        segments
                        if model.trimmed.isEmpty { emptyContent }
                        else { resultContent }
                    }
                    .padding(.horizontal, Theme.Spacing.screenH)
                    .padding(.top, 30)
                    .padding(.bottom, 80)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .scrollPosition($model.position)
                .scrollClipDisabled()
                .scrollIndicators(.hidden)
                // Same left edge as Home: screenH from the screen edge, not from the safe area.
                .ignoresSafeArea(.container, edges: .horizontal)
                .onAppear { scrollProxy = reader }
                .background {
                    SearchKeyboardFocus(request: keyboardRequest)
                        .frame(width: 0, height: 0)
                }
                .onChange(of: focused) { _, value in
                    guard let value else { return }
                    model.lastFocus = value
                    if keyboardBackRequested { keyboardBackRequested = false }
                    if model.displayed == key, model.scope != .all, value.hasPrefix("grid|"),
                       let index = gridTitles.firstIndex(where: { value == cardID("grid", $0) }),
                       index >= max(0, gridTitles.count - 12) {
                        if pageRequest == nil {
                            let requestedKey = key
                            pageRequest = Task { @MainActor in
                                defer { pageRequest = nil }
                                await model.more(requestedKey, fixtures: fixtures)
                            }
                        }
                    }
                }
                .onChange(of: active) { _, value in
                    if !value {
                        focused = nil
                        detail = nil
                        pageRequest?.cancel()
                        keyboardBackRequested = false
                    } else if let last = model.lastFocus { focused = last }
                }
                .onChange(of: model.query) { _, _ in
                    bestDetails = nil
                    pageRequest?.cancel()
                    keyboardBackRequested = false
                    if model.trimmed.isEmpty { model.lastFocus = nil }
                }
                .onChange(of: model.scope) { _, _ in
                    bestDetails = nil
                    pageRequest?.cancel()
                }
                .onDisappear { pageRequest?.cancel() }
                .defaultFocus($focused, returnFocus, priority: returnFocus == nil ? .automatic : .userInitiated)
                .disabled(!active || detail != nil)
                .accessibilityHidden(detail != nil)
                .searchable(text: $model.query, prompt: Text(L("Movies, TV shows, music")))
            }
        }
        .padding(.top, Theme.Spacing.searchChromeClearance)
        .environment(\.musicArtworkActive, active && musicPath.isEmpty)
        // Details cover the whole screen above the system search field and keyboard.
        .opacity(musicPath.isEmpty && !detailCovers ? 1 : 0)
        .disabled(!musicPath.isEmpty)
        .accessibilityHidden(!musicPath.isEmpty)

        if let detail {
            TitleDetailsPager(selection: detail, language: language, fixtures: fixtures,
                              openSources: openSources, prepareClose: { title in
                detailCovers = false
                let target = cardID(detailLane, title)
                returnFocus = target
                if frames[target] == nil {
                    scrollProxy?.scrollTo(target, anchor: nil)
                    try? await Task.sleep(for: .milliseconds(100))
                }
                return frames[target]
            }, onClose: { title in
                let target = cardID(detailLane, title)
                let original = cardID(detailLane, detail.items[detail.startIndex])
                let destination = detail.items.contains(where: { $0.id == title.id }) ? target : original
                returnFocus = destination
                self.detail = nil
                focused = destination
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(100))
                    guard self.detail == nil, active else { return }
                    focused = destination
                    returnFocus = nil
                }
            }, currentFrames: { title in
                rowFrames(lane: detailLane, titles: detail.items, title: title)
            })
            .ignoresSafeArea()
        }

        if let item = musicPath.last {
            MusicDestinationView(item: item, profileID: profileID,
                                 client: YTMusicClient(language: language), select: selectMusic,
                                 showPlayer: openPlayer,
                                 initialCollection: MusicCatalog.isCatalog(item) && item.kind == .artist ? nil : model.musicCollection(item),
                                 initialArtistAlbums: model.artistAlbums(item), initialArtistTracks: model.artistTracks(item))
                .id(item.id)
        }
        }
        .onExitCommand(perform: active && detail == nil ? back : nil)
        .onChange(of: detail == nil, initial: true) { _, closed in
            model.detailOpen = !closed
            if closed { detailCovers = false; return }
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(450))
                if detail != nil { detailCovers = true }
            }
        }
        .task(id: Request(key: key, active: active && musicPath.isEmpty, retry: model.retry)) {
            guard active, musicPath.isEmpty else { return }
            model.refreshRecents(profileID)
            await model.search(key, fixtures: fixtures, profileID: profileID)
        }
        .task(id: "\(language.rawValue):\(active):\(model.retry)") {
            guard active else { return }
            await model.loadTrends(language: language, fixtures: fixtures)
        }
        .task(id: availabilityKey) {
            await model.availability.configure(kinopub: kinopub, fixtures: fixtures)
        }
        .task(id: "\(model.results.best?.id ?? ""):\(language.rawValue):\(active):\(model.trimmed)") {
            guard active, !fixtures, let title = model.results.best else { return }
            let value = try? await TMDBClient(language: language).details(title)
            guard !Task.isCancelled else { return }
            bestDetails = value
        }
    }

    private func selectMusic(_ item: MusicItem) {
        if item.kind == .song || item.kind == .video {
            openMusic(item)
        } else if item.destination != nil {
            if musicPath.isEmpty { musicOrigin = focused ?? model.lastFocus }
            musicPath.append(item)
        }
    }

    private func back() {
        if !musicPath.isEmpty {
            musicPath.removeLast()
            if musicPath.isEmpty, let origin = musicOrigin {
                returnFocus = origin
                Task { @MainActor in
                    await Task.yield()
                    guard musicPath.isEmpty else { return }
                    focused = origin
                    returnFocus = nil
                    musicOrigin = nil
                }
            }
            return
        }
        if focused != nil, !model.trimmed.isEmpty, !keyboardBackRequested {
            keyboardBackRequested = true
            focused = nil
            model.lastFocus = nil
            keyboardRequest += 1
        } else {
            keyboardBackRequested = false
            openNavigation()
        }
    }

    private var segments: some View {
        HStack(spacing: 18) {
            ForEach(SearchScope.visible, id: \.self) { scope in
                let selected = model.scope == scope
                let id = "scope." + scope.rawValue
                Button {
                    model.scope = scope
                } label: {
                    Text(scope.title)
                        .font(.callout.weight(selected ? .semibold : .regular))
                        .padding(.horizontal, 34)
                        .frame(height: 60)
                        .foregroundStyle(Color.primary)
                        .glassEffect(.regular, in: .capsule)
                        .contentShape(.hoverEffect, Capsule())
                }
                .buttonStyle(.borderless)
                .focused($focused, equals: id)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("search." + id)
            }
        }
        .focusSection()
    }

    @ViewBuilder private var emptyContent: some View {
        if !model.recent.isEmpty {
            heading("Recent searches")
            ScrollView(.horizontal) {
                LazyHStack(spacing: 18) {
                    ForEach(model.recent, id: \.self) { query in
                        Button {
                            model.query = query
                            model.scope = .all
                        } label: {
                            Text(query).font(.callout)
                                .padding(.horizontal, 28).frame(height: 60)
                                .glassEffect(.regular, in: .capsule)
                        }
                        .buttonStyle(.borderless)
                        .focused($focused, equals: "recent|" + query)
                        .contextMenu {
                            Button(L("Remove"), role: .destructive) {
                                RecentSearches(profileID: profileID).remove(query)
                                model.refreshRecents(profileID)
                            }
                            Button(L("Clear all"), role: .destructive) {
                                RecentSearches(profileID: profileID).clear()
                                model.refreshRecents(profileID)
                            }
                        }
                    }
                }
                .padding(.vertical, 16)
            }
            .scrollClipDisabled()
        }
        if !model.trends.isEmpty {
            row("Trending today", lane: "trending", titles: model.trends)
        } else if model.trendFailed {
            errorContent
        } else {
            heading("Trending today")
            placeholders
        }
    }

    private var renderedScope: SearchScope { model.displayed?.scope ?? model.scope }
    private var gridTitles: [Title] {
        renderedScope == .movies ? model.results.movies : model.results.shows
    }

    @ViewBuilder private var resultContent: some View {
        if model.failed {
            errorContent
        }
        if model.results.isEmpty {
            if model.loading || model.displayed != key && !model.failed {
                if model.scope == .all {
                    heading("Best match")
                    RoundedRectangle(cornerRadius: 20)
                        .fill(Theme.posterPlaceholder)
                        .frame(width: 820, height: 370)
                        .accessibilityHidden(true)
                    heading("Movies")
                }
                placeholders
            } else if !model.failed && model.results.musicUnavailable {
                errorContent
            } else if !model.failed {
                VStack(alignment: .leading, spacing: 12) {
                    Text(L("Nothing found for “%@”", model.trimmed)).font(.title2.bold())
                    Text(L("Check the spelling or try the original title.")).font(.callout).foregroundStyle(.secondary)
                }
                .padding(.vertical, 50)
            }
        } else if renderedScope == .all {
            if model.results.music.contains(where: { $0.kind == .artist && MusicCatalogMatch.normalize($0.title) == MusicCatalogMatch.normalize(model.trimmed) }) {
                musicResults
            }
            if let best = model.results.best {
                heading("Best match")
                bestCard(bestDetails?.id == best.id ? (bestDetails ?? best) : best)
            }
            if !model.results.movies.isEmpty {
                row("Movies", lane: "movies", titles: Array(model.results.movies.prefix(20)))
            }
            if !model.results.shows.isEmpty {
                row("TV Shows", lane: "shows", titles: Array(model.results.shows.prefix(20)))
            }
            if !model.results.music.contains(where: { $0.kind == .artist && MusicCatalogMatch.normalize($0.title) == MusicCatalogMatch.normalize(model.trimmed) }) {
                musicResults
            }
        } else if renderedScope == .music {
            musicResults
        } else {
            LazyVGrid(columns: columns, alignment: .leading, spacing: 50) {
                ForEach(gridTitles) { title in
                    poster(title, lane: "grid", titles: gridTitles)
                }
            }
            .padding(.vertical, 30)
            if model.paging {
                placeholders
            }
        }
    }

    @ViewBuilder private var musicResults: some View {
        musicRow("Artists", lane: "music-artists", items: model.results.music.filter { $0.kind == .artist })
        musicRow("Albums", lane: "music-albums", items: model.results.music.filter { $0.kind == .album || $0.kind == .single })
        songGrid(model.results.music.filter { $0.kind == .song || $0.kind == .video })
        musicRow("Playlists", lane: "music-playlists", items: model.results.music.filter { $0.kind == .playlist })
        if model.results.musicUnavailable {
            Text(L("Unable to load music")).foregroundStyle(.secondary)
            Button(L("Try again")) { model.retry += 1 }.buttonStyle(.borderless)
        }
    }

    /// Board 4: songs as a three-column list, not cover cards.
    @ViewBuilder private func songGrid(_ items: [MusicItem]) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: Theme.Spacing.shelfHeader) {
                heading("Songs")
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 56, alignment: .leading), count: 3),
                          alignment: .leading, spacing: 16) {
                    ForEach(items.prefix(12)) { item in
                        MusicSongGridRow(item: item, showsArtist: true) {
                            model.remember(profileID)
                            selectMusic(item)
                        }
                        .focused($focused, equals: "music-songs|" + item.id)
                    }
                }
                .padding(.vertical, 16)
                .focusSection()
            }
        }
    }

    @ViewBuilder private func musicRow(_ title: String, lane: String, items: [MusicItem]) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: Theme.Spacing.shelfHeader) {
                heading(title)
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: 40) {
                        ForEach(items) { item in
                            MusicCard(item: item) {
                                model.remember(profileID)
                                selectMusic(item)
                            }
                            .withTrackLinks(language: language, open: selectMusic)
                            .fixedCatalogCaption()
                            .artistShelfSize(width: item.kind == .artist ? 210 : 260, widescreen: false)
                            .withExternalFocus($focused, key: lane + "|" + item.id)
                        }
                    }.padding(.vertical, 30)
                }
                .scrollPosition(Binding(get: { model.rowPositions[lane] ?? ScrollPosition() },
                                        set: { model.rowPositions[lane] = $0 }))
                .scrollClipDisabled()
                .scrollIndicators(.hidden)
                .focusSection()
            }
        }
    }

    private var errorContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L("Search unavailable")).font(.title3)
            Button(L("Try again")) { model.retry += 1 }
                .focused($focused, equals: "retry")
        }
    }

    private var placeholders: some View {
        HStack(spacing: 40) {
            ForEach(0..<6) { _ in
                RoundedRectangle(cornerRadius: 16)
                    .fill(Theme.posterPlaceholder)
                    .frame(width: 260, height: 390)
            }
        }
        .padding(.vertical, 30)
        .accessibilityHidden(true)
    }

    private func heading(_ title: String) -> some View {
        Text(L(title)).font(Theme.Typography.shelfTitle)
            .accessibilityAddTraits(.isHeader)
    }

    private func row(_ title: String, lane: String, titles: [Title]) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.shelfHeader) {
            heading(title)
            ScrollView(.horizontal) {
                LazyHStack(spacing: 40) {
                    ForEach(titles) { item in
                        poster(item, lane: lane, titles: titles)
                    }
                }
                .scrollTargetLayout()
                .padding(.vertical, 30)
            }
            .scrollPosition(Binding(get: { model.rowPositions[lane] ?? ScrollPosition() },
                                    set: { model.rowPositions[lane] = $0 }))
            .scrollClipDisabled()
            .scrollIndicators(.hidden)
        }
        .onScrollVisibilityChange(threshold: 0.05) { visible in
            if visible { visibleRows.insert(lane) } else { visibleRows.remove(lane) }
        }
        .onDisappear { visibleRows.remove(lane) }
    }

    private func cardID(_ lane: String, _ title: Title) -> String { lane + "|" + title.id }

    private func poster(_ title: Title, lane: String, titles: [Title]) -> some View {
        let id = cardID(lane, title)
        return PosterCard(title: title) { select(title, lane: lane, titles: titles) }
            .overlay(alignment: .topLeading) {
                SearchSourceBadges(title: title, service: model.availability, active: active && !fixtures && detail == nil && (lane == "grid" || visibleRows.contains(lane)),
                                   revision: availabilityKey)
                    .padding(12)
                    .allowsHitTesting(false)
            }
            .id(id)
            .focused($focused, equals: id)
            .accessibilityIdentifier("search.poster." + id)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frames[id] = $0 }
    }

    private func bestCard(_ title: Title) -> some View {
        let id = cardID("best", title)
        return Button {
            select(title, lane: "best", titles: [title])
        } label: {
            ZStack(alignment: .bottomLeading) {
                RemoteImage(url: title.backdropURL?.tmdbImage(size: "w1280")) {
                    Rectangle().fill(Theme.posterPlaceholder)
                }
                LinearGradient(colors: [.clear, Theme.heroBottomShade], startPoint: .center, endPoint: .bottom)
                VStack(alignment: .leading, spacing: 14) {
                    TitleLogoArtwork(title: title, font: Theme.Typography.logoFallbackCard)
                        .frame(width: 360, height: 95)
                    Text(metadata(title)).font(Theme.Typography.heroMeta)
                    SearchSourceBadges(title: title, service: model.availability, active: active && !fixtures && detail == nil,
                                       revision: availabilityKey, expanded: true)
                }
                .padding(32)
                .foregroundStyle(Theme.heroText)
            }
            .frame(width: 820, height: 370)
            .clipShape(.rect(cornerRadius: 20))
        }
        .buttonStyle(.borderless)
        .id(id)
        .focused($focused, equals: id)
        .accessibilityIdentifier("search.best")
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frames[id] = $0 }
    }

    private func metadata(_ title: Title) -> String {
        var parts = [L(title.kind == .movie ? "Movie" : "TV Show")]
        if let year = title.year { parts.append(String(year)) }
        if let duration = title.runtime { parts.append(L("%ld min", duration)) }
        if let seasons = title.seasons { parts.append("\(seasons) " + L("Seasons")) }
        if title.voteAverage > 0 { parts.append(String(format: "%.1f", title.voteAverage)) }
        return parts.joined(separator: " · ")
    }

    private func rowFrames(lane: String, titles: [Title], title: Title) -> [String: CGRect] {
        let source: [Title]
        if lane == "grid", let index = titles.firstIndex(where: { $0.id == title.id }) {
            source = Array(titles[DetailsGridRow.indices(selectedIndex: index, count: titles.count, columns: 6)])
        } else { source = titles }
        return Dictionary(uniqueKeysWithValues: source.compactMap { item in
            frames[cardID(lane, item)].map { (item.id, $0) }
        })
    }

    private func select(_ title: Title, lane: String, titles: [Title]) {
        guard detail == nil, let index = titles.firstIndex(where: { $0.id == title.id }) else { return }
        if !model.trimmed.isEmpty { model.remember(profileID) }
        detailLane = lane
        detail = DetailsSelection(items: titles, startIndex: index, sourceFrame: frames[cardID(lane, title)] ?? .zero,
                                  frames: rowFrames(lane: lane, titles: titles, title: title), shelf: nil, isGrid: lane == "grid")
    }
}

private struct SearchSourceBadges: View {
    let title: Title
    let service: AvailabilityService
    let active: Bool
    let revision: String
    var expanded = false
    @State private var visible = false
    @State private var sources: Set<WatchSource> = []

    var body: some View {
        HStack(spacing: 5) {
            ForEach(WatchSource.allCases.filter { sources.contains($0) }, id: \.self) {
                SourceBadge(source: $0, expanded: expanded)
            }
        }
        .frame(minWidth: 1, minHeight: 32, alignment: .leading)
        .onScrollVisibilityChange(threshold: 0.1) { visible = $0 }
        .task(id: "\(title.id):\(visible):\(active):\(revision)") {
            guard active, visible else { return }
            sources = []
            let result = await service.sources(for: title)
            guard !Task.isCancelled else { return }
            sources = result
        }
    }
}

/// tvOS exposes .searchable but not .searchFocused. Request focus on its
/// system search bar through UIKit; do not create or replace the keyboard.
private struct SearchKeyboardFocus: UIViewRepresentable {
    let request: Int
    func makeUIView(context: Context) -> UIView { UIView(frame: .zero) }
    func updateUIView(_ uiView: UIView, context: Context) {
        guard request > 0, context.coordinator.last != request else { return }
        context.coordinator.last = request
        DispatchQueue.main.async {
            guard let window = uiView.window, let bar = Self.searchBar(in: window),
                  let system = UIFocusSystem.focusSystem(for: bar) else { return }
            system.requestFocusUpdate(to: bar)
            system.updateFocusIfNeeded()
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator() }
    final class Coordinator { var last = 0 }

    private static func searchBar(in view: UIView) -> UISearchBar? {
        guard !view.isHidden, view.alpha > 0.01 else { return nil }
        if let bar = view as? UISearchBar { return bar }
        for child in view.subviews.reversed() {
            if let result = searchBar(in: child) { return result }
        }
        return nil
    }
}
