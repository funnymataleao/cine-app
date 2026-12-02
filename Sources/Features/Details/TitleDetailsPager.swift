import SwiftUI
import AVKit
import OSLog

struct TitleDetailsPager: View {
    let selection: DetailsSelection
    let language: AppLanguage
    let fixtures: Bool
    let openSources: (SettingsView.Row) -> Void
    let prepareClose: (Title) async -> CGRect?
    let onClose: (Title) -> Void
    let currentFrames: (Title) -> [String: CGRect]
    var loadMore: (() async -> [Title])? = nil
    @StateObject private var store: TitleDetailsStore
    @State private var items: [Title]
    @State private var index: Int
    @State private var expanded = false
    @State private var animatingRow = true
    @State private var position: CGFloat
    @State private var pageAnimating = false
    @State private var unfolded = false
    @State private var immersive = false
    @State private var transitionIndices: Set<Int> = []
    @State private var pendingStep: Int?
    @State private var textVisible = false
    @State private var flash = false
    @State private var full = false
    @State private var jumpToSources = false
    @State private var sectionSnapshot: TitleDetails?
    @State private var sectionSnapshotID: String?
    @State private var preparingSections = false
    @State private var sectionsRequest: Task<Void, Never>?
    @State private var moving = false
    @State private var closing = false
    @State private var closeFrame: CGRect?
    @State private var closingFrames: [String: CGRect] = [:]
    @State private var relatedMode = false
    @State private var bounce: CGFloat = 0
    @State private var player: AVPlayer?
    @State private var videoVisible = false
    @State private var previewGeneration = UUID()
    private let log = Logger(subsystem: AppIdentity.bundleID, category: "details-trailer")
    @State private var trailer: TrailerSelection?
    @State private var showingVersions = false
    @State private var autoPlayVersion = false
    @State private var qualityError: String?
    @State private var returnActionFocus: DetailsFocus = .versions
    @State private var trailerRequest: Task<Void, Never>?
    @State private var openingTrailer = false
    @FocusState private var focus: DetailsFocus?
    @FocusState private var sourceFocused: Bool
    @FocusState private var firstSectionFocused: Bool
    @State private var scrollRequest = 0
    @State private var scrollTarget = "details.header"
    @State private var scrollOffset: CGFloat = 0
    @Namespace private var pagerFocus
    @Namespace private var logoNamespace
    @Environment(\.resetFocus) private var resetFocus
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    private var reduceMotion: Bool { systemReduceMotion || (fixtures && ProcessInfo.processInfo.arguments.contains("-UITestReduceMotion")) }
    @Environment(\.scenePhase) private var phase
    @Environment(Kinopub.self) private var kinopub
    @AppStorage("cine.backgroundTrailers") private var trailersEnabled = true
    private var musicPlaying: Bool { MusicPlayer.shared.isPlaying }
    @AppStorage(ServerCredentials.revisionKey) private var serverRevision = 0
    @AppStorage("cine.kinopub.enabled") private var kinopubEnabled = true
    @State private var directPlayback: PlaybackItem?
    @State private var directRequest: Task<Void, Never>?
    private var kinopubUsable: Bool { !fixtures && kinopub.connected && kinopubEnabled }
    private var torrentsUsable: Bool { ServerCredentials(kind: .torrserver).status == .connected }
    private struct TrailerSelection: Identifiable { let id = UUID(); var url: URL? = nil; var player: AVPlayer? = nil }
    /// A different video (e.g. from the Trailers row) is full screen: the inline one waits.
    private var foreignTrailer: Bool { trailer != nil && trailer?.player == nil }
    private var title: Title { items[index] }
    private var hasSource: Bool {
        _ = serverRevision
        return fixtures || kinopubUsable || ServerKind.playback.contains { $0 != .kinopub && ServerCredentials(kind: $0).status == .connected }
    }
    private func canWatch(_ candidate: Title) -> Bool {
        fixtures || !CatalogReleasePolicy.blocksPlayback(store.details[candidate.id]?.title ?? candidate)
    }
    private var primaryActionFocus: DetailsFocus { canWatch(title) ? .play : .trailer }
    private var motion: Animation { DetailsMotion.row(reduceMotion) }
    init(selection: DetailsSelection, language: AppLanguage, fixtures: Bool, openSources: @escaping (SettingsView.Row) -> Void,
         prepareClose: @escaping (Title) async -> CGRect?, onClose: @escaping (Title) -> Void, currentFrames: @escaping (Title) -> [String: CGRect] = { _ in [:] }, loadMore: (() async -> [Title])? = nil) {
        self.selection = selection; self.language = language; self.fixtures = fixtures; self.openSources = openSources
        self.prepareClose = prepareClose; self.onClose = onClose; self.currentFrames = currentFrames; self.loadMore = loadMore
        _items = State(initialValue: selection.items); _index = State(initialValue: selection.startIndex)
        _position = State(initialValue: CGFloat(selection.startIndex))
        _store = StateObject(wrappedValue: TitleDetailsStore.shared(language: language, fixtures: fixtures))
    }
    var body: some View {
        GeometryReader { g in
            ZStack {
                ScrollViewReader { reader in
                    ScrollView(.vertical) {
                        VStack(alignment: .leading, spacing: 0) {
                            ZStack {
                                cards(g.size, origin: g.frame(in: .global).origin)
                                    .offset(x: bounce)

                            }
                            .frame(width: g.size.width, height: headerHeight(g.size))
                            .id("details.header")

                            // One continuous layout. The first section is below
                            // the original artwork, not a second screen or copy.
                            Color.clear.frame(height: 1).id("details.sectionStart")
                            TitleFullPage(title: title, details: sectionSnapshotID == title.id ? sectionSnapshot : nil, language: language,
                                fixtures: fixtures, store: store, hasSource: hasSource,
                                active: full && !pageAnimating, sourceFocus: $sourceFocused, openTrailer: showTrailer,
                                related: openRelated, openSources: connect, episodeAction: watch,
                                firstFocus: $firstSectionFocused, backToHeader: backToCard)
                        }
                    }
                    .scrollIndicators(.hidden)
                    .scrollDisabled(!full)
                    .scrollClipDisabled()
                    .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y + $0.contentInsets.top } action: { _, y in
                        scrollOffset = y
                        if !full && !pageAnimating && abs(y) > 2 {
                            var transaction = Transaction()
                            transaction.disablesAnimations = true
                            withTransaction(transaction) { reader.scrollTo("details.header", anchor: .top) }
                        }
                    }
                    .onChange(of: scrollRequest) { _, _ in
                        withAnimation(DetailsMotion.page(reduceMotion), completionCriteria: .removed) {
                            unfolded = scrollTarget != "details.header"
                            reader.scrollTo(scrollTarget, anchor: scrollTarget == "details.sectionStart" ? .center : .top)
                        } completion: {
                            pageAnimating = false
                            if scrollTarget == "details.header" {
                                full = false
                                // Back from the page lands on the normal big card: rounded
                                // corners, gradient, background and neighbours visible again.
                                withAnimation(DetailsMotion.page(reduceMotion)) { unfolded = false }
                                Task { @MainActor in
                                    await Task.yield()
                                    try? await Task.sleep(for: .milliseconds(80))
                                    resetFocus(in: pagerFocus)
                                    focus = .card
                                }
                            } else if scrollTarget == "details.sources" {
                                sourceFocused = true
                            } else {
                                Task { @MainActor in
                                    await Task.yield()
                                    focusFirstSection()
                                }
                            }
                        }
                    }
                    .onChange(of: focus) { old, new in
                        // Up from the one real action row returns to horizontal browse.
                        if full, !pageAnimating, new == .card, old != .card { backToCard() }
                    }
                }

                if preparingSections {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                        .padding(Theme.Spacing.screenH)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                if (!full && !unfolded) || pageAnimating {
                    Button(action: activateActions) {
                        Color.clear.frame(width: g.size.width - 120, height: g.size.height - 112).contentShape(Rectangle())
                    }
                    .buttonStyle(DetailsBrowseStyle())
                    .focusEffectDisabled()
                    .focused($focus, equals: .card)
                    .prefersDefaultFocus(true, in: pagerFocus)
                    .accessibilityLabel(title.name)
                    .accessibilityValue(unfolded ? "unfolded" : (videoVisible ? "trailer-playing" : "still"))
                    .accessibilityIdentifier("details.card")
                    .onPlayPauseCommand {
                        guard let player else { return }
                        if player.rate == 0 { player.play() } else { player.pause() }
                    }
                    .onMoveCommand { direction in
                        guard !pageAnimating else { return }
                        if immersive { if direction == .down { exitImmersive() }; return }
                        switch direction {
                        case .left: move(-1)
                        case .right: move(1)
                        // Apple TV app: up opens the trailer full screen, down opens the page.
                        case .down: unfoldAtTop()
                        case .up: enterImmersive()
                        default: break
                        }
                    }
                }
            }.frame(width: g.size.width, height: g.size.height)
            .clipped()
        }
        .frame(width: UIScreen.main.bounds.width, height: UIScreen.main.bounds.height)
        .ignoresSafeArea()
        .focusScope(pagerFocus)
        .defaultFocus($focus, unfolded ? primaryActionFocus : .card)
        .onExitCommand {
            if immersive { exitImmersive() }
            else if full { backToCard() }
            else if unfolded { foldAtTop() }
            else { close() }
        }
        .task {
            PerfProbe.shared.mark("details-open")
            await Task.yield()
            withAnimation(motion, completionCriteria: .removed) {
                expanded = true
            } completion: {
                animatingRow = false
                guard !closing, !full else { return }
                withAnimation(.easeOut(duration: 0.22)) { textVisible = true }
                focus = .card
                PerfProbe.shared.mark("details-card")
                if let step = pendingStep { pendingStep = nil; move(step) }
            }
            focus = .card
        }
        .task(id: "\(title.id):\(full)") {
            if full { return }
            let neighbors = Array(items[max(0,index-1)...min(items.count-1,index+1)])
            await store.prefetch(neighbors, displayScale: displayScale)
            if !relatedMode, DetailsPagerPosition.shouldLoadMore(index: index, count: items.count), let loadMore {
                let more = await loadMore()
                guard !Task.isCancelled else { return }
                var seen = Set(items.map(\.id))
                items += more.filter { seen.insert($0.id).inserted }
            }
        }
        .task(id: title.id) {
            _ = await store.prepareSections(title)
        }
        .task(id: "trailer-prefetch:" + title.id + ":\(musicPlaying)") {
            guard !fixtures, trailersEnabled, !musicPlaying else { return }
            _ = await TrailerResolver.shared.resolve(title, language: language, englishFallback: true)
            for i in [index + 1, index - 1] where items.indices.contains(i) {
                guard !Task.isCancelled else { return }
                _ = await TrailerResolver.shared.resolve(items[i], language: language, englishFallback: true)
            }
        }
        // Expanding the card (unfolded) and opening the same trailer full screen keep
        // the running player: neither is part of this key, so nothing restarts.
        .task(id: "\(title.id):\(full):\(moving):\(closing):\(expanded):\(foreignTrailer):\(openingTrailer):\(showingVersions):\(phase):\(trailersEnabled):\(musicPlaying)") {
            stop()
            guard expanded, !moving, !closing, !full, !foreignTrailer, !openingTrailer, !showingVersions, phase == .active, trailersEnabled, !musicPlaying,
                  !fixtures || ProcessInfo.processInfo.arguments.contains("-UITestAutoplay") else { return }
            await preview(title)
        }
        .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime)) { note in
            if note.object as? AVPlayerItem === player?.currentItem {
                let ended = player
                withAnimation(.easeInOut(duration: 0.3)) { videoVisible = false }
                if immersive { exitImmersive() }
                Task { try? await Task.sleep(for: .milliseconds(300)); if player === ended { stop() } }
            }
        }
        .fullScreenCover(item: $trailer, onDismiss: { player?.volume = PerfProbe.volume(0.35) }) { selected in
            Group {
                if let shared = selected.player { TrailerPlayer(player: shared) }
                else if let url = selected.url { TrailerPlayer(url: url) }
            }.ignoresSafeArea()
        }
        .fullScreenCover(isPresented: $showingVersions, onDismiss: { focus = returnActionFocus }) {
            TorrentVersionsView(title: playbackTitle(title), language: language, autoPlay: autoPlayVersion, fixtures: fixtures,
                                kinopub: kinopubUsable ? KinopubChoice(label: L("Instant"), play: { [kinopub, title] in try await kinopub.playback(for: title) }) : nil,
                                initialError: qualityError,
                                configure: { row in
                showingVersions = false
                connect(row)
            })
            .presentationBackground(.ultraThinMaterial)
        }
        .fullScreenCover(item: $directPlayback, onDismiss: { focus = .play }) { item in
            ResumablePlayback(item: item) { item in
            MediaPlayerView(item: item, onValidated: {
                guard !fixtures, let film = item.film else { return }
                Task {
                    await AvailabilityService.shared.configure(kinopub: kinopub, fixtures: fixtures)
                    await AvailabilityService.shared.recordPlayable(film, language: language, via: "kinopub")
                }
            }) { error in
                directPlayback = nil
                openVersions(autoPlay: torrentsUsable, error: torrentsUsable ? nil : error)
            }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.black.ignoresSafeArea())
            .ignoresSafeArea()
            .presentationBackground(.black)
        }
        .onDisappear { stop(); trailerRequest?.cancel(); sectionsRequest?.cancel() }

    }
    // The lower edge must be outside the viewport while browsing. The same
    // scroll content then unfolds to the screen edges, rather than ending at a
    // fixed inset hero rectangle with a separate page underneath.
    private func headerHeight(_ size: CGSize) -> CGFloat { max(1, size.height + 112) }
    private func cards(_ size: CGSize, origin: CGPoint) -> some View {
        let w = max(1, size.width - 120), h = max(1, headerHeight(size) - 28)
        let frames = closing ? closingFrames : selection.frames
        let visible = CGRect(origin: origin, size: size)
        return ZStack {
            // Fixed identities through an entire swipe. No replacement of artwork
            // while its presentation frame is moving.
            ForEach(renderedIndices(visible), id: \.self) { i in
                let t = items[i]
                let delta = CGFloat(i) - position
                let base = CGRect(x: 60 + delta * (w+28), y: 28, width: w, height: h)
                let target: CGRect = (unfolded || immersive) && i == index
                    ? CGRect(x: 0, y: 0, width: size.width, height: headerHeight(size))
                    : base
                let fallback = CGRect(x: size.width/2-100, y: size.height/2-150, width: 200, height: 300)
                let globalSource: CGRect? = frames[t.id] ?? (i == selection.startIndex && !closing ? selection.sourceFrame : nil)
                let source = globalSource.map { $0.offsetBy(dx: -origin.x, dy: -origin.y) } ??
                    ((closing && i == index ? closeFrame?.offsetBy(dx: -origin.x, dy: -origin.y) : nil) ?? fallback.offsetBy(dx: CGFloat(i-index)*250, dy: 0))
                // At a grid row boundary the adjacent pager item may belong to
                // another row. Keep that neighbor at its offscreen pager position
                // rather than inventing a source rectangle in the selected row.
                let hasGridSource = !selection.isGrid || globalSource != nil || i == index
                let rect = expanded || reduceMotion || !hasGridSource ? target : source
                let near = abs(i-index) <= 1 || transitionIndices.contains(i)
                let sourceVisible = globalSource?.intersects(visible) == true
                // Far source tiles exit together as a row, not as giant hero cards.
                if near {
                    TitleHeroCard(title: t, details: store.details[t.id], metadataUnavailable: store.unavailableTitles.contains(t.id), language: language,
                        current: i == index, expanded: true, sourceLandscape: source.width > source.height,
                        textVisible: textVisible && i == index, flash: false,
                        hasSource: hasSource, player: i == index ? player : nil, videoVisible: videoVisible,
                        onVideoReady: { reveal(t.id) },
                        parallax: reduceMotion ? 0 : -delta * (w+28) * 0.40,
                        logoNamespace: logoNamespace, unfolded: unfolded && full && i == index, actionsEnabled: (full || unfolded) && !pageAnimating && i == index && !moving && !closing,
                        focus: $focus, watch: watch, trailerAction: { showTrailer(nil) }, versionsAction: { openVersions(autoPlay: false) },
                        showsVersions: canWatch(t) && (fixtures || (kinopubUsable && torrentsUsable)),
                        showsPlay: canWatch(t),
                        allowsVersionsLongPress: canWatch(t) && (fixtures || torrentsUsable),
                        verticalAction: { direction in
                            guard i == index, !pageAnimating, !moving, !closing else { return }
                            if direction == .down && unfolded && !full { showPage() }
                            if direction == .up {
                                if full { backToCard() } else if unfolded { foldAtTop() }
                            }
                        }, immersive: immersive && i == index)
                        .modifier(DetailsWindow(rect: rect, radius: expanded ? ((unfolded || immersive) && i == index ? 0 : 36) : 16, baseSize: CGSize(width: w, height: h)))
                        .opacity(expanded && (!(unfolded || immersive) || i == index) ? 1 : 0)
                        .allowsHitTesting(i == index && (full || unfolded))
                        .accessibilityHidden(i != index || (!full && !unfolded))
                        .zIndex(i == index ? 2 : 1)
                }
                if animatingRow && sourceVisible {
                    // Every visible source tile uses the SAME destination pitch.
                    // Interpolating adjacent centers and widths preserves the gap
                    // between them, including the fourth and later tiles.
                    let sourceTarget = expanded && !reduceMotion ? target : source
                    DetailsSourceArtwork(title: t, size: source.size, rank: selection.shelf == "top10" ? i+1 : nil)
                        .modifier(DetailsWindow(rect: sourceTarget, radius: expanded && near ? 36 : 16, baseSize: source.size))
                        .opacity(expanded ? 0 : 1)
                        .zIndex(3)
                }
            }
        }
        .frame(width: size.width, height: headerHeight(size), alignment: .top)
    }
    private func renderedIndices(_ visible: CGRect) -> [Int] {
        let frames = closing ? closingFrames : selection.frames
        return items.indices.filter { i in
            abs(i-index) <= 1 || transitionIndices.contains(i) ||
                (animatingRow && frames[items[i].id]?.intersects(visible) == true)
        }
    }
    /// Swipe up on the card: the playing trailer simply grows to full screen and the
    /// interface fades away — same layer, same position, no new player, no black frame.
    private func enterImmersive() {
        guard !full, !closing, !moving, !pageAnimating, !animatingRow, !immersive else { return }
        guard let player, videoVisible else { showTrailer(nil); return }
        MusicPlayer.shared.pauseForVideo()
        player.volume = PerfProbe.volume(1)
        withAnimation(DetailsMotion.page(reduceMotion)) { immersive = true }
    }
    private func exitImmersive() {
        guard immersive else { return }
        player?.volume = PerfProbe.volume(0.35)
        withAnimation(DetailsMotion.page(reduceMotion)) { immersive = false }
    }
    private func stop() { if immersive { immersive = false }; player?.pause(); player = nil; videoVisible = false; previewGeneration = UUID() }
    private func reveal(_ id: String) {
        guard title.id == id, !full, !moving, !closing, !musicPlaying, let player else { return }
        player.volume = PerfProbe.volume(0.35)
        withAnimation(.easeInOut(duration: 0.3)) { videoVisible = true }
        log.notice("Displayed title trailer: \(id, privacy: .public)")
        if !fixtures {
            let neighbors = [index + 1, index - 1].filter { items.indices.contains($0) }.map { items[$0] }
            Task {
                for candidate in neighbors {
                    guard title.id == id, !closing, !moving, !full else { return }
                    _ = await TrailerResolver.shared.resolveLandscape(candidate, language: language)
                }
            }
        }
    }
    private func preview(_ candidate: Title) async {
        let generation = previewGeneration
        let started = Date()
        log.notice("Resolving title trailer: \(candidate.id, privacy: .public)")
        let url: URL?
        if fixtures {
            await store.load(candidate)
            // The neighboring-title prefetch may already own the same load.
            // Fixtures are bundled and deterministic, so do not race that load.
            url = store.details[candidate.id]?.videos.first?.url ??
                Bundle.main.url(forResource: "c5-trailer-1", withExtension: "mp4", subdirectory: "Fixtures")
        } else {
            // Same resolver the hero uses (already warmed by the prefetch below);
            // the landscape-only search is a fallback.
            if let quick = await TrailerResolver.shared.resolve(candidate, language: language, englishFallback: true) {
                url = quick
            } else {
                url = await TrailerResolver.shared.resolveLandscape(candidate, language: language)
            }
        }
        guard !Task.isCancelled, previewGeneration == generation, title.id == candidate.id else { return }
        guard let url else { log.error("No playable trailer: \(candidate.id, privacy: .public)"); return }
        log.notice("Trailer lookup seconds: \(Date().timeIntervalSince(started), privacy: .public)")
        // Adaptive HD like the hero: forcing the top variant first failed or stalled often.
        if await playPreview(url, titleID: candidate.id, generation: generation, maximumQuality: false) { return }
        guard !Task.isCancelled, previewGeneration == generation, title.id == candidate.id else { return }
        if !fixtures {
            await TrailerResolver.shared.invalidate(candidate, language: language, url: url, englishFallback: true)
            if let fresh = await TrailerResolver.shared.resolveLandscape(candidate, language: language),
               !Task.isCancelled, previewGeneration == generation, title.id == candidate.id {
                if await playPreview(fresh, titleID: candidate.id, generation: generation, maximumQuality: false) { return }
            }
        }
        guard !Task.isCancelled, previewGeneration == generation, title.id == candidate.id else { return }
        stop()
    }

    private func playPreview(_ url: URL, titleID: String, generation: UUID, maximumQuality: Bool) async -> Bool {
        guard !Task.isCancelled, previewGeneration == generation, title.id == titleID else { return false }
        player?.pause()
        videoVisible = false
        let item = HLSQualityFilter.playerItem(url, maximumQuality: maximumQuality)
        item.preferredForwardBufferDuration = 4
        let video = AVPlayer(playerItem: item)
        video.automaticallyWaitsToMinimizeStalling = false
        video.volume = 0
        // Wait until the item is ready, then skip the rating slate (black «18+» card)
        // most trailers open with, so the card never fades into a black frame.
        let ready = Date().addingTimeInterval(8)
        while !Task.isCancelled && item.status == .unknown && Date() < ready {
            try? await Task.sleep(for: .milliseconds(50))
        }
        guard !Task.isCancelled, previewGeneration == generation, title.id == titleID, item.status == .readyToPlay else {
            return false
        }
        if item.duration.seconds.isFinite && item.duration.seconds > 45 {
            await video.seek(to: CMTime(seconds: 4, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .positiveInfinity)
        }
        guard !Task.isCancelled, previewGeneration == generation, title.id == titleID, !musicPlaying else { return false }
        player = video
        video.play()
        let deadline = Date().addingTimeInterval(10)
        while !Task.isCancelled && player === video && !videoVisible && item.status != .failed && Date() < deadline {
            try? await Task.sleep(for: .milliseconds(100))
        }
        guard !Task.isCancelled, player === video, previewGeneration == generation else { return false }
        if videoVisible { return true }
        log.error("Trailer first frame failed: \(titleID, privacy: .public), \(item.error?.localizedDescription ?? "timeout", privacy: .public)")
        video.pause()
        player = nil
        return false
    }

    private func move(_ step: Int) {
        guard !closing, !full, !pageAnimating else { return }
        if moving || animatingRow { pendingStep = step; return }
        guard let next = DetailsPagerPosition.next(from: index, step: step, count: items.count) else { return }
        PerfProbe.shared.mark("details-swipe")
        trailerRequest?.cancel(); stop(); moving = true
        if unfolded {
            withAnimation(DetailsMotion.page(reduceMotion)) { unfolded = false }
        }
        transitionIndices = Set(max(0,min(index,next)-1)...min(items.count-1,max(index,next)+1))
        withAnimation(.easeOut(duration: 0.14)) { textVisible = false }
        Task { @MainActor in
            await Task.yield()
            withAnimation(DetailsMotion.swipe(reduceMotion), completionCriteria: .removed) {
                position = CGFloat(next)
            } completion: {
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) {
                    index = next
                    transitionIndices = []
                    moving = false
                }
                withAnimation(.easeOut(duration: 0.23)) { textVisible = true }
                focus = .card
                PerfProbe.shared.mark("details-card")
                if let step = pendingStep { pendingStep = nil; move(step) }
            }
        }
    }
    private func focusFirstSection() {
        guard sectionSnapshotID == title.id, let details = sectionSnapshot else { return }
        if details.videos.contains(where: { $0.url != nil }) || !details.seasons.isEmpty || !details.related.isEmpty {
            firstSectionFocused = true
        } else {
            sourceFocused = true
        }
    }
    /// Kinopub plays instantly when it is on; otherwise the best torrent starts by itself.
    private func playbackTitle(_ original: Title) -> Title {
        guard let details = store.details[original.id] else { return original }
        var result = details.title
        if !details.countries.isEmpty { result.countries = details.countries }
        if result.ratings == nil { result.ratings = original.ratings }
        return result
    }

    private func watch() {
        guard canWatch(title) else { return }
        if torrentsUsable, LastRelease.hash(for: title) != nil {
            openVersions(autoPlay: true)
            return
        }
        if kinopubUsable {
            stop()
            directRequest?.cancel()
            let current = title
            directRequest = Task { @MainActor in
                do {
                    var item = try await kinopub.playback(for: playbackTitle(current))
                    guard !Task.isCancelled else { return }
                    item.film = playbackTitle(current)
                    directPlayback = item
                } catch is CancellationError {
                } catch {
                    openVersions(autoPlay: torrentsUsable, error: torrentsUsable ? nil : L("Kinopub could not play this title."))
                }
            }
        } else if fixtures || torrentsUsable {
            openVersions(autoPlay: true)
        } else if !hasSource {
            connect(.findServers)
        } else {
            openVersions(autoPlay: false, error: L("Playback from Jellyfin and Plex is coming soon. Connect Kinopub or TorrServer to watch now."))
        }
    }

    private func openVersions(autoPlay: Bool, error: String? = nil) {
        guard canWatch(title) else { return }
        stop()
        returnActionFocus = autoPlay || error != nil || !(fixtures || (kinopubUsable && torrentsUsable)) ? .play : .versions
        qualityError = error
        autoPlayVersion = autoPlay
        showingVersions = true
    }
    private func activateActions() {
        guard !full, !closing, !moving, !animatingRow else { return }
        unfoldAtTop()
    }
    private func unfoldAtTop() {
        guard !full, !closing, !moving, !pageAnimating, !animatingRow, !unfolded else { return }
        pageAnimating = true
        withAnimation(DetailsMotion.page(reduceMotion), completionCriteria: .removed) {
            unfolded = true
        } completion: {
            pageAnimating = false
            Task { @MainActor in
                await Task.yield()
                focus = primaryActionFocus
                // The user may already be navigating to Versions. Do not reset focus.
            }
        }
    }
    private func foldAtTop() {
        sectionsRequest?.cancel()
        guard !full, !closing, !moving, !pageAnimating else { return }
        withAnimation(DetailsMotion.page(reduceMotion), completionCriteria: .removed) {
            unfolded = false
        } completion: {
            Task { @MainActor in
                await Task.yield()
                focus = .card
            }
        }
    }
    private func showPage() {
        enterSections(target: "details.sectionStart")
    }
    /// From the browsing card straight to the full page: unfold, then scroll down.
    private func openPage() {
        if unfolded { showPage(); return }
        guard !full, !closing, !moving, !pageAnimating, !animatingRow else { return }
        stop()
        pageAnimating = true
        withAnimation(DetailsMotion.page(reduceMotion), completionCriteria: .removed) {
            unfolded = true
        } completion: {
            pageAnimating = false
            showPage()
        }
    }

    private func enterSections(target: String) {
        guard !full, !closing, !moving, !pageAnimating, !animatingRow, !preparingSections else { return }
        trailerRequest?.cancel(); stop()
        preparingSections = true
        let candidate = title
        sectionsRequest = Task { @MainActor in
            defer { preparingSections = false }
            // Resolve before showing any lower content. Commit a single stable
            // snapshot, never insert a late trailer row above visible sections.
            let snapshot = await store.prepareSections(candidate)
            guard !Task.isCancelled, title.id == candidate.id, unfolded, !closing else { return }
            sectionSnapshot = snapshot ?? TitleDetails(title: candidate)
            sectionSnapshotID = candidate.id
            await Task.yield()
            guard !Task.isCancelled, title.id == candidate.id, unfolded, !closing else { return }
            PerfProbe.shared.mark("details-scroll-down")
            full = true
            pageAnimating = true
            scrollTarget = target
            scrollRequest += 1
        }
    }
    private func backToCard() {
        guard full, !(pageAnimating && scrollTarget == "details.header") else { return }
        PerfProbe.shared.mark("details-scroll-top")
        pageAnimating = true
        sourceFocused = false
        firstSectionFocused = false
        scrollTarget = "details.header"
        scrollRequest += 1
    }
    private func openRelated(_ t: Title) {
        guard let related = store.details[title.id]?.related, let i = related.firstIndex(where: { $0.id == t.id }) else { return }
        sectionsRequest?.cancel()
        sectionSnapshot = nil
        sectionSnapshotID = nil
        stop(); relatedMode = true
        withAnimation(.easeInOut(duration: 0.3)) { items = related; index = i; position = CGFloat(i); full = false; unfolded = false; pageAnimating = false; textVisible = true }
        scrollTarget = "details.header"
        scrollRequest += 1
        focus = .card
    }
    private func connect(_ row: SettingsView.Row) { stop(); onClose(title); openSources(row) }
    private func showTrailer(_ url: URL?) {
        trailerRequest?.cancel(); openingTrailer = false
        if url == nil, let player, player.currentItem?.status == .readyToPlay {
            // The trailer already playing in the card continues full screen.
            trailer = TrailerSelection(player: player); return
        }
        stop()
        if let url { trailer = TrailerSelection(url: url); return }
        if fixtures {
            if let url = store.details[title.id]?.videos.first?.url { trailer = TrailerSelection(url: url) }
            return
        }
        let candidate = title
        openingTrailer = true
        trailerRequest = Task { @MainActor in
            defer { openingTrailer = false }
            var resolved = await TrailerResolver.shared.resolve(candidate, language: language, englishFallback: true)
            if resolved == nil { resolved = await TrailerResolver.shared.resolveLandscape(candidate, language: language) }
            guard !Task.isCancelled, title.id == candidate.id, let resolved else { return }
            trailer = TrailerSelection(url: resolved)
        }
    }
    private func close() {
        guard !closing, !moving, !pageAnimating, !animatingRow else { return }
        PerfProbe.shared.mark("details-close")
        stop(); trailerRequest?.cancel(); sectionsRequest?.cancel()
        closing = true
        Task { @MainActor in
            let current = title
            closeFrame = await prepareClose(current)
            closingFrames = currentFrames(current)
            animatingRow = true
            await Task.yield()
            withAnimation(motion, completionCriteria: .removed) {
                textVisible = false; expanded = false
            } completion: {
                PerfProbe.shared.mark("details-closed")
                onClose(current)
            }
        }
    }

}

enum DetailsPagerPosition {
    static func next(from index: Int, step: Int, count: Int) -> Int? {
        let candidate = index + step
        return candidate >= 0 && candidate < count ? candidate : nil
    }
    static func shouldLoadMore(index: Int, count: Int) -> Bool {
        count > 0 && index >= max(0, count - 3)
    }
}

private struct DetailsBrowseStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.label }
}

