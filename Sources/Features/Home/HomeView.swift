import SwiftUI
import OSLog
import UIKit

struct HomeView: View {
    let profileID: UUID
    let language: AppLanguage
    let active: Bool
    let previewsEnabled: Bool
    let preferredFocus: HomeFocus
    private let fixtures = ProcessInfo.processInfo.arguments.contains("-UITestFixtures")
    private let shelfOverlap: CGFloat = Theme.Spacing.heroShelfOverlap

    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    private var reduceMotion: Bool { systemReduceMotion || (fixtures && ProcessInfo.processInfo.arguments.contains("-UITestReduceMotion")) }
    @FocusState.Binding var focus: HomeFocus?
    let openNavigation: () -> Void
    var focusRelay = HomeFocusRelay()
    var openSources: (SettingsView.Row) -> Void = { _ in }
    var topShelfLink: TopShelfLink? = nil
    var onTopShelfLinkHandled: () -> Void = {}
    @Environment(Kinopub.self) private var kinopub
    @AppStorage(TorrentPreferences.onlyWatchableKey) private var onlyWatchable = true
    @AppStorage(ServerCredentials.revisionKey) private var availabilityRevision = 0
    @AppStorage("cine.kinopub.enabled") private var availabilityKinoEnabled = true
    @State private var heroMoving = false
    @State private var rawHero: [Title] = []
    @State private var rawRows: [String: [Title]] = [:]
    @State private var exhaustedRows: Set<String> = []
    private final class AvailabilityBookkeeping {
        var results: [String: Playability] = [:]
        var checked: [String: Date] = [:]
        var signature = ""
        var retryShelfAfter: [String: Date] = [:]
    }
    @State private var availability = AvailabilityBookkeeping()
    @State private var hero: [Title] = []
    @State private var feedLayout = FeedLayout()
    /// The user's shelves (Settings › Home Shelves), in their order.
    @AppStorage(HomeShelfPreferences.revisionKey) private var shelfRevision = 0
    private var shelves: [HomeShelf] { HomeShelfPreferences.shelves(profileID, revision: shelfRevision) }
    @State private var rows: [String: [Title]] = [:]
    @State private var pages: [String: Int] = [:]
    @State private var loadingRows: Set<String> = []
    @State private var finishedRows: Set<String> = []
    @State private var shelfHeaders = ShelfHeaders()
    @State private var feedFocused = false
    @State private var heroFocused = false
    @State private var rankedFocusedKey: String?
    @State private var heroOffscreen = false
    @State private var lastHeroFocus: HomeFocus?
    @State private var firstDetails: [String: Title] = [:]
    @State private var focusedRow: String?
    @State private var perfHorizontalShelf: String?
    @State private var page: String?
    @State private var detail: DetailsSelection?
    @State private var detailFrames = DetailsFrames()
    @State private var headerUpdate = HeaderUpdate()
    @State private var detailBackdrop = false
    @State private var returnFocus: HomeFocus?
    @State private var returningToHero = false
    @State private var gridShelf: HomeShelf?
    @State private var trailer: TrailerSelection?
    @State private var loadedKey = ""
    @State private var unavailable = false
    @State private var retry = 0
    @Environment(\.scenePhase) private var scenePhase
    @State private var lastShelfRefresh: [String: Date] = [:]
    @State private var lastHeroRefresh: Date?
    @State private var pendingRows: [String: RefreshedShelf] = [:]
    @State private var pendingHero: [Title]?
    @State private var refreshRunning = false
    @State private var atFeedTop = true

    private struct RefreshedShelf {
        let titles: [Title]
        let pages: Int
        let finished: Bool
    }

    private var canApplyCatalog: Bool {
        active && previewsEnabled && scenePhase == .active && !feedFocused &&
            !returningToHero && detail == nil && gridShelf == nil && trailer == nil &&
            heroFocused && atFeedTop
    }

    private struct TrailerSelection: Identifiable {
        let id = UUID()
        let url: URL
    }

    private var sources: [HeroSource] { HeroSource.selected(profileID) }
    private var loadKey: String { language.rawValue + sources.map(\.rawValue).joined(separator: ",") }
    private var taskKey: String { "\(active):\(loadKey):\(retry)" }

    private var filteringAvailability: Bool {
        _ = availabilityRevision
        return onlyWatchable && !fixtures &&
            ((availabilityKinoEnabled && (kinopub.connected || kinopub.settingsStatus == .unreachable)) ||
             [ServerKind.jellyfin, .plex, .torrserver].contains { ServerCredentials(kind: $0).hasConfirmedConnection })
    }

    private var availabilitySignature: String {
        _ = availabilityRevision
        _ = availabilityKinoEnabled
        return AvailabilityService.signature(language: language, kinoConnected: kinopub.connected)
    }

    private var availabilityRunning: Bool {
        active && previewsEnabled && scenePhase == .active && detail == nil && gridShelf == nil && trailer == nil
    }

    private var availabilityTaskKey: String {
        "\(loadKey):\(availabilitySignature):\(filteringAvailability):\(availabilityRunning)"
    }

    var body: some View {
        let _ = CineRenderTrace.log("HomeView")
        #if DEBUG
        let _ = PerfProbe.enabled ? Self._printChanges() : ()
        #endif
        // Re-registered on every evaluation, so the handler sees current inputs.
        let _ = focusRelay.handler = { old, new in handleFocusChange(old, new) }
        ZStack {
        GeometryReader { geometry in
            ScrollViewReader { reader in
                ScrollView(.vertical) {
                    if hero.isEmpty && unavailable {
                        VStack(spacing: 24) {
                            Image(systemName: "wifi.exclamationmark")
                                .font(.largeTitle)
                            Text(L("Couldn't load the catalog")).font(.title2.bold())
                            Text(L("Check the connection and try again"))
                                .font(.body).foregroundStyle(.secondary)
                            Button(L("Try Again")) { retry += 1 }
                                .buttonStyle(.glassProminent)
                                .focused($focus, equals: .retry)
                                .accessibilityIdentifier("catalog.retry")
                        }
                        .padding(48)
                        .glassEffect(.regular, in: .rect(cornerRadius: 32, style: .continuous))
                        .frame(width: geometry.size.width, height: geometry.size.height)
                    } else {
                        VStack(alignment: .leading, spacing: 0) {
                            heroView(size: geometry.size)
                                .padding(.bottom, -shelfOverlap)
                                .id("home.hero.top")
                            if !hero.isEmpty || !rawHero.isEmpty { catalogFeed(viewportHeight: geometry.size.height) }
                        }
                        .coordinateSpace(.named(FeedLayout.space))
                    }
                }
                .defaultFocus($focus, returnFocus ?? (unavailable && hero.isEmpty ? .retry : preferredFocus), priority: returnFocus == nil ? .automatic : .userInitiated)
                .scrollTargetBehavior(RevealHeroScrollTarget(fold: geometry.size.height - shelfOverlap, layout: feedLayout))
                .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y } action: { _, y in
                    feedLayout.offset = y
                    let atTop = y <= 8
                    if atFeedTop != atTop { atFeedTop = atTop }
                    let offscreen = y >= geometry.size.height
                    if heroOffscreen != offscreen { heroOffscreen = offscreen }
                }
                .scrollIndicators(.hidden)
                .scrollClipDisabled()
                .onExitCommand(perform: active && previewsEnabled && detail == nil && trailer == nil && gridShelf == nil ? {
                    handleBack(reader)
                } : nil)
                // Focus moves arrive from RootView (the FocusState owner) through
                // the relay: HomeView is not rebuilt on every swipe (measured on
                // Office: `.onChange(of: focus)` here rebuilt it ~3 times per swipe),
                // and a FocusState.Binding alone does not notify this view.
                .task { await FocusTrace.run { String(describing: focus) } }
                .task { PerfProbe.shared.start() }
                .onReceive(PerfProbe.steps) { note in perfStep(note.userInfo?["step"] as? PerfProbe.Step) }
            }
        }
        .ignoresSafeArea()
        .task(id: taskKey) {
            guard active else { return }
            await load()
        }
        .task(id: "\(taskKey):\(scenePhase == .active):\(loadedKey)") {
            guard active, scenePhase == .active, !fixtures, !loadedKey.isEmpty else { return }
            while !Task.isCancelled {
                await refreshCatalogIfDue()
                try? await Task.sleep(for: .seconds(60))
            }
        }
        .task(id: availabilityTaskKey) {
            await runAvailability()
        }
        .onChange(of: page) { _, _ in
            if availabilityRunning { reconcileHeroAvailability() }
        }
        .onChange(of: canApplyCatalog) { _, ready in
            if ready { applyPendingShelves() }
        }
        .onChange(of: active) { _, value in
            if !value && returningToHero {
                returningToHero = false
                feedLayout.returnOffset = nil
                returnFocus = nil
            }
        }
        .coordinateSpace(name: "details.home")
        .opacity(detailBackdrop || gridShelf != nil ? 0 : 1)
        .disabled(detail != nil || gridShelf != nil)
        .accessibilityHidden(detail != nil || gridShelf != nil)
            if let detail {
                TitleDetailsPager(selection: detail, language: language, fixtures: fixtures,
                    openSources: openSources,
                    prepareClose: { title in
                        defer { withAnimation(DetailsMotion.row(reduceMotion)) { detailBackdrop = false } }
                        guard let shelf = detail.shelf else {
                            if hero.contains(where: { $0.id == title.id }) { page = title.id; return UIScreen.main.bounds }
                            return nil
                        }
                        let key = shelf + "|" + title.id
                        guard rows[shelf]?.contains(where: { $0.id == title.id }) == true else { return nil }
                        var transaction = Transaction()
                        transaction.disablesAnimations = true
                        withTransaction(transaction) {
                            // Prime the header while the feed is still hidden. A focus
                            // round trip must not replace enriched data with a raw record.
                            focusedRow = shelf
                            shelfHeaders.model(shelf).title = shelfHeaderTitle(title, shelf: shelf)
                            // Scroll only when the card is off screen, and only by the
                            // minimum (to the nearest edge). Centering it made the whole
                            // row drift when the focus engine took over after closing.
                            let screen = UIScreen.main.bounds.insetBy(dx: Theme.Spacing.screenH, dy: 0)
                            if let frame = detailFrames.frame(for: key), frame.minX >= screen.minX - 1, frame.maxX <= screen.maxX + 1 {
                                // Already visible: nothing moves.
                            } else {
                                let right = (detailFrames.frame(for: key)?.midX ?? screen.maxX) > screen.midX
                                detailFrames.scrollers[shelf]?(key, right ? .trailing : .leading)
                            }
                        }
                        try? await Task.sleep(for: .milliseconds(90))
                        return detailFrames.frame(for: key)
                    },
                    onClose: { title in
                        var transaction = Transaction()
                        transaction.disablesAnimations = true
                        if let shelf = detail.shelf, rows[shelf]?.contains(where: { $0.id == title.id }) == true {
                            // The feed's default focus is this card BEFORE it becomes focusable,
                            // so the focus engine never lands elsewhere first and scrolls the row.
                            returnFocus = HomeFocus.poster(shelf + "|" + title.id)
                        }
                        withTransaction(transaction) { self.detail = nil; detailBackdrop = false }
                        if let shelf = detail.shelf, rows[shelf]?.contains(where: { $0.id == title.id }) == true {
                            let destination = HomeFocus.poster(shelf + "|" + title.id)
                            withTransaction(transaction) { focus = destination }
                            Task { @MainActor in
                                // The underlying controls become focusable only after the overlay is removed.
                                try? await Task.sleep(for: .milliseconds(100))
                                guard self.detail == nil else { return }
                                var transaction = Transaction()
                                transaction.disablesAnimations = true
                                withTransaction(transaction) { focus = destination }
                                try? await Task.sleep(for: .milliseconds(150))
                                feedLayout.returnOffset = nil
                                returnFocus = nil
                            }
                        } else {
                            feedLayout.returnOffset = nil
                            if hero.contains(where: { $0.id == title.id }) { page = title.id }
                            restoreFocus()
                        }
                    },
                    currentFrames: { _ in
                        guard let shelf = detail.shelf else { return [:] }
                        return Dictionary(uniqueKeysWithValues: (rows[shelf] ?? []).compactMap { item in
                            detailFrames.frame(for: shelf + "|" + item.id).map { (item.id, $0) }
                        })
                    },
                    loadMore: {
                        guard let shelf = shelves.first(where: { $0.id == detail.shelf }) else { return [] }
                        await loadShelf(shelf, nextPage: true)
                        return rows[shelf.id] ?? []
                    })
                .onAppear {
                    if detail.shelf != nil { feedLayout.returnOffset = feedLayout.offset }
                    withAnimation(DetailsMotion.row(reduceMotion)) { detailBackdrop = true }
                }
            }
        }
        .fullScreenCover(item: $gridShelf) { shelf in
            ShelfGridView(shelf: shelf, language: language, fixtures: fixtures,
                          initial: rows[shelf.id] ?? [], loadedPages: pages[shelf.id] ?? 0, openSources: { row in gridShelf = nil; openSources(row) })
        }
        .onChange(of: gridShelf?.id) { _, value in if value == nil, let row = focusedRow { focus = .poster(row + "|all") } }
        .fullScreenCover(item: $trailer) { selected in TrailerPlayer(url: selected.url).ignoresSafeArea() }
        .onChange(of: trailer?.id) { _, value in if value == nil { restoreFocus() } }
        .task(id: active ? topShelfLink : nil) {
            guard active, let link = topShelfLink else { return }
            let candidate = Title(tmdbID: link.tmdbID, kind: link.kind, name: "", originalName: nil,
                                  overview: "", year: nil, voteAverage: 0)
            let title = try? await TMDBClient(language: language).details(candidate)
            guard !Task.isCancelled else { return }
            if let title, !title.name.isEmpty {
                gridShelf = nil
                trailer = nil
                detail = DetailsSelection(items: [title], startIndex: 0,
                                          sourceFrame: UIScreen.main.bounds, frames: [:], shelf: nil)
            }
            onTopShelfLinkHandled()
        }
    }

    private func handleFocusChange(_ old: HomeFocus?, _ new: HomeFocus?) {
    FocusTrace.change(old, new, row: focusedRow)
    if let new {
        let hero = new.inHero ? new : nil
        if lastHeroFocus != hero { lastHeroFocus = hero }
    }
    let inHero = new?.inHero == true
    if heroFocused != inHero { heroFocused = inHero }
    guard active && previewsEnabled && detail == nil else { return }
    shelfHeaders.enrichment?.cancel()
    shelfHeaders.stopLogoPrefetch()
    let inFeed: Bool
    if case .poster = new { inFeed = true }
    else { inFeed = new == nil && focusedRow != nil }
    if feedFocused != inFeed { feedFocused = inFeed }
    if inHero && focusedRow != nil {
        focusedRow = nil
        reconcileAvailability()
    }
    let rankedKey: String?
    if case .poster(let key) = new, key.hasPrefix("top10|") { rankedKey = key }
    else { rankedKey = nil }
    if rankedFocusedKey != rankedKey { rankedFocusedKey = rankedKey }
    guard case .poster(let key) = new,
          let row = shelves.first(where: { key.hasPrefix($0.id + "|") }),
          let items = rows[row.id], !items.isEmpty else { return }
    let index = items.firstIndex(where: { focusKey(row, $0) == key })
    let previousRow = focusedRow
    if previousRow != row.id {
        focusedRow = row.id
        reconcileAvailability()
    }
    if let index, !row.ranked {
        let selected = items[index]
        let model = shelfHeaders.model(row.id)
        if model.title?.id != selected.id {
            // A moment after the move, not inside it: the header update cost
            // ~6 ms in the frame that starts the focus animation, and a fast
            // swipe skips the cards it passes over.
            let title = shelfHeaderTitle(selected, shelf: row.id)
            headerUpdate.task?.cancel()
            headerUpdate.task = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(90))
                guard !Task.isCancelled, model.title?.id != title.id else { return }
                model.title = title
            }
        }
    }
    if let index, row.style == .landscape, !fixtures {
        shelfHeaders.prefetchLogos(items, around: index, language: language)
    }
    shelfHeaders.enrichment = Task { await updateFocusedTitle() }
    if let index, index >= items.count - 10 {
        Task { await loadShelf(row, nextPage: true) }
    }
    }

    private func heroView(size: CGSize) -> some View {
        let isActive = active && previewsEnabled && detail == nil && trailer == nil && gridShelf == nil
        return HeroCarousel(titles: hero, width: size.width, height: size.height,
            active: isActive, language: language, fixtures: fixtures, inFeed: feedFocused,
            artworkOffscreen: heroOffscreen && !returningToHero && !heroFocused, heroFocusValue: lastHeroFocus, page: $page, focus: $focus,
            refreshPending: pendingHero != nil && canApplyCatalog, applyRefresh: { applyPendingHero() },
            onTransition: { moving in
                heroMoving = moving
                if !moving { reconcileHeroAvailability() }
            },
            openDetails: { title in
                guard let index = hero.firstIndex(where: { $0.id == title.id }) else { return }
                detail = DetailsSelection(items: hero, startIndex: index, sourceFrame: UIScreen.main.bounds, frames: [:], shelf: nil)
            }, openSources: { openSources(.findServers) }, openTrailer: { trailer = TrailerSelection(url: $0) })
    }

    private func perfStep(_ step: PerfProbe.Step?) {
        let loaded = shelves.filter { !(rows[$0.id] ?? []).isEmpty }
        switch step {
        case .focusShelf(let i):
            if loaded.indices.contains(i), let first = rows[loaded[i].id]?.first { focus = .poster(focusKey(loaded[i], first)) }
        case .homeHorizontalSetup:
            guard PerfProbe.homeHorizontal else { return }
            Task { @MainActor in
                guard let shelf = shelves.first(where: { $0.style == .poster && !$0.ranked && !(rows[$0.id] ?? []).isEmpty }) else {
                    PerfProbe.shared.homeHorizontalReady(row: "none", count: 0)
                    return
                }
                for _ in 0..<5 {
                    if (rows[shelf.id]?.count ?? 0) >= 21 || finishedRows.contains(shelf.id) { break }
                    await loadShelf(shelf, nextPage: true)
                    try? await Task.sleep(for: .milliseconds(150))
                }
                let items = rows[shelf.id] ?? []
                perfHorizontalShelf = shelf.id
                if let first = items.first { focus = .poster(focusKey(shelf, first)) }
                PerfProbe.shared.homeHorizontalReady(row: shelf.id, count: items.count)
            }
        case .homeRowSetup(let n):
            guard PerfProbe.rowsAutopilot else { return }
            let candidates = loaded.filter { !$0.ranked }
            guard candidates.indices.contains(n), let items = rows[candidates[n].id], let first = items.first else {
                PerfProbe.shared.homeRowReady(row: "none", count: 0)
                return
            }
            perfHorizontalShelf = candidates[n].id
            focus = .poster(focusKey(candidates[n], first))
            PerfProbe.shared.homeRowReady(row: candidates[n].id, count: items.count)
        case .homeHorizontalRight(let index):
            guard PerfProbe.homeHorizontal || PerfProbe.rowsAutopilot, let id = perfHorizontalShelf,
                  let shelf = shelves.first(where: { $0.id == id }), let items = rows[id],
                  items.indices.contains(index) else { return }
            let key = focusKey(shelf, items[index])
            focus = .poster(key)
            withAnimation(.easeInOut(duration: 0.22)) {
                detailFrames.scrollers[id]?(key, .center)
            }
        case .focusRight(let n):
            if let id = focusedRow, let shelf = shelves.first(where: { $0.id == id }), let items = rows[id] {
                focus = items.indices.contains(n) ? .poster(focusKey(shelf, items[n])) : .poster(id + "|all")
                print("PERF step right n=\(n) items=\(items.count) loaded=\(pages[id] ?? 0) finished=\(finishedRows.contains(id))")
            }
        default: break
        }
    }

    private func handleBack(_ reader: ScrollViewProxy) {
        guard !returningToHero else { return }
        let inShelf: Bool
        if case .poster = focus { inShelf = true }
        else { inShelf = focus == nil && focusedRow != nil }

        guard !hero.isEmpty, HomeBackAction.shouldReturnToHero(offset: feedLayout.offset, shelfFocused: inShelf) else {
            openNavigation()
            return
        }

        // Lock the focus engine's target at the top while the scroll animation
        // runs, so it cannot snap back to the previously focused shelf.
        returningToHero = true
        feedLayout.returnOffset = 0
        returnFocus = .play
        withAnimation(DetailsMotion.row(reduceMotion), completionCriteria: .removed) {
            focusedRow = nil
            focus = .play
            reader.scrollTo("home.hero.top", anchor: .top)
        } completion: {
            Task { @MainActor in
                guard returningToHero else { return }
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) {
                    focus = .play
                    if feedLayout.offset > 8 { reader.scrollTo("home.hero.top", anchor: .top) }
                }
                // Restore ordinary scrolling only after the focus engine has
                // accepted the hero as its destination.
                try? await Task.sleep(for: .milliseconds(120))
                guard returningToHero else { return }
                feedLayout.returnOffset = nil
                returnFocus = nil
                returningToHero = false
            }
        }
    }

    private func restoreFocus() {
        if page != nil { focus = .play }
    }
    private func focusKey(_ row: HomeShelf, _ title: Title) -> String {
        row.id + "|" + title.id
    }

    // Keep an eager focus neighborhood, not an eager catalog. The tvOS focus
    // engine can see the previous/next two rows immediately. Distant rows keep
    // their measured footprint but release their buttons, images and tasks.
    private func catalogFeed(viewportHeight: CGFloat) -> some View {
        let visibleShelves = shelves.filter { !(rows[$0.id] ?? []).isEmpty || !finishedRows.contains($0.id) }
        let center = visibleShelves.firstIndex { $0.id == focusedRow } ?? 0
        return VStack(alignment: .leading, spacing: Theme.Spacing.betweenShelves) {
            ForEach(Array(visibleShelves.enumerated()), id: \.element.id) { index, shelf in
                Group {
                    if abs(index - center) <= 2 {
                        if let items = rows[shelf.id], !items.isEmpty {
                            section(shelf, items: items)
                        } else {
                            ShelfSkeleton(shelf: shelf, reduceMotion: reduceMotion)
                        }
                    } else {
                        Color.clear
                            .frame(width: UIScreen.main.bounds.width,
                                   height: feedLayout.rowHeights[shelf.id] ?? estimatedShelfHeight(shelf))
                            .accessibilityHidden(true)
                    }
                }
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(FeedLayout.space)) } action: {
                    feedLayout.shelves[shelf.id] = $0
                    feedLayout.tops[shelf.id] = Theme.Spacing.screenH
                    if abs(index - center) <= 2, rows[shelf.id]?.isEmpty == false {
                        feedLayout.rowHeights[shelf.id] = $0.height
                    }
                }
                // Poster shelves (info header on top) own a full screen each: the focused one is
                // alone and a swipe pages to the next. Landscape shelves keep their height so the
                // next shelf peeks below them.
                .frame(height: shelf.style == .landscape ? nil : max(0, viewportHeight - Theme.Spacing.betweenShelves),
                       alignment: .topLeading)
            }
        }
        .padding(.bottom, Theme.Spacing.screenV)
        .task(id: focusedRow) {
            let start = shelves.firstIndex { $0.id == focusedRow } ?? 0
            if PerfProbe.enabled {
                print("PERF live shelves=\(min(visibleShelves.count, center + 3) - max(0, center - 2)) catalog=\(visibleShelves.count) row=\(focusedRow ?? "hero")")
            }
            await withTaskGroup(of: Void.self) { group in
                for row in shelves[max(0,start-1)..<min(start + 4, shelves.count)] {
                    group.addTask { await loadShelf(row) }
                }
            }
        }
    }

    private func estimatedShelfHeight(_ shelf: HomeShelf) -> CGFloat {
        let artwork = shelf.ranked ? Theme.Size.rankedCard.height : shelf.style == .landscape ? 270 : 390
        return 44 + artwork + Theme.Spacing.shelfHeader + (shelf.ranked ? 28 : Theme.Spacing.shelfInfoHeight + Theme.Spacing.shelfHeader)
    }

    // A transient nil during focus movement keeps the active shelf until focus lands.
    private var firstShelfID: String? { shelves.first(where: { !(rows[$0.id] ?? []).isEmpty })?.id }

    // Each shelf is an Equatable view fed only plain values: a focus change rebuilds
    // the focused shelf alone instead of every card of every shelf (was ~1 fps).
    private func section(_ shelf: HomeShelf, items: [Title]) -> some View {
        let mine = focusedRow == shelf.id
        let key = mine && shelf.ranked ? rankedFocusedKey : nil
        let header = shelfHeaders.model(shelf.id, initial: firstDetails[shelf.id] ?? items.first)
        return ShelfSection(shelf: shelf, items: items, header: header, focusedKey: key,
                            locked: !feedFocused, isFirstShelf: shelf.id == firstShelfID,
                            language: language, fixtures: fixtures,
                            allowsPreview: active && previewsEnabled && detail == nil && trailer == nil && gridShelf == nil,
                            hiddenForDetails: detail?.shelf == shelf.id,
                            focus: $focus, detailFrames: detailFrames, logos: shelfHeaders, select: { title in
                                guard let index = items.firstIndex(where: { $0.id == title.id }) else { return }
                                let frames = Dictionary(uniqueKeysWithValues: items.compactMap { item in
                                    detailFrames.frame(for: focusKey(shelf, item)).map { (item.id, $0) }
                                })
                                detail = DetailsSelection(items: items, startIndex: index, sourceFrame: frames[title.id] ?? UIScreen.main.bounds, frames: frames, shelf: shelf.id)
                            }, seeAll: { guard detail == nil, gridShelf == nil else { return }; gridShelf = shelf })
            .equatable()
    }

    @MainActor private func loadShelf(_ shelf: HomeShelf, nextPage: Bool = false) async {
        guard !loadingRows.contains(shelf.id), !finishedRows.contains(shelf.id) else { return }
        let currentPage = pages[shelf.id] ?? 0
        guard currentPage == 0 || nextPage else { return }
        let pageLimit = filteringAvailability ? 10 : 5
        guard currentPage < pageLimit else { finishedRows.insert(shelf.id); return }
        if pendingRows.removeValue(forKey: shelf.id) != nil { lastShelfRefresh[shelf.id] = nil }
        loadingRows.insert(shelf.id)
        defer { loadingRows.remove(shelf.id) }
        var list: [Title] = []
        var lastPage = currentPage
        var hasMore = !fixtures
        var successful = true
        if fixtures {
            list = currentPage == 0 ? HomeFixtures.titles(language: language) : []
            lastPage += 1
        } else {
            // A filtered-out page is not the end of the catalog.
            let client = TMDBClient(language: language)
            repeat {
                guard let response = try? await client.shelfPage(shelf.source, page: lastPage + 1) else {
                    hasMore = false; successful = false; break
                }
                lastPage += 1
                list = response.titles
                hasMore = response.hasMore
            } while list.isEmpty && hasMore && lastPage < pageLimit && !Task.isCancelled
        }
        guard !Task.isCancelled else { return }
        var result = rawRows[shelf.id] ?? []
        var seen = Set(result.map(\.id))
        result += list.filter { title in
            (shelf.style == .landscape ? title.backdropURL != nil : title.posterURL != nil) && seen.insert(title.id).inserted
        }
        rawRows[shelf.id] = result
        // Mark the page done before the slow detail lookup below: while it ran,
        // every next-page request was dropped and focus stopped at card 20.
        pages[shelf.id] = lastPage
        if successful && currentPage == 0 { lastShelfRefresh[shelf.id] = .now }
        if (successful && !hasMore) || fixtures { exhaustedRows.insert(shelf.id) }
        if !successful { availability.retryShelfAfter[shelf.id] = Date().addingTimeInterval(60) }
        else { availability.retryShelfAfter[shelf.id] = nil }
        reconcileShelfAvailability(shelf)
        if currentPage == 0, !shelf.ranked, let first = rows[shelf.id]?.first {
            firstDetails[shelf.id] = first
            if !fixtures {
                Task { @MainActor in
                    let enriched = await enrich(first)
                    firstDetails[shelf.id] = enriched
                    let model = shelfHeaders.model(shelf.id)
                    if model.title == nil || model.title?.id == first.id { model.title = enriched }
                }
            }
        }
    }

    @MainActor private func shelfHeaderTitle(_ title: Title, shelf: String) -> Title {
        if let selected = shelfHeaders.model(shelf).title, selected.id == title.id { return selected }
        if let cached = shelfHeaders.detailsCache[title.id] { return cached }
        if let first = firstDetails[shelf], first.id == title.id { return first }
        if let cached = TitleDetailsStore.shared(language: language, fixtures: fixtures).details[title.id]?.title { return cached }
        return title
    }

    @MainActor private func updateFocusedTitle() async {
        guard detail == nil, case .poster(let key) = focus,
              let row = shelves.first(where: { key.hasPrefix($0.id + "|") }),
              let items = rows[row.id],
              let title = items.first(where: { focusKey(row, $0) == key }) else { return }
        try? await Task.sleep(for: .milliseconds(150))
        guard !Task.isCancelled, detail == nil, focus == .poster(key) else { return }
        // Never animate a same-title downgrade to the un-enriched catalog record.
        if shelfHeaders.model(row.id).title?.id != title.id {
            let prepared = shelfHeaderTitle(title, shelf: row.id)
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { shelfHeaders.model(row.id).title = prepared }
        }
        guard !fixtures, !row.ranked else { return }
        let enriched = await enrich(title)
        guard !Task.isCancelled, detail == nil, focus == .poster(key) else { return }
        // Only a real change redraws the header (an equal value still notified it).
        if shelfHeaders.model(row.id).title != enriched {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { shelfHeaders.model(row.id).title = enriched }
        }
        // The next cards' details load now, so the header changes once per swipe
        // (from the cache) instead of twice (catalog record, then network details).
        if let index = items.firstIndex(where: { $0.id == title.id }) {
            for next in items[(index + 1)..<min(items.count, index + 4)] where shelfHeaders.detailsCache[next.id] == nil {
                guard !Task.isCancelled else { return }
                _ = await enrich(next)
            }
        }
    }
    @MainActor private func enrich(_ title: Title) async -> Title {
        if let cached = shelfHeaders.detailsCache[title.id] { return cached }
        PerfProbe.count("home.detailsFetch")
        var result = (try? await TMDBClient(language: language).details(title)) ?? title
        result.ratings = await MDBListClient().ratings(imdbID: result.imdbID, kind: result.kind)
        if !Task.isCancelled, result.logoMetadataResolved || result.logoURL != nil { shelfHeaders.detailsCache[title.id] = result }
        return result
    }

    /// Fetch on a one-minute foreground heartbeat; the per-source TTL decides
    /// whether a network request is actually necessary. Keep the old snapshot
    /// on transient failures and avoid moving an actively browsed shelf.
    @MainActor private func refreshCatalogIfDue() async {
        guard !refreshRunning, !Task.isCancelled, !rawHero.isEmpty, loadedKey == loadKey else { return }
        applyPendingShelves()
        refreshRunning = true
        defer { refreshRunning = false }
        let requested = loadKey
        let client = TMDBClient(language: language)
        let due = shelves.filter { shelf in
            pages[shelf.id] != nil && !loadingRows.contains(shelf.id) &&
                CatalogRefreshPolicy.isDue(last: lastShelfRefresh[shelf.id],
                                           interval: CatalogRefreshPolicy.interval(shelf.source))
        }
        for shelf in due {
            guard !Task.isCancelled, requested == loadKey else { return }
            guard !loadingRows.contains(shelf.id) else { continue }
            let originalPages = pages[shelf.id] ?? 1
            let limit = shelf.ranked ? 10 : 30
            var fetched: [Title] = []
            var seen = Set<String>()
            var lastPage = 0
            var hasMore = true
            do {
                for p in 1...max(1, min(filteringAvailability ? 10 : 5, originalPages)) {
                    let result = try await client.shelfPage(shelf.source, page: p)
                    lastPage = p
                    hasMore = result.hasMore
                    fetched += result.titles.filter {
                        (shelf.style == .landscape ? $0.backdropURL != nil : $0.posterURL != nil) && seen.insert($0.id).inserted
                    }
                    if !hasMore || (!filteringAvailability && fetched.count >= limit) { break }
                }
            } catch {
                continue
            }
            guard !Task.isCancelled, requested == loadKey else { return }
            guard pages[shelf.id] == originalPages, !loadingRows.contains(shelf.id) else { continue }
            // Avoid hiding a populated shelf because of an incomplete upstream page.
            guard !fetched.isEmpty || (rows[shelf.id] ?? []).isEmpty else { continue }
            pendingRows[shelf.id] = RefreshedShelf(titles: fetched, pages: lastPage,
                                                  finished: !hasMore)
            lastShelfRefresh[shelf.id] = .now
            applyPendingShelves()
        }
        guard !Task.isCancelled, requested == loadKey else { return }
        let heroInterval: TimeInterval = sources.contains(.trendingToday) ? 3_600 :
            (sources.allSatisfy { $0 == .topRated } ? 86_400 : 10_800)
        guard CatalogRefreshPolicy.isDue(last: lastHeroRefresh, interval: heroInterval) else { return }
        var lists: [[Title]] = []
        for source in sources {
            guard !Task.isCancelled else { return }
            do { lists.append(try await client.catalog(source)) } catch { return }
        }
        let candidates = HeroSource.roundRobin(lists, limit: 15)
        guard !candidates.isEmpty else { return }
        let refreshed = await withTaskGroup(of: (Int, Title).self, returning: [Title].self) { group in
            for (index, candidate) in candidates.enumerated() {
                group.addTask {
                    var item = (try? await client.details(candidate)) ?? candidate
                    item.trailerURL = await TrailerResolver.shared.resolve(candidate, language: language)
                    item.ratings = await MDBListClient().ratings(imdbID: item.imdbID, kind: item.kind)
                    return (index, item)
                }
            }
            var results: [(Int, Title)] = []
            for await result in group { results.append(result) }
            return results.sorted { $0.0 < $1.0 }.map(\.1)
        }
        guard !Task.isCancelled, requested == loadKey, !refreshed.isEmpty else { return }
        pendingHero = refreshed
        lastHeroRefresh = .now
    }

    @MainActor private func applyPendingShelves() {
        guard canApplyCatalog, !pendingRows.isEmpty else { return }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            for (id, snapshot) in pendingRows where !loadingRows.contains(id) {
                rawRows[id] = snapshot.titles
                pages[id] = snapshot.pages
                if snapshot.finished { exhaustedRows.insert(id) }
                else { exhaustedRows.remove(id) }
                shelfHeaders.model(id).title = nil
                if let shelf = shelves.first(where: { $0.id == id }) { reconcileShelfAvailability(shelf) }
                firstDetails[id] = rows[id]?.first.map { shelfHeaders.detailsCache[$0.id] ?? $0 }
                shelfHeaders.model(id).title = firstDetails[id]
            }
            pendingRows = pendingRows.filter { loadingRows.contains($0.key) }
        }
    }

    @MainActor private func applyPendingHero() {
        guard canApplyCatalog, let snapshot = pendingHero, !snapshot.isEmpty else { return }
        // Keep the slide the user is looking at even if it just dropped out of
        // the trending list; the remaining slots immediately receive new titles.
        var next = snapshot
        if let page, let current = hero.first(where: { $0.id == page }),
           !next.contains(where: { $0.id == page }) {
            next.insert(current, at: 0)
            next = Array(next.prefix(15))
        }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            rawHero = next
            reconcileHeroAvailability()
            pendingHero = nil
        }
    }

    private func allowedByAvailability(_ title: Title) -> Bool {
        !filteringAvailability || availability.results[title.id] != .unplayable
    }

    @MainActor private func reconcileHeroAvailability() {
        guard !heroMoving else { return }
        var next = Array(rawHero.filter(allowedByAvailability).prefix(10))
        if !feedFocused, let page, let current = hero.first(where: { $0.id == page }),
           !next.contains(where: { $0.id == page }) {
            // Keep the slide being viewed until the carousel moves off it.
            let index = min(hero.firstIndex(where: { $0.id == page }) ?? 0, next.count)
            next.insert(current, at: index)
            next = Array(next.prefix(max(10, index + 1)))
        }
        if next != hero { hero = next }
        if page == nil || !next.contains(where: { $0.id == page }) { page = next.first?.id }
    }

    @MainActor private func reconcileShelfAvailability(_ shelf: HomeShelf) {
        let id = shelf.id
        guard let raw = rawRows[id] else { return }
        let limit = shelf.ranked ? 10 : 30
        let old = rows[id] ?? []
        var next = Array(raw.filter(allowedByAvailability).prefix(limit))
        if focusedRow == id {
            // Keep the prefix through focus intact, including any removed cards.
            let prefix: [Title]
            if case .poster(let key) = focus, let index = old.firstIndex(where: { focusKey(shelf, $0) == key }) {
                prefix = Array(old.prefix(index + 1))
            } else { prefix = old }
            let protected = Set(prefix.map(\.id))
            next = prefix + next.filter { !protected.contains($0.id) }
            next = Array(next.prefix(max(limit, prefix.count)))
        }
        if old != next {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
                rows[id] = next
            }
            if focusedRow != id {
                firstDetails[id] = next.first.map { shelfHeaders.detailsCache[$0.id] ?? $0 }
                shelfHeaders.model(id).title = firstDetails[id]
            }
        }
        let finished = exhaustedRows.contains(id) || (pages[id] ?? 0) >= (filteringAvailability ? 10 : 5) || next.count >= limit
        if finished != finishedRows.contains(id) {
            if finished { finishedRows.insert(id) }
            else { finishedRows.remove(id) }
        }
    }

    @MainActor private func reconcileAvailability() {
        reconcileHeroAvailability()
        for shelf in shelves { reconcileShelfAvailability(shelf) }
    }

    @MainActor private func runAvailability() async {
        let signature = availabilitySignature
        if availability.signature != signature {
            availability.signature = signature
            availability.results = [:]
            availability.checked = [:]
        }
        guard availabilityRunning else { return }
        reconcileAvailability()
        guard filteringAvailability else { return }
        let service = AvailabilityService.shared
        await service.configure(kinopub: kinopub, fixtures: fixtures)
        // Re-read the service cache on return from playback, including feedback
        // recorded by the Play panel while this task was suspended.
        availability.checked = [:]
        while !Task.isCancelled {
            let start = shelves.firstIndex { $0.id == focusedRow } ?? 0
            let priority = Array(shelves[start..<min(start + 3, shelves.count)])
            let order = priority + shelves.filter { row in !priority.contains(where: { $0.id == row.id }) }
            var candidates = rawHero
            for shelf in order { candidates += rawRows[shelf.id] ?? [] }
            var seen = Set<String>()
            let due = candidates.filter { title in
                guard seen.insert(title.id).inserted else { return false }
                guard let last = availability.checked[title.id] else { return true }
                let ttl: TimeInterval = availability.results[title.id] == .unplayable ? 43_200 :
                    availability.results[title.id] == .unknown ? 600 : 86_400
                return Date().timeIntervalSince(last) >= ttl
            }
            if !due.isEmpty {
                let batch = Array(due.prefix(4))
                await withTaskGroup(of: (String, Playability).self) { group in
                    for title in batch {
                        group.addTask { (title.id, await service.verdict(for: title, language: language)) }
                    }
                    for await (id, verdict) in group {
                        guard !Task.isCancelled, signature == availabilitySignature else { group.cancelAll(); return }
                        availability.checked[id] = .now
                        if availability.results[id] != verdict {
                            let wasHidden = availability.results[id] == .unplayable
                            availability.results[id] = verdict
                            if wasHidden != (verdict == .unplayable) { reconcileAvailability() }
                        }
                    }
                }
            }
            guard !Task.isCancelled else { return }
            // Refill visible shelves first, up to ten catalog pages.
            for shelf in order where rawRows[shelf.id] != nil && !finishedRows.contains(shelf.id) && !loadingRows.contains(shelf.id) && (availability.retryShelfAfter[shelf.id] ?? .distantPast) <= .now {
                guard !Task.isCancelled else { return }
                await loadShelf(shelf, nextPage: true)
                break
            }
            if due.isEmpty { try? await Task.sleep(for: .seconds(2)) }
        }
    }

    @MainActor private func load() async {
        let requested = loadKey
        if !rawHero.isEmpty && loadedKey == requested { return }
        // Never display the previous profile language while new catalog data loads.
        if !loadedKey.isEmpty && loadedKey != requested {
            hero = []
            rawHero = []
            rows = [:]
            rawRows = [:]
            exhaustedRows = []
            availability.retryShelfAfter = [:]
            availability.results = [:]
            availability.checked = [:]
            pages = [:]
            finishedRows = []
            firstDetails = [:]
            shelfHeaders.detailsCache = [:]
            lastShelfRefresh = [:]
            lastHeroRefresh = nil
            pendingRows = [:]
            pendingHero = nil
            focusedRow = nil
            shelfHeaders.reset()
            rankedFocusedKey = nil
            feedFocused = false
            heroFocused = focus?.inHero == true
            page = nil
        }
        unavailable = false
        if fixtures && ProcessInfo.processInfo.environment["CINE_DISABLE_TMDB"] != "1" {
            let data = HomeFixtures.titles(language: language)
            rawHero = data
            hero = data
            if let first = shelves.first { await loadShelf(first) }
            page = data.first?.id
            loadedKey = requested
            return
        }
        guard AppSecrets.tmdbKey != nil else {
            Logger(subsystem: AppIdentity.bundleID, category: "catalog").error("TMDB configuration missing")
            unavailable = true
            return
        }
        let client = TMDBClient(language: language)
        let catalogs = await withTaskGroup(of: (Int, [Title]).self, returning: [[Title]].self) { group in
            for (index, source) in sources.enumerated() {
                group.addTask { (index, (try? await client.catalog(source)) ?? []) }
            }
            var results: [(Int, [Title])] = []
            for await result in group { results.append(result) }
            return results.sorted { $0.0 < $1.0 }.map { $0.1 }
        }
        // Every slide must have a trailer in the profile language: resolve up to 30
        // candidates in parallel (cached for hours) and keep those with one.
        var candidates = HeroSource.roundRobin(catalogs, limit: 30)
        if candidates.isEmpty {
            candidates = HeroSource.roundRobin([(try? await client.catalog(.popularMovies)) ?? []], limit: 30)
        }
        let resolved = await withTaskGroup(of: (Int, Title).self, returning: [Title].self) { group in
            for (index, candidate) in candidates.enumerated() {
                group.addTask {
                    var item = candidate
                    item.trailerURL = await TrailerResolver.shared.resolve(candidate, language: language)
                    return (index, item)
                }
            }
            var output: [(Int, Title)] = []
            for await result in group { output.append(result) }
            return output.sorted { $0.0 < $1.0 }.map(\.1)
        }
        let withTrailer = resolved.filter { $0.trailerURL != nil }
        let candidatesForFeed = Array((withTrailer + resolved.filter { $0.trailerURL == nil }).prefix(15))
        let items = Array(candidatesForFeed.prefix(10))
        Logger(subsystem: AppIdentity.bundleID, category: "catalog").notice("Hero trailers \(withTrailer.count, privacy: .public)/\(candidates.count, privacy: .public) candidates, language \(language.rawValue, privacy: .public)")
        guard !Task.isCancelled, requested == loadKey else { return }
        if let first = shelves.first { await loadShelf(first) }
        guard !Task.isCancelled, requested == loadKey else { return }
        let startingPage = HeroLaunchSelection.choose(items, profileID: profileID)
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            rawHero = candidatesForFeed
            page = startingPage
            hero = items
        }
        lastHeroRefresh = .now
        unavailable = items.isEmpty
        loadedKey = requested
        await withTaskGroup(of: Title.self) { group in
            for item in candidatesForFeed {
                group.addTask {
                    var title = (try? await client.details(item)) ?? item
                    title.trailerURL = item.trailerURL
                    title.ratings = await MDBListClient().ratings(imdbID: title.imdbID, kind: title.kind)
                    return title
                }
            }
            for await enriched in group {
                guard !Task.isCancelled, requested == loadKey else { group.cancelAll(); return }
                if let i = rawHero.firstIndex(where: { $0.id == enriched.id }) { rawHero[i] = enriched }
                if let i = hero.firstIndex(where: { $0.id == enriched.id }) { hero[i] = enriched }
            }
        }
    }
}

/// Randomize the starting slide once when a new catalog is loaded.
enum HeroLaunchSelection {
    static func key(_ profileID: UUID) -> String {
        "cine.hero.lastLaunch." + profileID.uuidString
    }

    static func candidates(_ titles: [Title], previous: String?) -> [Title] {
        let different = titles.filter { $0.id != previous }
        let available = different.isEmpty ? titles : different
        let withTrailer = available.filter { $0.trailerURL != nil }
        return withTrailer.isEmpty ? available : withTrailer
    }

    static func choose(_ titles: [Title], profileID: UUID, defaults: UserDefaults = .standard) -> String? {
        let key = key(profileID)
        guard let selected = candidates(titles, previous: defaults.string(forKey: key)).randomElement() else { return nil }
        defaults.set(selected.id, forKey: key)
        return selected.id
    }
}

enum HomeBackAction {
    /// Focus is also checked because the scroll geometry may lag a rapid swipe.
    static func shouldReturnToHero(offset: CGFloat, shelfFocused: Bool) -> Bool {
        shelfFocused || offset > 8
    }
}

/// Shelf frames in feed coordinates and the current scroll offset. A plain class:
/// read only by the scroll target behaviour, so updates never re-render the feed.
final class FeedLayout {
    static let space = "home.feed"
    var shelves: [String: CGRect] = [:]
    /// Where each shelf's title lands from the top of the screen when focused.
    var tops: [String: CGFloat] = [:]
    var rowHeights: [String: CGFloat] = [:]
    var offset: CGFloat = 0
    var returnOffset: CGFloat?
}

/// One motion per remote swipe, like the Apple TV app. The focus engine's own scroll
/// is redirected so the focused shelf's title lands `focusedShelfTop` below the top
/// of the screen; there is no second, separate scrollTo animation fighting it.
private struct RevealHeroScrollTarget: ScrollTargetBehavior {
    let fold: CGFloat
    let layout: FeedLayout

    func updateTarget(_ target: inout ScrollTarget, context: TargetContext) {
        // Inherited by the shelves' horizontal scroll views: leave those alone.
        guard context.axes == .vertical else { return }
        if let saved = layout.returnOffset {
            target.rect.origin.y = min(max(0, context.contentSize.height - context.containerSize.height), max(0, saved))
            return
        }
        let destination = target.rect.minY
        let entries = layout.shelves.sorted { $0.value.minY < $1.value.minY }
        let shelves = entries.map(\.value)
        func top(_ rect: CGRect) -> CGFloat {
            entries.first { $0.value == rect }.flatMap { layout.tops[$0.key] } ?? Theme.Spacing.focusedShelfTop
        }
        // The first shelf's own anchor lies inside the hero's height, so "above the fold"
        // alone is not "into the hero": a sideways move in that shelf nudges the target a
        // few points and used to throw the feed back to the top. Only a real move up,
        // well above that anchor, reveals the hero.
        let firstAnchor = (shelves.first?.minY ?? fold) - (shelves.first.map(top) ?? Theme.Spacing.focusedShelfTop)
        if destination > 0, destination < layout.offset - 1, destination < firstAnchor - 40 {
            target.rect.origin.y = 0
            return
        }
        guard destination > 0, !shelves.isEmpty, abs(destination - layout.offset) > 1 else { return }
        let focused: CGRect?
        if destination > layout.offset {
            // Moving down: the engine scrolls just far enough to show the new shelf's
            // cards, so that shelf is the lowest one whose bottom fits in the target.
            focused = shelves.last { $0.maxY <= target.rect.maxY + 10 }
        } else {
            // Moving up: the engine brings the new shelf's cards down to the top edge.
            focused = shelves.first { $0.maxY > target.rect.minY + 60 }
        }
        guard let focused else { return }
        let maxY = max(0, context.contentSize.height - context.containerSize.height)
        target.rect.origin.y = min(maxY, max(0, focused.minY - top(focused)))
    }
}

// Launch with CINE_FOCUS_TRACE=1 (devicectl --console) to print what UIKit and
// SwiftUI consider focused during the first seconds on a real Apple TV.
enum FocusTrace {
    static let enabled = ProcessInfo.processInfo.environment["CINE_FOCUS_TRACE"] == "1"

    static func note(_ text: @autoclosure () -> String) {
        guard enabled else { return }
        print("FOCUS \(Date().timeIntervalSince1970.truncatingRemainder(dividingBy: 100)) \(text())")
    }

    @MainActor static func change(_ old: HomeFocus?, _ new: HomeFocus?, row: String?) {
        guard enabled else { return }
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
        let item = windows.lazy.compactMap { UIFocusSystem.focusSystem(for: $0)?.focusedItem }.first
        print("FOCUS \(String(describing: old)) -> \(String(describing: new)) row=\(row ?? "-") uikit=\(item.map { String(describing: type(of: $0)) } ?? "nil") \(item.map { "\($0.frame)" } ?? "")")
    }

    @MainActor static func run(_ swiftUI: () -> String) async {
        guard enabled else { return }
        NotificationCenter.default.addObserver(forName: UIFocusSystem.movementDidFailNotification, object: nil, queue: .main) { note in
            let context = note.userInfo?[UIFocusSystem.focusUpdateContextUserInfoKey] as? UIFocusUpdateContext
            let item = context?.previouslyFocusedItem
            print("FOCUS FAIL heading=\(context?.focusHeading.rawValue ?? 0) from=\(item.map { String(describing: type(of: $0)) } ?? "nil") \(item.map { "\($0.frame)" } ?? "")")
        }
        for step in 0..<40 {
            let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
            let item = windows.lazy.compactMap { UIFocusSystem.focusSystem(for: $0)?.focusedItem }.first
            print("FOCUS t=\(step * 250)ms uikit=\(item.map { String(describing: type(of: $0)) } ?? "nil") \(item.map { "\($0.frame)" } ?? "") swiftui=\(swiftUI())")
            try? await Task.sleep(for: .milliseconds(250))
        }
    }
}

enum HomeFixtures {
    static func titles(language: AppLanguage) -> [Title] {
        guard let url = Bundle.main.url(forResource: "trending", withExtension: "json", subdirectory: "Fixtures"),
              let data = try? Data(contentsOf: url),
              let page = try? JSONDecoder().decode(TMDBPage.self, from: data) else { return [] }
        return page.results.compactMap { record in
            guard var title = record.asTitle(language: language) else { return nil }
            title.backdropURL = Bundle.main.url(forResource: "fixture-backdrop-" + String(record.id), withExtension: "png", subdirectory: "Fixtures")
            title.posterURL = Bundle.main.url(forResource: "fixture-poster-" + String(record.id), withExtension: "png", subdirectory: "Fixtures")
            title.logoMetadataResolved = true
            title.ratings = TitleRatings(imdb: 8.1, tomatoes: 94, metacritic: record.id == 1 ? 100 : 78)
            return title
        }
    }
}

struct ShelfSection: View, Equatable {
    let shelf: HomeShelf
    let items: [Title]
    let header: ShelfHeaderModel
    /// Focused card key, passed only to the ranked shelf (its cards play previews).
    let focusedKey: String?
    /// Focus is in the hero: only the first card of the first shelf is reachable.
    let locked: Bool
    let isFirstShelf: Bool
    let language: AppLanguage
    let fixtures: Bool
    let allowsPreview: Bool
    let hiddenForDetails: Bool
    var focus: FocusState<HomeFocus?>.Binding
    let detailFrames: DetailsFrames
    let logos: ShelfHeaders
    @State private var horizontalPosition = ScrollPosition()
    let select: (Title) -> Void
    let seeAll: () -> Void

    struct RenderKey: Equatable {
        let shelf: String
        let items: [Title]
        let focusedKey: String?
        let locked: Bool
        let isFirstShelf: Bool
        let language: AppLanguage
        let fixtures: Bool
        let allowsPreview: Bool
        let hiddenForDetails: Bool
    }
    var renderKey: RenderKey {
        RenderKey(shelf: shelf.id, items: items, focusedKey: focusedKey, locked: locked,
                  isFirstShelf: isFirstShelf, language: language, fixtures: fixtures,
                  allowsPreview: allowsPreview, hiddenForDetails: hiddenForDetails)
    }
    static func == (a: Self, b: Self) -> Bool { a.renderKey == b.renderKey }

    private func key(_ title: Title) -> String { shelf.id + "|" + title.id }

    var body: some View {
        let _ = CineRenderTrace.log("ShelfSection")
        VStack(alignment: .leading, spacing: Theme.Spacing.shelfHeader) {
            Text(L(shelf.titleKey))
                .font(Theme.Typography.shelfTitle)
                .padding(.horizontal, Theme.Spacing.screenH)
                // Big Top 10 cards lift ~10% when focused: keep the title clear of them.
                .padding(.bottom, shelf.ranked ? 28 : 0)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("shelf.title." + shelf.id)

            if !shelf.ranked {
                FocusInfoHeader(model: header, language: language, shelfID: shelf.id)
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("shelf.header." + shelf.id)
            }
            ScrollViewReader { reader in
            ScrollView(.horizontal) {
                // Lazy (RowStack): an eager row built all 30 cards and cost ~80 ms
                // per focus move on Office. Only loaded shelves have cards at all.
                RowStack(spacing: shelf.ranked ? 30 : 40) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, title in
                        let id = key(title)
                        Group {
                            if shelf.style == .landscape {
                                LandscapeCard(title: title, language: language, rank: shelf.ranked ? index + 1 : nil,
                                              fixtures: fixtures, focused: focusedKey == id,
                                              allowsPreview: allowsPreview, logo: fixtures ? nil : logos.logo(title)) { select(title) }
                            } else {
                                PosterCard(title: title) { select(title) }
                            }
                        }
                        // Cards are never disabled: a stale "locked" state left every card but
                        // the first unfocusable, so a right swipe in Top 10 jumped to the hero.
                        // Right swipes from the hero are caught by its edge sentinel instead.
                        .id(id)
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("shelf.content." + shelf.id)) } action: { detailFrames.contentFrames[id] = $0 }
                        .focused(focus, equals: .poster(id))
                        .accessibilityIdentifier("shelf." + shelf.id + "." + title.id)
                    }
                    if !shelf.ranked && (items.count >= 30 || fixtures) {
                        // Native tvOS card: rounded, lifts and zooms like the posters.
                        Button(action: seeAll) {
                            // One line, text then chevron (Apple TV app style).
                            HStack(spacing: 12) {
                                Text(L("See All"))
                                    .font(Theme.Typography.shelfName)
                                    .lineLimit(1)
                                    .fixedSize()
                                Image(systemName: "chevron.right")
                                    .font(Theme.Typography.shelfName)
                            }
                            .foregroundStyle(.primary)
                            .frame(width: shelf.style == .landscape ? 480 : 260, height: shelf.style == .landscape ? 270 : 390)
                        }
                        .buttonStyle(.card)
                        .focused(focus, equals: .poster(shelf.id + "|all"))
                        .accessibilityIdentifier("shelf." + shelf.id + ".all")
                    }
                }
                .padding(.horizontal, Theme.Spacing.screenH)
                .coordinateSpace(.named("shelf.content." + shelf.id))
                .opacity(hiddenForDetails ? 0 : 1)
                .transaction { if hiddenForDetails { $0.animation = nil } }
            }
            .scrollPosition($horizontalPosition)
            .onAppear {
                detailFrames.scrollers[shelf.id] = { key, anchor in reader.scrollTo(key, anchor: anchor) }
                if let offset = detailFrames.horizontalOffsets[shelf.id], offset > 1 {
                    var transaction = Transaction()
                    transaction.disablesAnimations = true
                    withTransaction(transaction) { horizontalPosition.scrollTo(x: offset) }
                }
            }
            .onDisappear {
                detailFrames.scrollers[shelf.id] = nil
            }
            }
            // The feed's VStack is wider than the screen (3240 pt measured on Office), and a
            // row as wide as that never scrolled far enough: the last cards stayed
            // off screen and unreachable. Pin each row to the screen width (the container is 3240 too).
            .frame(width: UIScreen.main.bounds.width)
            .scrollClipDisabled()
            .scrollIndicators(.hidden)
            .onScrollVisibilityChange(threshold: 0.05) { visible in
                guard visible, !fixtures, shelf.style == .landscape else { return }
                let offset = detailFrames.horizontalOffsets[shelf.id] ?? 0
                let pitch = shelf.ranked ? Theme.Size.rankedCard.width + 30 : 520
                let index = min(items.count - 1, max(0, Int(offset / pitch)))
                if index >= 0 { logos.prefetchLogos(items, around: index + 2, language: language, replacing: false) }
            }
            .onGeometryChange(for: CGPoint.self) { $0.frame(in: .global).origin } action: { detailFrames.rowOrigins[shelf.id] = $0 }
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.x + $0.contentInsets.leading } action: { _, value in
                detailFrames.horizontalOffsets[shelf.id] = value
            }
        }
        .background(alignment: .top) {
            Color.clear.frame(height: 1)
                .id("shelf.anchor." + shelf.id)
                .accessibilityHidden(true)
        }
        .focusSection()
    }
}

/// Not observed: the pending shelf-header update.
final class HeaderUpdate {
    var task: Task<Void, Never>?
}
