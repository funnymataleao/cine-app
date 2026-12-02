import SwiftUI
import AVKit
import UIKit
import OSLog
import Observation

enum HomeFocus: Hashable {
    case play, list, info, next, retry, poster(String)

    var inHero: Bool {
        switch self {
        case .play, .list, .info, .next: true
        case .retry, .poster: false
        }
    }

}

private struct HeroWindow<Content: View>: View, Animatable {
    var transition: CGFloat
    let direction: CGFloat
    let incoming: Bool
    let moving: Bool
    let reduceMotion: Bool
    let width: CGFloat
    let height: CGFloat
    @ViewBuilder var content: (CGFloat, CGFloat, CGFloat, CGFloat) -> Content

    var animatableData: CGFloat {
        get { transition }
        set { transition = newValue }
    }

    var body: some View {
        let x = moving && !reduceMotion ? ((incoming ? direction : 0) - transition * direction) * width : 0
        let textProgress: CGFloat = !moving ? 1 : incoming ? min(1, max(0, (transition - 0.7) / 0.3)) : max(0, 1 - transition / 0.3)
        let logoProgress: CGFloat = !moving ? 1 : incoming ? min(1, max(0, (transition - 0.8) / 0.2)) : textProgress
        let textX = reduceMotion || !moving ? 0 : incoming ? 30 * direction * (1 - textProgress) : -40 * direction * (1 - textProgress)
        content(-x * 0.55, reduceMotion ? 1 : textProgress, textX, reduceMotion ? 1 : logoProgress)
            .frame(width: width, height: height)
            .clipped()
            .offset(x: x)
            .opacity(reduceMotion && moving ? (incoming ? transition : 1 - transition) : 1)
    }
}

struct HeroCarousel: View, Equatable {
    static func == (a: Self, b: Self) -> Bool {
        a.titles == b.titles && a.width == b.width && a.height == b.height &&
        a.active == b.active && a.language == b.language && a.fixtures == b.fixtures &&
        a.inFeed == b.inFeed && a.heroFocusValue == b.heroFocusValue && a.artworkOffscreen == b.artworkOffscreen && a.refreshPending == b.refreshPending
    }
    let titles: [Title]
    let width: CGFloat
    let height: CGFloat
    let active: Bool
    let language: AppLanguage
    let fixtures: Bool
    let inFeed: Bool
    var artworkOffscreen = false
    /// Last hero button with focus, kept by HomeView (nil once focus leaves the hero).
    /// Passed in, not observed here: this view is Equatable, so a FocusState read
    /// inside it went stale and the right edge never paged (lastHeroFocus stayed .play).
    var heroFocusValue: HomeFocus? = nil
    @Binding var page: String?
    var focus: FocusState<HomeFocus?>.Binding
    var refreshPending = false
    var applyRefresh: () -> Void = {}
    var onTransition: (Bool) -> Void = { _ in }
    let openDetails: (Title) -> Void
    /// Settings → Sources, for when nothing that can play a film is connected yet.
    let openSources: () -> Void
    let openTrailer: (URL) -> Void

    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    private var reduceMotion: Bool { systemReduceMotion || (fixtures && ProcessInfo.processInfo.arguments.contains("-UITestReduceMotion")) }
    @Environment(\.scenePhase) private var scenePhase
    @Environment(Kinopub.self) private var kinopub
    @Environment(\.displayScale) private var displayScale
    @AppStorage("cine.backgroundTrailers") private var trailersEnabled = true
    @AppStorage(ServerCredentials.revisionKey) private var serverRevision = 0
    @AppStorage(PlaylistStorage.revisionKey) private var playlistRevision = 0
    @State private var playlistTitle: Title?
    @State private var progress = HeroProgress()
    @State private var player: AVPlayer?
    @State private var showingTrailer = false
    @State private var horizontalMoving = false
    @State private var transition: CGFloat = 0
    @State private var direction: CGFloat = 1
    @State private var targetIndex: Int?
    @State private var pendingMoves: [Int] = []
    @State private var loggedAutoplay = false
    @State private var finishingTrailer = false
    @State private var resetCount = 0
    @State private var playRequest: Task<Void, Never>?
    @State private var openingPlayback = false
    @State private var prepared: (id: String, player: AVPlayer)?
    @Namespace private var heroFocus

    private var current: Title? { titles.first(where: { $0.id == page }) ?? titles.first }
    private var index: Int { titles.firstIndex(where: { $0.id == current?.id }) ?? 0 }
    /// Watching needs Kinopub or a connected server; until then the main button adds one.
    private var hasSource: Bool {
        _ = serverRevision
        return fixtures || kinopub.connected ||
            ServerKind.playback.contains { $0 != .kinopub && ServerCredentials(kind: $0).status == .connected }
    }
    private var focusedInHero: Bool { lastHeroFocus != nil }
    /// Last hero button that had focus; SwiftUI reports nil while a UIKit sentinel has it.
    private var lastHeroFocus: HomeFocus? { heroFocusValue }
    private var allowed: Bool {
        active && scenePhase == .active && !reduceMotion && (!fixtures || ProcessInfo.processInfo.arguments.contains("-UITestAutoplay")) &&
        !inFeed && !horizontalMoving && !openingPlayback && playlistTitle == nil && !titles.isEmpty
    }
    private var musicPlaying: Bool { MusicPlayer.shared.isPlaying }
    private var cycleID: String {
        "\(current?.id ?? ""):\(allowed):\(trailersEnabled):\(musicPlaying):\(resetCount)"
    }
    private func savedToPlaylist(_ title: Title) -> Bool {
        _ = playlistRevision
        return PlaylistStorage.active.contains(title.id)
    }

    private var visibleTitles: [Title] {
        var visible = current.map { [$0] } ?? []
        if let targetIndex, titles.indices.contains(targetIndex) { visible.append(titles[targetIndex]) }
        return visible
    }

    private var fixtureProgress: Double? {
        if fixtures, let arg = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("-UITestIndicator=") }),
           let value = Double(arg.dropFirst("-UITestIndicator=".count)) { return value }
        return nil
    }

    var body: some View {
        let _ = CineRenderTrace.log("HeroCarousel")
        ZStack(alignment: .bottomLeading) {
            // Always in the tree: hiding the windows off screen once left the hero
            // empty (no backdrop, logo or text) after returning to the top. The
            // scroll-driven opacity already stops drawing it below the fold.
            ForEach(visibleTitles) { title in
                window(title, incoming: targetIndex.map { titles.indices.contains($0) && titles[$0].id == title.id } ?? false)
            }
            // Loading screen lies under the buttons: a covered Play cannot take the
            // launch focus, and tvOS then gives it to the expanded sidebar.
            if titles.isEmpty {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .allowsHitTesting(false)
            }
            // Controls exist from the first frame (also while loading) so the
            // initially focused Play button is never removed from the hierarchy.
            controls(current)
                .padding(.bottom, Theme.Spacing.heroControlsBottom)
                // Fade the rendered controls without hiding their focus region. The mask
                // reaches past the row so a focused button's lift and shadow are never cut.
                .mask { Rectangle().padding(-120).opacity(inFeed ? 0 : 1) }
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.3), value: inFeed)
                .environment(\.colorScheme, .dark)
            HeroPageIndicator(count: titles.count, selected: index, progress: progress,
                              fixtureProgress: fixtureProgress, reduceMotion: reduceMotion)
                .frame(maxWidth: .infinity)
                .padding(.bottom, Theme.Spacing.heroPagerBottom)
                .opacity(inFeed || titles.isEmpty ? 0 : 1)
                .animation(.easeInOut(duration: 0.3), value: inFeed)
        }
        .frame(width: width, height: height)
        .focusScope(heroFocus)
        .task(id: "\(refreshPending):\(horizontalMoving):\(openingPlayback):\(playlistTitle != nil)") {
            guard refreshPending, !horizontalMoving, !openingPlayback, playlistTitle == nil else { return }
            await Task.yield()
            guard !Task.isCancelled, !horizontalMoving else { return }
            applyRefresh()
        }
        .onChange(of: page) { _, _ in
            progress.value = 0
        }
        .onChange(of: allowed) { _, value in if !value { stopTrailer() } }
        .onChange(of: musicPlaying) { _, playing in if playing { stopTrailer(); prepared = nil } }
        .task(id: page) {
            guard titles.count > 1 else { return }
            let pixels = max(width, height) * displayScale
            let neighbors = [(index + 1) % titles.count, (index + titles.count - 1) % titles.count]
            await withTaskGroup(of: Void.self) { group in
                for i in Set(neighbors) {
                    if let url = titles[i].backdropURL {
                        group.addTask { _ = await RemoteImageCache.shared.image(url, maxPixel: pixels) }
                    }
                }
            }
        }
        .task(id: cycleID) {
            stopTrailer()
            progress.value = 0
            guard allowed, let title = current else { return }
            await cycle(title)
        }
        .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime)) { notification in
            if let item = player?.currentItem, notification.object as? AVPlayerItem === item, allowed {
                finishTrailer()
            }
        }
        .fullScreenCover(item: $playlistTitle, onDismiss: { focus.wrappedValue = .list; resetCount += 1 }) { title in
            PlaylistPicker(title: title)
        }
        .onDisappear { stopTrailer(); playRequest?.cancel(); prepared = nil }
        .onReceive(PerfProbe.steps) { note in
            guard (note.userInfo?["step"] as? PerfProbe.Step) == .heroNext else { return }
            focus.wrappedValue = .next
            advance()
        }
    }

    private func window(_ title: Title, incoming: Bool) -> some View {
        HeroWindow(transition: transition, direction: direction, incoming: incoming,
                   moving: horizontalMoving, reduceMotion: reduceMotion, width: width, height: height) { imageX, textOpacity, textX, logoOpacity in
            slide(title, imageX: imageX, textOpacity: textOpacity, textX: textX, logoOpacity: logoOpacity)
        }
    }

    private func slide(_ title: Title, imageX: CGFloat, textOpacity: CGFloat, textX: CGFloat, logoOpacity: CGFloat) -> some View {
        let still = RemoteImage(url: title.backdropURL) { Color.clear }
        let shouldReduceMotion = reduceMotion
        return ZStack(alignment: .bottomLeading) {
            ZStack {
                ZStack {
                    if title.id == current?.id, let player {
                        InlineHeroVideo(player: player, fullCrop: true) { revealTrailer(player, for: title) }
                            .accessibilityHidden(true)
                            .allowsHitTesting(false)
                        still.opacity(showingTrailer ? 0 : 1)
                    } else {
                        still
                    }
                }
                .offset(x: imageX)

                if title.backdropURL != nil || showingTrailer {
                    LinearGradient(stops: [.init(color: Theme.heroLeftShade, location: 0), .init(color: .clear, location: 0.55)],
                                   startPoint: .leading, endPoint: .trailing)
                    LinearGradient(stops: [.init(color: Theme.heroBottomShade, location: 0), .init(color: .clear, location: 0.45)],
                                   startPoint: .bottom, endPoint: .top)
                }
            }
            .frame(width: width, height: height)
            .mask {
                LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .white, location: 0.24)],
                               startPoint: .bottom, endPoint: .top)
            }
            .visualEffect { content, geometry in
                let travel = max(0, -geometry.frame(in: .scrollView(axis: .vertical)).minY)
                let fraction = min(1, travel / max(1, geometry.size.height * 0.69))
                return content
                    .offset(y: shouldReduceMotion ? 0 : travel * 0.5)
                    .brightness(-0.18 * Double(fraction))
                    .opacity(1 - fraction)
            }
            metadata(title, logoOpacity: logoOpacity)
                .accessibilityHidden(title.id != current?.id)
                .padding(.leading, Theme.Spacing.screenH)
                .padding(.bottom, Theme.Spacing.heroControlsBottom)
                .offset(x: textX)
                .opacity(inFeed ? 0 : textOpacity)
                .animation(.easeInOut(duration: 0.3), value: inFeed)
                .environment(\.colorScheme, .dark)
        }
        .frame(width: width, height: height)
    }

    private func metadata(_ title: Title, logoOpacity: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            logo(title)
                .opacity(logoOpacity)
                .offset(y: reduceMotion ? 0 : 12 * (1 - logoOpacity))

            HStack(spacing: 10) {
                Text(title.metadata).lineLimit(1)
                if let certification = title.certification, !certification.isEmpty {
                    Text("·")
                    AgeBadge(value: certification)
                }
            }
            .font(Theme.Typography.heroMeta)
            .foregroundStyle(Theme.heroMeta)
            ratings(title)
            Text(title.overview)
                .font(Theme.Typography.heroOverview)
                .lineLimit(4)
                .foregroundStyle(Theme.heroOverview)
                .frame(maxWidth: 700, alignment: .leading)
                .padding(.top, 4)

            Color.clear.frame(height: 96).accessibilityHidden(true)
        }
        .frame(width: 820, alignment: .leading)
    }

    private func controls(_ title: Title?) -> some View {
            HStack(spacing: 20) {
                edgeTarget(advancing: false)
                Button { if !hasSource { stopTrailer(); openSources() } else if let title { play(title) } } label: {
                    Label(hasSource ? L("Play") : L("Add Source"), systemImage: hasSource ? "play.fill" : "link")
                        .padding(.horizontal, 12)
                }
                // Same system glass as the round buttons: only the focused one turns bright.
                .buttonStyle(.glass)
                .buttonBorderShape(.capsule)
                .focused(focus, equals: .play)
                .prefersDefaultFocus(true, in: heroFocus)
                .accessibilityIdentifier("hero.play")

                glassButton(symbol: title.map { savedToPlaylist($0) } == true ? "checkmark" : "plus", label: L("My List"), id: "hero.list",
                            focusValue: .list) { if let title { toggleList(title) } }
                glassButton(symbol: "info", label: L("Details"), id: "hero.info",
                            focusValue: .info) { if let title { stopTrailer(); openDetails(title) } }
                glassButton(symbol: "chevron.right", label: L("Next"), id: "hero.next",
                            focusValue: .next) { advance() }
                edgeTarget(advancing: true)
                Spacer(minLength: 0)
            }
            .padding(.leading, Theme.Spacing.screenH - 64)
            .frame(maxWidth: .infinity, alignment: .leading)
            .focusSection()
            .defaultFocus(focus, .play, priority: .userInitiated)
    }

    // UIKit view: reports whether focus came from the same button row, so leaving
    // the sidebar onto it never changes the slide. Keeps the normal focus sound.
    private func edgeTarget(advancing: Bool) -> some View {
        SilentSentinel(enabled: active && (focusedInHero || lastHeroFocus != nil) && titles.count > 1 && !inFeed) { fromRow in
            guard active else { return }
            if advancing {
                if fromRow && lastHeroFocus == .next && !horizontalMoving { advance(1) }
                focus.wrappedValue = .next
            } else {
                if fromRow && lastHeroFocus == .play && !horizontalMoving { advance(-1) }
                focus.wrappedValue = .play
            }
        }
        .frame(width: 2, height: 76)
        .frame(width: advancing ? 160 : 44, alignment: advancing ? .leading : .trailing)
        .accessibilityHidden(true)
    }

    /// Logos get the same area whatever their shape: a long thin wordmark is not
    /// blown up to full height and a stacked, tall one is not shrunk to a stamp.
    static func logoSize(aspect: Double?, area: Double = 100_000, maxW: Double = 760, maxH: Double = 230) -> CGSize {
        guard let aspect, aspect > 0 else { return CGSize(width: maxW, height: maxH * 0.87) }
        var w = (area * aspect).squareRoot(), h = w / aspect
        if w > maxW { w = maxW; h = w / aspect }
        if h > maxH { h = maxH; w = h * aspect }
        return CGSize(width: w, height: h)
    }

    private func logo(_ title: Title) -> some View {
        TitleLogoArtwork(title: title, font: Theme.Typography.logoFallbackHero,
                         imageSize: Self.logoSize(aspect: title.logoAspect))
            .foregroundStyle(Theme.heroText)
            .frame(width: 760, height: 230, alignment: .bottomLeading)
    }

    private func ratings(_ title: Title) -> some View {
        CatalogRatings(title: title, language: language)
            .foregroundStyle(Theme.heroText)
    }

    private func glassButton(symbol: String, label: String, id: String, focusValue: HomeFocus, action: @escaping () -> Void) -> some View {
        Button(action: { resetCount += 1; action() }) {
            Image(systemName: symbol).frame(width: 40, height: 40)
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .focused(focus, equals: focusValue)
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
    }

    private func toggleList(_ title: Title) {
        stopTrailer()
        playlistTitle = title
    }

    private func play(_ title: Title) {
        resetCount += 1
        stopTrailer()
        playRequest?.cancel()
        openingPlayback = true
        // Play must start the film itself (Kinopub / TorServer), never the trailer.
        // Until that playback exists in this screen it opens the title's details.
        playRequest = Task { @MainActor in
            defer { openingPlayback = false }
            guard !Task.isCancelled, active else { return }
            openDetails(title)
        }
    }

    private func preview(_ title: Title) async -> URL? {
        if fixtures { return nil }
        // New releases often have no trailer in the profile language yet: fall back
        // to English, as the shelf cards already do.
        return await TrailerResolver.shared.resolve(title, language: language, englishFallback: true)
    }

    private func advance(_ step: Int = 1) {
        guard titles.count > 1 else { resetCount += 1; return }
        if horizontalMoving { pendingMoves = [step]; return }
        stopTrailer()
        let next = (index + step + titles.count) % titles.count
        direction = CGFloat(step)
        targetIndex = next
        transition = 0
        horizontalMoving = true
        onTransition(true)
        let slow = fixtures && ProcessInfo.processInfo.arguments.contains("-UITestSlowTransition")
        let animation: Animation = reduceMotion ? .easeInOut(duration: 0.2) : .timingCurve(0.22, 0, 0.12, 1, duration: slow ? 4 : 0.9)
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(25))
            guard horizontalMoving, targetIndex == next else { return }
            withAnimation(animation, completionCriteria: .logicallyComplete) {
                transition = 1
            } completion: {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                page = titles[next].id
                targetIndex = nil
                transition = 0
                horizontalMoving = false
                progress.value = 0
            }
            if !pendingMoves.isEmpty {
                let step = pendingMoves.removeFirst()
                advance(step)
            } else {
                onTransition(false)
            }
            }
        }
    }

    private func finishTrailer() {
        guard !finishingTrailer, let video = player else { return }
        finishingTrailer = true
        withAnimation(.easeInOut(duration: 0.4), completionCriteria: .logicallyComplete) {
            showingTrailer = false
        } completion: {
            guard player === video else { return }
            stopTrailer()
            if allowed && titles.count > 1 { advance() }
        }
    }

    private static func makePlayer(_ url: URL) -> AVPlayer {
        // Pinned to the best landscape variant (1080p for most trailers): the adaptive
        // ladder often stayed on 720p for the whole short trailer.
        let item = HLSQualityFilter.playerItem(url, maximumQuality: true)
        item.preferredForwardBufferDuration = 4
        let video = AVPlayer(playerItem: item)
        video.automaticallyWaitsToMinimizeStalling = false
        video.volume = 0
        return video
    }

    private func takePrepared(_ id: String) -> AVPlayer? {
        guard let prepared, prepared.id == id else { return nil }
        self.prepared = nil
        return prepared.player
    }

    private func stopTrailer() {
        player?.pause()
        player = nil
        showingTrailer = false
        finishingTrailer = false
    }

    private func revealTrailer(_ video: AVPlayer, for title: Title) {
        guard allowed, !musicPlaying, player === video, current?.id == title.id, !showingTrailer, !finishingTrailer else { return }
        video.volume = PerfProbe.volume(0.35)
        withAnimation(.easeInOut(duration: 0.3)) { showingTrailer = true }
        Logger(subsystem: AppIdentity.bundleID, category: "catalog").notice("Hero trailer displayed: \(title.id, privacy: .public)")
        if PerfProbe.enabled {
            Task { @MainActor in
                for _ in 0..<8 {
                    guard let item = video.currentItem else { return }
                    let e = item.accessLog()?.events.last
                    print(String(format: "TRAILER %@ size=%.0fx%.0f indicated=%.0f observed=%.0f switches=%d",
                                 title.id, item.presentationSize.width, item.presentationSize.height,
                                 e?.indicatedBitrate ?? -1, e?.observedBitrate ?? -1, item.accessLog()?.events.count ?? 0))
                    try? await Task.sleep(for: .seconds(2))
                }
            }
        }
    }

    @MainActor private func cycle(_ title: Title) async {
        let started = Date()
        if !loggedAutoplay {
            Logger(subsystem: AppIdentity.bundleID, category: "catalog").notice("System video autoplay enabled: \(UIAccessibility.isVideoAutoplayEnabled, privacy: .public)")
            loggedAutoplay = true
        }
        let candidate = !musicPlaying && trailersEnabled && UIAccessibility.isVideoAutoplayEnabled ? await preview(title) : nil
        guard !Task.isCancelled, allowed else { return }
        if let candidate {
            // Buffer while the still is shown (the next slide's player is usually
            // prepared during the previous trailer), then start the moment it is ready.
            let video = takePrepared(title.id) ?? Self.makePlayer(candidate)
            while !Task.isCancelled && allowed && video.currentItem?.status == .unknown && Date().timeIntervalSince(started) < 6 {
                try? await Task.sleep(for: .milliseconds(50))
            }
            guard !Task.isCancelled, allowed, !musicPlaying else { return }
            player = video
            video.play()
            let playbackStarted = Date()
            while !Task.isCancelled && allowed && player === video &&
                    !showingTrailer && !finishingTrailer &&
                    video.currentItem?.status != .failed &&
                    Date().timeIntervalSince(playbackStarted) < 8 {
                try? await Task.sleep(for: .milliseconds(50))
            }
            guard !Task.isCancelled, allowed, player === video else { return }
            if !showingTrailer && !finishingTrailer {
                Logger(subsystem: AppIdentity.bundleID, category: "catalog").error("Hero trailer did not display: \(title.id, privacy: .public)")
            }
            if titles.count > 1 {
                let next = titles[(index + 1) % titles.count]
                if prepared?.id != next.id, let url = await preview(next), !Task.isCancelled {
                    prepared = (next.id, Self.makePlayer(url))
                }
            }
            var lastTime = -1.0
            var lastFrameAt = Date()
            while (showingTrailer || finishingTrailer) && !Task.isCancelled && allowed && player === video {
                let duration = video.currentItem?.duration.seconds ?? 0
                let seconds = video.currentTime().seconds
                if duration.isFinite && duration > 0 && seconds.isFinite {
                    progress.value = min(1, (2 + max(0, seconds)) / (duration + 2))
                } else {
                    progress.value = min(0.37, Date().timeIntervalSince(started) / 8)
                }
                if seconds.isFinite && seconds > lastTime {
                    lastTime = seconds
                    lastFrameAt = Date()
                }
                if video.currentItem?.status == .failed || Date().timeIntervalSince(lastFrameAt) > 10 { break }
                try? await Task.sleep(for: .milliseconds(100))
            }
            guard !Task.isCancelled, allowed, player === video else { return }
            stopTrailer()
            await TrailerResolver.shared.invalidate(title, language: language, url: candidate)
        }
        guard titles.count > 1 else { return }
        // No trailer (or it failed): show the still for 8 s counted from now, not
        // from the start of the trailer lookup, which can itself take seconds.
        let stillStarted = Date()
        while !Task.isCancelled && allowed {
            progress.value = min(1, Date().timeIntervalSince(stillStarted) / 8)
            if progress.value >= 1 { advance(); return }
            try? await Task.sleep(for: .milliseconds(100))
        }
    }
}

@Observable private final class HeroProgress {
    var value = 0.0
}

private struct HeroPageIndicator: View {
    let count: Int
    let selected: Int
    let progress: HeroProgress
    let fixtureProgress: Double?
    let reduceMotion: Bool

    var body: some View {
        PageIndicator(count: count, selected: selected, progress: fixtureProgress ?? progress.value,
                      reduceMotion: reduceMotion)
    }
}

struct InlineHeroVideo: UIViewRepresentable {
    let player: AVPlayer
    /// Small cards crop the bars completely (sharpness matters less there than in
    /// the fullscreen hero, which crops half and hides the rest under its shading).
    var fullCrop = false
    var onReady: (() -> Void)? = nil

    /// Trailers usually have black letterbox bars burned into a 16:9 frame. The
    /// surface samples decoded frames, finds the bars and zooms the video just
    /// enough to crop them (it starts at the common 2.39:1 crop and only zooms out).
    final class Surface: UIView {
        let playerLayer = AVPlayerLayer()
        var onReady: (() -> Void)?
        var fullCrop = false { didSet { if fullCrop != oldValue { apply(bar: bar, animated: false) } } }
        private var readiness: NSKeyValueObservation?
        private var output: AVPlayerItemVideoOutput?
        private var sampler: Timer?
        private var samples = 0
        private var bar: CGFloat = 0.128   // fraction of height per bar for 2.39:1 in 16:9
        private var scale: CGFloat = 1

        override init(frame: CGRect) {
            super.init(frame: frame)
            clipsToBounds = true
            layer.addSublayer(playerLayer)
            apply(bar: bar, animated: false)
        }
        required init?(coder: NSCoder) { fatalError() }

        override func layoutSubviews() {
            super.layoutSubviews()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            playerLayer.bounds = bounds
            playerLayer.position = CGPoint(x: bounds.midX, y: bounds.midY)
            CATransaction.commit()
        }

        func setPlayer(_ player: AVPlayer?) {
            guard playerLayer.player !== player else { return }
            readiness?.invalidate()
            readiness = nil
            sampler?.invalidate()
            sampler = nil
            if let output, let item = playerLayer.player?.currentItem, item.outputs.contains(output) { item.remove(output) }
            output = nil
            playerLayer.player = player
            guard let player else { return }
            bar = 0.128
            samples = 0
            apply(bar: bar, animated: false)
            if let item = player.currentItem {
                let video = AVPlayerItemVideoOutput(pixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
                item.add(video)
                output = video
                sampler = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated { self?.sample() }
                }
            }
            readiness = playerLayer.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak self, weak player] _, change in
                guard change.newValue == true else { return }
                DispatchQueue.main.async {
                    guard let self, let player, self.playerLayer.player === player else { return }
                    self.onReady?()
                }
            }
        }

        private func sample() {
            samples += 1
            guard samples <= 40, let output, let item = playerLayer.player?.currentItem else {
                sampler?.invalidate(); sampler = nil; return
            }
            guard let buffer = output.copyPixelBuffer(forItemTime: item.currentTime(), itemTimeForDisplay: nil),
                  let measured = Self.letterbox(buffer) else { return }
            if measured < bar - 0.004 {
                bar = measured
                apply(bar: bar, animated: true)
            }
        }

        private func apply(bar: CGFloat, animated: Bool) {
            // Crops half of each bar: the rest hides under the hero shading, and 1080p
            // trailers stay sharp (a full crop zoomed them 1.34x).
            let target = fullCrop ? min(1.4, max(1, 1 / max(0.5, 1 - 2 * bar)))
                                  : min(1.2, max(1, 1 / max(0.5, 1 - bar)))
            guard abs(target - scale) > 0.003 else { return }
            scale = target
            CATransaction.begin()
            CATransaction.setDisableActions(!animated)
            CATransaction.setAnimationDuration(0.5)
            playerLayer.setAffineTransform(CGAffineTransform(scaleX: target, y: target))
            CATransaction.commit()
        }

        /// Fraction of the frame height covered by the thinner of the two black bars,
        /// or nil when the frame is (nearly) all dark and says nothing.
        private static func letterbox(_ buffer: CVPixelBuffer) -> CGFloat? {
            CVPixelBufferLockBaseAddress(buffer, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
            guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
            let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
            let stride = CVPixelBufferGetBytesPerRow(buffer)
            let bytes = base.assumingMemoryBound(to: UInt8.self)
            func dark(_ y: Int) -> Bool {
                let row = bytes + y * stride
                var x = 0
                while x < width {
                    let p = row + x * 4
                    if max(p[0], p[1], p[2]) > 28 { return false }
                    x += 12
                }
                return true
            }
            var top = 0
            while top < height / 2 && dark(top) { top += 2 }
            var bottom = 0
            while bottom < height / 2 && dark(height - 1 - bottom) { bottom += 2 }
            guard top < height * 2 / 5, bottom < height * 2 / 5 else { return nil }
            return CGFloat(min(top, bottom)) / CGFloat(height)
        }
    }

    func makeUIView(context: Context) -> Surface {
        let view = Surface()
        view.playerLayer.videoGravity = .resizeAspectFill
        view.fullCrop = fullCrop
        view.onReady = onReady
        view.setPlayer(player)
        return view
    }

    func updateUIView(_ view: Surface, context: Context) {
        view.fullCrop = fullCrop
        view.onReady = onReady
        view.setPlayer(player)
    }

    static func dismantleUIView(_ view: Surface, coordinator: ()) {
        view.onReady = nil
        view.setPlayer(nil)
    }
}

struct SilentSentinel: UIViewRepresentable {
    let enabled: Bool
    /// Called with whether focus came from the same button row (not, e.g., the sidebar).
    let onFocus: (Bool) -> Void

    final class Sentinel: UIView {
        var enabled = false
        var onFocus: ((Bool) -> Void)?
        private var lastTrigger: CFTimeInterval = 0
        override var canBecomeFocused: Bool { enabled }
        // Focus never actually lands here: the move is refused, so the visible
        // button keeps focus (no blink of the › / Play button) and the row reacts.
        override func shouldUpdateFocus(in context: UIFocusUpdateContext) -> Bool {
            guard context.nextFocusedView === self else { return super.shouldUpdateFocus(in: context) }
            // Only a real left/right press counts, once per press: the engine also
            // asks during programmatic/system focus updates and swipe momentum, which
            // used to page through slides on its own.
            let now = CACurrentMediaTime()
            guard context.focusHeading.contains(.left) || context.focusHeading.contains(.right),
                  now - lastTrigger > 0.45 else { return false }
            lastTrigger = now
            var fromRow = false
            if let previous = context.previouslyFocusedItem, let window {
                let space = previous.parentFocusEnvironment?.focusItemContainer?.coordinateSpace ?? window
                let frame = space.convert(previous.frame, to: window)
                let mine = convert(bounds, to: window)
                fromRow = abs(frame.midY - mine.midY) < 60 && abs(frame.midX - mine.midX) < 400
            }
            let callback = onFocus
            DispatchQueue.main.async { callback?(fromRow) }
            return false
        }
    }

    func makeUIView(context: Context) -> Sentinel { Sentinel() }
    func updateUIView(_ view: Sentinel, context: Context) {
        view.enabled = enabled
        view.onFocus = onFocus
    }
}
