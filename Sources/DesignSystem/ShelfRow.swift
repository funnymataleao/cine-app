import SwiftUI
import AVKit
import UIKit
import Observation

struct ShelfRow<Card: View>: View {
    let title: String
    let items: [Title]
    @ViewBuilder var card: (Title) -> Card

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(Theme.Typography.shelfTitle)
                .foregroundStyle(.primary)
                .padding(.horizontal, Theme.Spacing.screenH)
                .accessibilityAddTraits(.isHeader)
            ScrollView(.horizontal) {
                LazyHStack(spacing: 40) {
                    ForEach(items, content: card)
                }
                .padding(.horizontal, Theme.Spacing.screenH)
                .padding(.top, 40)
                .padding(.bottom, 40)
            }
            .scrollClipDisabled()
            .scrollIndicators(.hidden)
        }
        .focusSection()
    }
}

struct HomeShelf: Identifiable, Decodable {
    enum Style: String, Decodable { case poster, landscape }
    let id: String
    let titleKey: String
    let style: Style
    let source: String
    var ranked: Bool { id == "top10" }

    static let all: [HomeShelf] = {
        guard let url = Bundle.main.url(forResource: "home-shelves", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([HomeShelf].self, from: data)) ?? []
    }()
}

struct LandscapeCard: View {
    let title: Title
    let language: AppLanguage
    let rank: Int?
    let fixtures: Bool
    let focused: Bool
    let allowsPreview: Bool
    var logo: ShelfHeaderModel? = nil
    let action: () -> Void
    @State private var player: AVPlayer?
    @State private var showingVideo = false
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Read when needed: no UserDefaults observer on every card.
    private var trailersEnabled: Bool { UserDefaults.standard.object(forKey: "cine.backgroundTrailers") as? Bool ?? true }

    private var shouldPlay: Bool {
        rank != nil && focused && allowsPreview && scenePhase == .active && !MusicPlayer.shared.isPlaying &&
            trailersEnabled && UIAccessibility.isVideoAutoplayEnabled && !reduceMotion && !fixtures
    }

    var body: some View {
        let _ = CineRenderTrace.log("LandscapeCard")
        Button(action: action) {
            ZStack {
                if let player {
                    InlineHeroVideo(player: player, fullCrop: true) {
                        guard shouldPlay, self.player === player else { return }
                        player.volume = PerfProbe.volume(0.35)
                        withAnimation(.easeInOut(duration: 0.4)) { showingVideo = true }
                    }
                    .accessibilityHidden(true)
                    .allowsHitTesting(false)
                }
                RemoteImage(url: title.backdropURL?.tmdbImage(size: "w780"), size: rank == nil ? CGSize(width: 480, height: 270) : Theme.Size.rankedCard) {
                    Rectangle().fill(Theme.posterPlaceholder)
                }
                .opacity(showingVideo ? 0 : 1)
                LinearGradient(colors: [.clear, Theme.heroBottomShade], startPoint: .center, endPoint: .bottom)
                HStack(alignment: .bottom, spacing: 12) {
                    if let rank {
                        Text(String(rank))
                            .font(Theme.Typography.rank)
                            .foregroundStyle(Theme.heroText)
                            .shadow(color: .black.opacity(0.6), radius: 6)
                            .accessibilityHidden(true)
                    }
                    Spacer(minLength: 0)
                    TitleLogoArtwork(title: logo?.title ?? title,
                                     font: Theme.Typography.logoFallbackCard, alignment: .bottomTrailing,
                                     imageSize: CGSize(width: rank == nil ? 230 : 276, height: rank == nil ? 60 : 72),
                                     imageVariant: "w300", lookupEnabled: logo == nil)
                    .frame(width: rank == nil ? 230 : 276, height: rank == nil ? 100 : 112)
                    .flipsForRightToLeftLayoutDirection(false)
                    .foregroundStyle(Theme.heroText)
                }
                .padding(20)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            }
            .frame(width: rank == nil ? 480 : Theme.Size.rankedCard.width, height: rank == nil ? 270 : Theme.Size.rankedCard.height)
            .clipShape(.rect(cornerRadius: 16, style: .continuous))
            .cardDepth(cornerRadius: 16)
            .contentShape(.hoverEffect, .rect(cornerRadius: 16, style: .continuous))
            .hoverEffect(.highlight, isEnabled: !MusicPerfOptions.off("hover"))
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(title.name)
        .task(id: shouldPlay) {
            stopPreview()
            guard shouldPlay else { return }
            try? await Task.sleep(for: .milliseconds(1500))
            guard !Task.isCancelled, shouldPlay,
                  let url = await TrailerResolver.shared.resolve(title, language: language, englishFallback: true),
                  !Task.isCancelled, shouldPlay else { return }
            let video = AVPlayer(playerItem: HLSQualityFilter.playerItem(url))
            // With sound, like the hero; silent until the frame fades in.
            video.volume = 0
            player = video
            video.play()
            let start = Date()
            while !Task.isCancelled && shouldPlay && player === video && !showingVideo && Date().timeIntervalSince(start) < 8 {
                if video.currentItem?.status == .failed { break }
                try? await Task.sleep(for: .milliseconds(50))
            }
            if !showingVideo && player === video { stopPreview() }
        }
        .onChange(of: shouldPlay) { _, value in if !value { stopPreview() } }
        .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime)) { notification in
            if let item = player?.currentItem, notification.object as? AVPlayerItem === item { stopPreview() }
        }
        .onDisappear { stopPreview() }
    }

    private func stopPreview() {
        player?.pause()
        player = nil
        showingVideo = false
    }

}

extension URL {
    func tmdbImage(size: String) -> URL {
        guard host == "image.tmdb.org", var components = URLComponents(url: self, resolvingAgainstBaseURL: false) else { return self }
        let segments = components.path.split(separator: "/")
        guard segments.count == 4, segments[0] == "t", segments[1] == "p" else { return self }
        components.path = "/t/p/\(size)/\(segments[3])"
        return components.url ?? self
    }
}

@MainActor @Observable final class ShelfHeaderModel {
    var title: Title?
    init(title: Title? = nil) { self.title = title }
}

@MainActor final class ShelfHeaders {
    private var models: [String: ShelfHeaderModel] = [:]
    var enrichment: Task<Void, Never>?
    var detailsCache: [String: Title] = [:]
    private var logos: [String: ShelfHeaderModel] = [:]
    private var logoTask: Task<Void, Never>?
    private var logoGeneration = UUID()
    func logo(_ title: Title) -> ShelfHeaderModel {
        if let model = logos[title.id] { return model }
        let model = ShelfHeaderModel()
        logos[title.id] = model
        return model
    }
    func prefetchLogos(_ titles: [Title], around index: Int, language: AppLanguage, replacing: Bool = true) {
        if !replacing && logoTask != nil { return }
        let previous = logoTask
        previous?.cancel()
        let generation = UUID()
        logoGeneration = generation
        let lower = max(0, index - 4), upper = min(titles.count, index + 5)
        guard lower < upper else { return }
        let candidates = titles[lower..<upper].filter { $0.logoURL == nil && !$0.logoMetadataResolved && logo($0).title == nil }
        guard !candidates.isEmpty else {
            logoTask = Task {
                await previous?.value
                if logoGeneration == generation { logoTask = nil }
            }
            return
        }
        logoTask = Task {
            defer { if logoGeneration == generation { logoTask = nil } }
            try? await Task.sleep(for: .milliseconds(400))
            await previous?.value
            guard !Task.isCancelled else { return }
            for start in stride(from: 0, to: candidates.count, by: 3) {
                guard !Task.isCancelled else { return }
                let batch = candidates[start..<min(start + 3, candidates.count)]
                await withTaskGroup(of: (Title, Title?).self) { group in
                    for title in batch {
                        group.addTask { (title, try? await TMDBClient(language: language).details(title)) }
                    }
                    for await (original, enriched) in group {
                        guard !Task.isCancelled else { continue }
                        if let enriched { logo(original).title = enriched }
                    }
                }
            }
        }
    }
    func stopLogoPrefetch() { logoTask?.cancel() }
    func model(_ id: String, initial: Title? = nil) -> ShelfHeaderModel {
        if let model = models[id] { return model }
        let model = ShelfHeaderModel(title: initial)
        models[id] = model
        return model
    }
    func reset() {
        enrichment?.cancel()
        logoTask?.cancel()
        for model in logos.values { model.title = nil }
        logos.removeAll()
        for model in models.values { model.title = nil }
    }
}

struct FocusInfoHeader: View {
    @Environment(\.colorScheme) private var colorScheme
    let model: ShelfHeaderModel
    let language: AppLanguage
    var shelfID: String = ""

    var body: some View {
        let _ = CineRenderTrace.log("FocusInfoHeader")
        ZStack(alignment: .topLeading) {
            if let title = model.title {
                // Same type scale as the hero: logo, meta, ratings on their own line,
                // a dimmed four-line overview.
                VStack(alignment: .leading, spacing: 10) {
                    TitleLogoArtwork(title: title, font: Theme.Typography.logoFallbackShelf,
                                     whiteLogo: colorScheme == .dark,
                                     imageSize: HeroCarousel.logoSize(aspect: title.logoAspect, area: 80_000, maxW: 700, maxH: 190))
                    .frame(width: 1000, height: 190, alignment: .bottomLeading)
                    .padding(.bottom, 4)
                    HStack(spacing: 10) {
                        Text(title.metadata).lineLimit(1)
                        if let rating = title.certification, !rating.isEmpty {
                            Text("·")
                            AgeBadge(value: rating)
                        }
                    }
                    .font(Theme.Typography.shelfMeta)
                    .frame(height: 36, alignment: .leading)
                    .accessibilityIdentifier("shelf.metadata." + shelfID)
                    // Same ratings row as the hero.
                    CatalogRatings(title: title, language: language)
                        .fixedSize(horizontal: true, vertical: false)
                    Text(title.overview)
                        .font(Theme.Typography.shelfOverview)
                        .foregroundStyle(.secondary)
                        .lineLimit(5)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: 1160, alignment: .leading)
                        .accessibilityIdentifier("shelf.overview." + shelfID)
                }
                // Updated in place: a new identity per swipe rebuilt the whole header
                // (logo lookup, ratings, overview) and drew two copies during a fade.
                .geometryGroup()
            }
        }
        .frame(width: 1200, height: Theme.Spacing.shelfInfoHeight, alignment: .topLeading)
        .clipped()
        .padding(.horizontal, Theme.Spacing.screenH)
        .accessibilityIdentifier("shelf.header")
        .accessibilityValue(model.title?.id ?? "")
    }
}

extension Title {
    var metadata: String {
        var items = [L(kind == .movie ? "Movie" : "TV Show")]
        if let year { items.append(String(year)) }
        items += genres.prefix(2).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        items += countries
        if let runtime {
            items.append(runtime >= 60 ? L("%ld h %ld min", runtime / 60, runtime % 60) : L("%ld min", runtime))
        } else if let seasons {
            items.append(L(seasons == 1 ? "%ld Season" : "%ld Seasons", seasons))
        }
        return items.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }
}

struct ShelfSkeleton: View {
    let shelf: HomeShelf
    let reduceMotion: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.shelfHeader) {
            Text(L(shelf.titleKey)).font(Theme.Typography.shelfTitle)
            if !shelf.ranked {
                Color.clear.frame(height: Theme.Spacing.shelfInfoHeight)
            }
            HStack(spacing: shelf.ranked ? 30 : 40) {
                ForEach(0..<6) { _ in
                    // Static: ~25 endlessly pulsing glass placeholders kept the GPU busy
                    // every frame of the feed.
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(Theme.posterPlaceholder.opacity(0.4))
                        .frame(width: shelf.ranked ? Theme.Size.rankedCard.width : shelf.style == .landscape ? 480 : 260,
                               height: shelf.ranked ? Theme.Size.rankedCard.height : shelf.style == .landscape ? 270 : 390)
                }
            }
            // Six placeholder cards are wider than the screen (3240 pt for landscape).
            // Unconstrained, that ideal width became the whole feed's width, so every
            // shelf's horizontal scroll view was 3240 pt wide and stopped short.
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, Theme.Spacing.screenH)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityHidden(true)
    }
}

enum CineRenderTrace {
    static func log(_ name: String) {
        PerfProbe.count("body." + name)
        #if DEBUG
        if ProcessInfo.processInfo.environment["CINE_RENDER_TRACE"] == "1" { print("RENDER \(name)") }
        #endif
    }
}

/// Carries Home focus moves from the FocusState owner (RootView) to HomeView
/// without rebuilding HomeView. Not observable on purpose.
@MainActor final class HomeFocusRelay {
    var handler: ((HomeFocus?, HomeFocus?) -> Void)?
}

/// Owns the FocusState read, so observing horizontal focus does not invalidate
/// the parent HomeView or the hero's artwork tree.
struct HomeFocusObserver: View {
    @FocusState.Binding var focus: HomeFocus?
    let changed: (HomeFocus?, HomeFocus?) -> Void
    var body: some View {
        Color.clear.frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onChange(of: focus, initial: true) { old, new in changed(old, new) }
    }
}

/// Holds `@Environment(\.resetFocus)` in a tiny view of its own. Measured on
/// Office: a view reading that environment value is re-evaluated on every focus
/// move in the app; in MusicView and the navigation rail that was the whole
/// page 3 times per swipe.
struct FocusResetOnRequest: View {
    let trigger: Int
    let scope: Namespace.ID
    var onAppear = false
    @Environment(\.resetFocus) private var resetFocus
    var body: some View {
        Color.clear.frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onAppear { if onAppear { resetFocus(in: scope) } }
            .onChange(of: trigger) { _, _ in resetFocus(in: scope) }
    }
}
