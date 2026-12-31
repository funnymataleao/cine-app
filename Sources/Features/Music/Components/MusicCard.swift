import SwiftUI
import CoreImage
import UIKit

/// DEBUG-only switches for single-variable frame pacing experiments.
enum MusicPerfOptions {
    static let disabled: Set<String> = {
        #if DEBUG
        return Set((ProcessInfo.processInfo.environment["CINE_PERF_OFF"] ?? "").split(separator: ",").map(String.init))
        #else
        return []
        #endif
    }()
    static func off(_ name: String) -> Bool { disabled.contains(name) }
    /// Rows build only the cards near the screen. Measured on Office: Home
    /// 51–54 -> 58–60 fps, Music 50–51 -> 56–58 fps. CINE_PERF_OFF=lazy for the old eager rows.
    static let lazyRows = !off("lazy")
    static var previewLimit: Int { off("lazy") ? 12 : MusicCatalogMatch.shelfPreviewLimit }
}

struct MusicCard: View {
    let item: MusicItem
    let action: () -> Void
    private var widescreen = false
    private var customWidth: CGFloat?
    private var fixedCaption = false
    private var externalFocus: FocusState<String?>.Binding?
    private var focusKey: String?
    private var feedFocus: MusicFeedFocusMemory?
    private var feedKey: String?
    private var onDisk: Bool?
    private var accessibilityID: String?
    private var linkLanguage: AppLanguage = .en
    private var openRelated: ((MusicItem) -> Void)?
    private var removeRelated: (() -> Void)?
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.musicArtworkActive) private var artworkActive
    private var onCardFocused: (() async -> Void)?
    @State private var focusPrefetch: Task<Void, Never>?

    init(item: MusicItem, action: @escaping () -> Void) {
        self.item = item
        self.action = action
    }

    private var cardFocused: Bool {
        if let externalFocus, let focusKey { return externalFocus.wrappedValue == focusKey }
        return focused
    }

    private var hasTrackMenu: Bool {
        openRelated != nil && [.song, .video, .album, .single].contains(item.kind)
    }

    func withTrackLinks(language: AppLanguage, open: @escaping (MusicItem) -> Void,
                        remove: (() -> Void)? = nil) -> MusicCard {
        var card = self
        card.linkLanguage = language
        card.openRelated = open
        card.removeRelated = remove
        return card
    }

    func videoPreview() -> MusicCard {
        var card = self
        card.widescreen = true
        return card
    }

    func artistShelfSize(width: CGFloat, widescreen: Bool) -> MusicCard {
        var card = self
        card.customWidth = width
        card.widescreen = widescreen
        return card
    }
    func fixedCatalogCaption() -> MusicCard {
        var card = self; card.fixedCaption = true; return card
    }
    func withFeedFocus(_ memory: MusicFeedFocusMemory, key: String) -> MusicCard {
        var card = self
        card.feedFocus = memory
        card.feedKey = key
        return card
    }
    func withDiskPresence(_ value: Bool) -> MusicCard {
        var card = self
        card.onDisk = value
        return card
    }
    func withExternalFocus(_ binding: FocusState<String?>.Binding, key: String) -> MusicCard {
        var card = self
        card.externalFocus = binding
        card.focusKey = key
        return card
    }
    func withAccessibilityID(_ identifier: String) -> MusicCard {
        var card = self
        card.accessibilityID = identifier
        return card
    }
    func onCardFocus(_ action: @escaping () async -> Void) -> MusicCard {
        var card = self
        card.onCardFocused = action
        return card
    }
    private var cardWidth: CGFloat { customWidth ?? (widescreen ? 416 : 260) }
    private var cardHeight: CGFloat { widescreen ? cardWidth * 9 / 16 : cardWidth }

    @ViewBuilder private var preview: some View {
        if MusicPerfOptions.off("art") {
            Theme.posterPlaceholder
        } else if widescreen {
            // Use the source video artwork verbatim. Never enter MusicCoverLookup.
            RemoteImage(url: item.thumbnail, fit: .fill, maxPixelOverride: 800,
                        loadEnabled: artworkActive, size: CGSize(width: cardWidth, height: cardHeight)) {
                MusicArtworkPlaceholder(side: cardHeight)
            }
        } else {
            MusicArtwork(item: item, size: 520, deferOffscreen: true, displaySize: CGSize(width: cardWidth, height: cardHeight))
        }
    }

    @ViewBuilder private var coverButton: some View {
        if let externalFocus, let focusKey {
            rawCoverButton.focused(externalFocus, equals: focusKey)
                .onChange(of: externalFocus.wrappedValue) { _, value in
                    updatePrefetch(value == focusKey)
                }
        } else {
            rawCoverButton.focused($focused)
                .onChange(of: focused) { _, value in
                    if value, let feedKey { feedFocus?.remember(feedKey) }
                    updatePrefetch(value)
                }
                .onReceive(NotificationCenter.default.publisher(for: MusicFeedFocusMemory.restoreNotification)) { note in
                    guard let feedFocus, note.object as? MusicFeedFocusMemory === feedFocus,
                          let feedKey, feedFocus.targetID == feedKey else { return }
                    focused = true
                }
                .onAppear {
                    if let feedFocus, let feedKey, feedFocus.restoring && feedFocus.targetID == feedKey {
                        focused = true
                    }
                }
        }
    }
    private func updatePrefetch(_ isFocused: Bool) {
        focusPrefetch?.cancel()
        focusPrefetch = nil
        guard !MusicPerfOptions.off("prefetch"), isFocused, artworkActive, let onCardFocused else { return }
        focusPrefetch = Task(priority: .utility) { await onCardFocused() }
    }

    @ViewBuilder private var shapedPreview: some View {
        if item.kind == .artist {
            preview.frame(width: cardWidth, height: cardHeight)
                .clipShape(Circle())
                .contentShape(Circle())
        } else {
        let cover = preview
            .frame(width: cardWidth, height: cardHeight)
            .clipShape(.rect(cornerRadius: 20, style: .continuous))
            .contentShape(.rect(cornerRadius: 20, style: .continuous))
        if MusicPerfOptions.off("depth") { cover }
        else { cover.cardDepth(cornerRadius: 20) }
        }
    }

    @ViewBuilder private var styledCoverButton: some View {
        if item.kind == .artist {
            // Round portrait with the same native 3D tilt and light as the
            // film posters (hover effect), no platter or ring behind it.
            Button(action: action) {
                MusicRoundTilt { shapedPreview }
            }
            // No platter: a borderless button draws a grey square behind a circle.
            .buttonStyle(LabelOnlyButtonStyle())
        } else if MusicPerfOptions.off("hover") {
            Button(action: action) { shapedPreview }.buttonStyle(.card)
        } else {
            Button(action: action) {
                shapedPreview
                    .contentShape(.hoverEffect, .rect(cornerRadius: 20, style: .continuous))
                    .hoverEffect(.highlight, isEnabled: !MusicPerfOptions.off("hover"))
            }.buttonStyle(.borderless)
        }
    }

    private var rawCoverButton: some View {
        styledCoverButton
        .accessibilityLabel(item.title + ", " + item.subtitle)
        .accessibilityValue(item.kind.rawValue)
        .accessibilityIdentifier(accessibilityID ?? ("music.item." + item.id))
    }

    /// Albums read «Artist · Year» (board 7); tracks show the artist.
    private var captionSubtitle: String {
        if item.kind == .song || item.kind == .video { return MusicCatalogMatch.artist(item) }
        guard item.kind == .album || item.kind == .single else { return item.subtitle }
        let artist = MusicCatalogMatch.artist(item)
        let year = item.subtitle.split(whereSeparator: { !$0.isNumber })
            .first { $0.count == 4 && ($0.hasPrefix("19") || $0.hasPrefix("20")) }
        let name = artist.isEmpty ? (fixedCaption ? L("Unknown artist") : "") : artist
        return [name, year.map(String.init) ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    var body: some View {
        let _ = CineRenderTrace.log("MusicCard")
        VStack(alignment: .leading, spacing: 0) {
            if !MusicPerfOptions.off("menu"), let openRelated, hasTrackMenu {
                // Keep standard cover focus. The dialog has no lifted preview.
                coverButton.musicTrackLinks(item, language: linkLanguage,
                                            open: openRelated, remove: removeRelated, restore: {
                    if let externalFocus, let focusKey { externalFocus.wrappedValue = focusKey }
                    else { focused = true }
                })
            } else {
                coverButton
            }
            if !MusicPerfOptions.off("text") {
            if item.kind == .artist {
                // Board Main: name, then «N albums» when known; no «…».
                VStack(spacing: 4) {
                    FixedMarquee(text: item.title, width: cardWidth, style: .title, active: cardFocused, alignment: .center)
                        .font(Theme.Typography.detailItemTitle)
                    if !item.subtitle.isEmpty {
                        FixedMarquee(text: item.subtitle, width: cardWidth, style: .subtitle, active: cardFocused, alignment: .center)
                            .font(Theme.Typography.detailItemMeta)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(width: cardWidth, height: 70, alignment: .top)
                .padding(.top, 24)
            } else {
            VStack(alignment: .leading, spacing: 4) {
                FixedMarquee(text: fixedCaption && item.title.isEmpty ? L("Untitled") : item.title, width: cardWidth, style: .title, active: cardFocused)
                    .font(Theme.Typography.detailItemTitle)
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    let disk = onDisk ?? MusicDiskIndex.shared.contains(item)
                    if disk { MusicDiskGlyph() }
                    FixedMarquee(text: captionSubtitle, width: cardWidth - (disk ? 30 : 0), style: .subtitle, active: cardFocused)
                }
                .font(Theme.Typography.detailItemMeta)
                .foregroundStyle(.secondary)
            }
            .frame(height: fixedCaption ? 70 : nil, alignment: .topLeading)
            .padding(.top, 30)
            }
            }
        }
        .frame(width: cardWidth, alignment: .leading)
        .onDisappear { focusPrefetch?.cancel() }
        .onChange(of: artworkActive) { _, active in
            if !active { focusPrefetch?.cancel() }
        }
    }
}

/// The film posters' 3D tilt and light for a round portrait. tvOS draws the
/// hover platter as a square, so the effect is clipped back to the circle and
/// the lift (scale + shadow) is applied around it.
struct MusicRoundTilt<Content: View>: View {
    @ViewBuilder let content: () -> Content
    @Environment(\.isFocused) private var focused
    var body: some View {
        content()
            .hoverEffect(.highlight, isEnabled: !MusicPerfOptions.off("hover"))
            .clipShape(Circle())
            .scaleEffect(focused ? 1.1 : 1)
            .cachedArtworkShadow(corner: .greatestFiniteMagnitude, opacity: focused ? 0.4 : 0.14, radius: focused ? 22 : 8, y: focused ? 16 : 4)
            .animation(.spring(response: 0.3, dampingFraction: 0.8), value: focused)
    }
}

private struct MusicArtworkActiveKey: EnvironmentKey {
    static let defaultValue = true
}
extension EnvironmentValues {
    var musicArtworkActive: Bool {
        get { self[MusicArtworkActiveKey.self] }
        set { self[MusicArtworkActiveKey.self] = newValue }
    }
}

/// Stable artwork selection: a visible tile never launches a catalogue search.
enum MusicCoverPrefetch {
    static func artwork(_ item: MusicItem) -> MusicItem {
        MusicCatalogMatch.isMusicCover(item) ? item : (MusicCoverCache.shared.lookup(item) ?? item)
    }
    static func url(_ item: MusicItem, widescreen: Bool = false) -> URL? {
        if widescreen { return item.thumbnail }
        let cover = artwork(item)
        if (item.kind == .song || item.kind == .video) && !MusicCatalogMatch.isMusicCover(cover) {
            return cover.thumbnail
        }
        return cover.artwork(size: 640)
    }
    static func prefetch(_ items: [MusicItem], widescreen: Bool = false) async {
        let urls = Set(items.compactMap { url($0, widescreen: widescreen) })
        await withTaskGroup(of: Void.self) { group in
            for url in urls {
                guard !Task.isCancelled else { break }
                group.addTask(priority: .utility) {
                    guard !Task.isCancelled else { return }
                    _ = await RemoteImageCache.shared.image(url, maxPixel: 520)
                }
            }
        }
    }
    static func enrich(_ items: [MusicItem]) async {
        let candidates = items.filter {
            ($0.kind == .song || $0.kind == .video) && !MusicCatalogMatch.isMusicCover($0) &&
            MusicCoverCache.shared.lookup($0) == nil && !$0.id.hasPrefix("fixture-") &&
            !MusicCatalog.isCatalog($0) && !MusicServerLibrary.isDisk($0)
        }
        guard !candidates.isEmpty else { return }
        _ = await MusicCoverLookup.shared.enrichPrefix(candidates, limit: candidates.count)
    }
}

struct MusicArtwork: View {
    let item: MusicItem
    let size: Int
    var deferOffscreen = true
    var displaySize: CGSize?
    @Environment(\.musicArtworkActive) private var artworkActive
    @State private var cover: MusicItem
    @State private var failedURL: URL?
    @State private var catalogURL: URL?

    init(item: MusicItem, size: Int, deferOffscreen: Bool = true, displaySize: CGSize? = nil) {
        self.item = item
        self.size = size
        self.deferOffscreen = deferOffscreen
        self.displaySize = displaySize
        _cover = State(initialValue: MusicCoverPrefetch.artwork(item))
    }

    private var preferredURL: URL? {
        if item.kind == .artist { return catalogURL }
        return catalogURL ?? MusicCoverPrefetch.url(cover)
    }

    private struct ArtworkRequest: Hashable {
        let item: MusicItem
        let failed: URL?
        let active: Bool
    }

    var body: some View {
        RemoteImage(url: preferredURL == failedURL ? nil : preferredURL,
                    fit: .fill, maxPixelOverride: CGFloat(size), loadEnabled: artworkActive,
                    onFailure: {
                        if failedURL == nil { failedURL = preferredURL }
                        else { MusicArtworkGate.shared.reportMissing(item) }
                    }, size: displaySize) {
            if item.kind == .artist {
                ZStack {
                    Circle().fill(.white.opacity(0.08))
                    Image(systemName: "person.crop.circle")
                        .font(Theme.Typography.shelfTitle)
                        .foregroundStyle(.secondary)
                }
            } else { MusicArtworkPlaceholder(side: CGFloat(size) / 2) }
        }
        .task(id: ArtworkRequest(item: item, failed: failedURL, active: artworkActive)) {
            guard artworkActive, preferredURL == nil || failedURL != nil else { return }
            let url = await MusicCatalogArtwork.shared.displayArtwork(item, language: Localizer.language, ignoring: failedURL)
            guard !Task.isCancelled else { return }
            if url != failedURL { catalogURL = url }
            // No picture anywhere: the item leaves Music instead of showing a placeholder.
            if url == nil || url == failedURL { MusicArtworkGate.shared.reportMissing(item) }
            else { MusicArtworkGate.shared.reportFound(item) }
        }
        .onChange(of: item) { _, _ in
            failedURL = nil
            catalogURL = nil
            cover = MusicCoverPrefetch.artwork(item)
        }
    }
}

/// Prefetch work belongs to the shelf, not to the individual artwork.
private struct MusicShelfPrefetchModifier: ViewModifier {
    let items: [MusicItem]
    let widescreen: Bool
    @Environment(\.musicArtworkActive) private var active
    @State private var work: Task<Void, Never>?
    @State private var visible = true
    @State private var mounted = false

    private func start() {
        work?.cancel()
        guard !MusicPerfOptions.off("prefetch"), mounted, active, visible else { return }
        work = Task(priority: .utility) {
            await MusicCoverPrefetch.prefetch(Array(items.prefix(8)), widescreen: widescreen)
            guard !Task.isCancelled, !widescreen else { return }
            // Let the first images and focus animations settle before catalogue matching.
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            await MusicCoverPrefetch.enrich(Array(items.prefix(MusicCatalogMatch.shelfPreviewLimit)))
        }
    }

    func body(content: Content) -> some View {
        content
            .onAppear { mounted = true; start() }
            .onDisappear { mounted = false; work?.cancel() }
            .onScrollVisibilityChange(threshold: 0.01) { value in
                visible = value
                if value { start() } else { work?.cancel() }
            }
            .onChange(of: items.prefix(8).map(\.id)) { _, _ in start() }
            .onChange(of: active) { _, _ in start() }
    }
}

extension View {
    func musicShelfPrefetch(_ items: [MusicItem], widescreen: Bool = false) -> some View {
        modifier(MusicShelfPrefetchModifier(items: items, widescreen: widescreen))
    }
}

/// A fixed-size placeholder; no live material, geometry pass or shadow.
struct MusicArtworkPlaceholder: View {
    var side: CGFloat = 260
    @ViewBuilder var body: some View {
        #if DEBUG
        if MusicPerfOptions.off("old-placeholder") {
            GeometryReader { geometry in
                let side = min(geometry.size.width, geometry.size.height)
                let shape = RoundedRectangle(cornerRadius: min(20, side * 0.14), style: .continuous)
                ZStack {
                    shape.fill(.white.opacity(0.09))
                    shape.strokeBorder(.white.opacity(0.13), lineWidth: 1)
                    Image(systemName: "headphones")
                        .font(Theme.Typography.perfLegacyMusicPlaceholder(side: side))
                        .foregroundStyle(.white.opacity(0.82))
                        .shadow(color: .black.opacity(0.16), radius: 3, y: 1)
                }
                .frame(width: geometry.size.width, height: geometry.size.height)
            }.accessibilityHidden(true)
        } else { fixedPlaceholder }
        #else
        fixedPlaceholder
        #endif
    }
    @ViewBuilder private var fixedPlaceholder: some View {
        let shape = RoundedRectangle(cornerRadius: min(20, side * 0.14), style: .continuous)
        ZStack {
            shape.fill(.white.opacity(0.09))
            shape.strokeBorder(.white.opacity(0.13), lineWidth: 1)
            Image(systemName: "headphones")
                .resizable()
                .scaledToFit()
                .frame(width: side * 0.34, height: side * 0.34)
                .foregroundStyle(.white.opacity(0.82))
        }
        .accessibilityHidden(true)
    }
}

/// Generate a tiny blurred texture off the main actor once per track. The
/// full-screen player only scales the cached texture, never blurs a 4K layer.
private actor MusicBackdropCache {
    static let shared = MusicBackdropCache()
    private let images = NSCache<NSString, UIImage>()
    // Initialize Core Image only on the first uncached player backdrop render.
    private lazy var context = CIContext(options: [.cacheIntermediates: false])

    func image(for item: MusicItem, banner: Bool = false) async -> UIImage? {
        let key = (item.id + (banner ? "|banner" : "")) as NSString
        if let hit = images.object(forKey: key) { return hit }
        let preferred = MusicCoverPrefetch.url(item)
        guard let url = preferred ?? item.thumbnail else { return nil }
        var entry = await RemoteImageCache.shared.image(url, maxPixel: 400)
        if entry == nil, let fallback = item.thumbnail, fallback != url {
            entry = await RemoteImageCache.shared.image(fallback, maxPixel: 400)
        }
        guard !Task.isCancelled, let cg = entry?.image.cgImage else { return nil }
        if let hit = images.object(forKey: key) { return hit }
        let input = CIImage(cgImage: cg)
        let factor = 128 / max(input.extent.width, input.extent.height)
        let small = input.transformed(by: CGAffineTransform(scaleX: factor, y: factor))
        let base = banner ? small.applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 1.3]) : small
        let blurred = base.clampedToExtent()
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: banner ? 6.5 : 10.0])
            .cropped(to: small.extent)
        guard let output = context.createCGImage(blurred, from: small.extent) else { return nil }
        let image = UIImage(cgImage: output)
        images.countLimit = 64
        images.setObject(image, forKey: key)
        return image
    }
}

struct MusicBannerBackdrop: View {
    let item: MusicItem
    @State private var texture: UIImage?
    @State private var textureID: String?
    var body: some View {
        GeometryReader { geometry in
            if let texture, textureID == item.id {
                Image(uiImage: texture).resizable().scaledToFill()
                    .frame(width: geometry.size.width, height: geometry.size.height)
                    .clipped()
            }
        }
        .task(id: item.id) {
            let image = await MusicBackdropCache.shared.image(for: item, banner: true)
            guard !Task.isCancelled else { return }
            texture = image
            textureID = item.id
        }
    }
}

struct MusicPlayerBackdrop: View {
    let item: MusicItem
    @State private var texture: UIImage?
    @State private var textureID: String?
    var body: some View {
        ZStack {
            Color(white: 0.10)
            if let texture, textureID == item.id {
                GeometryReader { geometry in
                    Image(uiImage: texture)
                        .resizable()
                        .scaledToFill()
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .clipped()
                }
                .opacity(0.8)
            }
            Color.black.opacity(0.64)
        }
        .task(id: item.id) {
            // This view is mounted only in the full-screen player. Let its
            // initial presentation settle before initializing the blur cache.
            // Closing the player or changing tracks cancels the deferred work.
            do { try await Task.sleep(for: .milliseconds(150)) }
            catch { return }
            guard !Task.isCancelled else { return }
            let image = await MusicBackdropCache.shared.image(for: item)
            guard !Task.isCancelled else { return }
            texture = image
            textureID = item.id
        }
    }
}

/// A profile-scoped request handled by the single full-screen overlay.
struct MusicMenuRequest {
    let item: MusicItem
    let language: AppLanguage
    let open: (MusicItem) -> Void
    let remove: (() -> Void)?
    var restore: (() -> Void)? = nil
}

/// A stable object, not a closure: the overlay that installs it owns @FocusState
/// and is re-evaluated on every focus move, and a new closure each time
/// invalidated every reader (MusicView and every card) about 3 times per swipe.
@MainActor final class MusicMenuPresenter {
    var handler: ((MusicMenuRequest) -> Void)?
    func callAsFunction(_ request: MusicMenuRequest) { handler?(request) }
}

private struct MusicMenuRequestKey: EnvironmentKey {
    static let defaultValue: MusicMenuPresenter? = nil
}
extension EnvironmentValues {
    var showMusicMenu: MusicMenuPresenter? {
        get { self[MusicMenuRequestKey.self] }
        set { self[MusicMenuRequestKey.self] = newValue }
    }
}

private struct MusicTrackLinkMenu: ViewModifier {
    let item: MusicItem
    let language: AppLanguage
    let open: (MusicItem) -> Void
    var remove: (() -> Void)? = nil
    var restore: (() -> Void)? = nil
    @Environment(\.showMusicMenu) private var showMenu

    @ViewBuilder func body(content: Content) -> some View {
        if [.song, .video, .album, .single, .playlist].contains(item.kind), let showMenu {
            let request = MusicMenuRequest(item: item, language: language, open: open, remove: remove, restore: restore)
            content
                .highPriorityGesture(LongPressGesture(minimumDuration: 0.5).onEnded { _ in showMenu(request) })
                .accessibilityAction(named: Text(L("Track actions"))) { showMenu(request) }
        } else { content }
    }
}

extension View {
    func musicTrackLinks(_ item: MusicItem, language: AppLanguage, open: @escaping (MusicItem) -> Void,
                         remove: (() -> Void)? = nil, restore: (() -> Void)? = nil) -> some View {
        modifier(MusicTrackLinkMenu(item: item, language: language, open: open, remove: remove, restore: restore))
    }
}

/// One overlay for the music feed and the full-screen player. It never
/// snapshots, repositions or lifts the selected cover.
struct MusicActionsOverlay<Content: View>: View {
    let profileID: UUID
    @ViewBuilder var content: () -> Content
    @State private var request: MusicMenuRequest?
    @State private var libraryItem: MusicItem?
    @State private var libraryState: LibraryState = .unavailable
    @State private var notice: String?
    @State private var lookup: Task<Void, Never>?
    @State private var choosingPlaylist = false
    @State private var creatingPlaylist = false
    @State private var playlistName = ""
    @FocusState private var focus: String?
    @State private var presenter = MusicMenuPresenter()

    init(profileID: UUID, @ViewBuilder content: @escaping () -> Content) {
        self.profileID = profileID
        self.content = content
    }

    private var library: MusicLocalLibrary {
        MusicLocalLibrary.forProfile(profileID)
    }

    var body: some View {
        let _ = presenter.handler = { value in
                    lookup?.cancel()
                    lookup = nil
                    notice = nil
                    choosingPlaylist = false
                    creatingPlaylist = false
                    playlistName = ""
                    request = value
                    libraryState = .unavailable
                    focus = "first"
                }
        ZStack {
            content()
                .environment(\.showMusicMenu, presenter)
                .disabled(request != nil)
                .accessibilityHidden(request != nil)

            if let request {
                Color.black.opacity(0.35)
                    .background(.thinMaterial)
                    .ignoresSafeArea()
                    .overlay { panel(request) }
                    .transition(.opacity)
                    .zIndex(1)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: request != nil)
        .fullScreenCover(item: $libraryItem) { item in
            LibraryReleasePicker(target: .music(item)) { libraryState = .queued }
        }
        .task(id: MusicDownloads.shared.observationID(request?.item, picking: libraryItem != nil)) {
            guard libraryItem == nil, let item = request?.item else { return }
            await MusicDownloads.shared.observe(item) { libraryState = $0 }
        }
        .onDisappear { lookup?.cancel() }
    }

    // MARK: Boards 13–15: lifted cover on the left, one glass list, the playlist list beside it.

    private func saveLibrary(_ updated: MusicLocalLibrary) {
        MusicProfileFiles.set(updated.data, for: MusicLocalLibrary.key(profileID))
    }

    /// Tracks of an album: imported catalogue first, then YouTube Music.
    private func tracks(of item: MusicItem, language: AppLanguage) async -> [MusicItem] {
        if item.kind == .song || item.kind == .video { return [item] }
        if let tracks = MusicCatalogStore.shared(profileID).index.collectionTracks[item.id], !tracks.isEmpty { return tracks }
        return ((try? await YTMusicClient(language: language).album(item.id).tracks) ?? []).map { $0.withArtwork(from: item) }
    }

    private enum QueueAction { case listen, shuffle, next, last }

    private func queue(_ action: QueueAction, _ value: MusicMenuRequest) {
        let item = value.item
        close(restoreFocus: action == .next || action == .last)
        lookup = Task { @MainActor in
            let list = await tracks(of: item, language: value.language)
            guard !Task.isCancelled else { return }
            lookup = nil
            let player = MusicPlayer.shared
            guard !list.isEmpty else { if action == .listen { value.open(item) }; return }
            switch action {
            case .listen:
                player.shuffle = false
                player.play(queue: list, startAt: 0, source: item.title, continueWithRadio: item.kind != .album && item.kind != .single)
                NotificationCenter.default.post(name: .musicShowPlayer, object: nil)
            case .shuffle:
                player.shuffle = false
                player.play(queue: list.shuffled(), startAt: 0, source: item.title, continueWithRadio: item.kind != .album && item.kind != .single)
                NotificationCenter.default.post(name: .musicShowPlayer, object: nil)
            case .next: for track in list.reversed() { player.playNext(track) }
            case .last: for track in list { player.addToQueue(track) }
            }
        }
    }

    private func startDownload(_ value: MusicMenuRequest) {
        guard libraryState == .unavailable || libraryState.canAdd else { return }
        let item = value.item
        if MusicCatalog.isCatalog(item) {
            let album: MusicItem
            if item.kind == .album || item.kind == .single { album = item }
            else if let id = item.album?.id, let found = MusicCatalogStore.shared(profileID).index.albums.first(where: { $0.id == id }) {
                album = found
            } else {
                notice = L("No verified music relationship")
                focus = "first"
                return
            }
            lookup?.cancel()
            lookup = Task { @MainActor in
                let match = try? await MusicCatalogMatches.shared.match(album, language: value.language)
                guard !Task.isCancelled else { return }
                lookup = nil
                if let match { libraryItem = match }
                else { notice = L("No verified music relationship"); focus = "first" }
            }
        } else { libraryItem = item }
    }

    private func preview(_ item: MusicItem) -> some View {
        let track = item.kind == .song || item.kind == .video
        let year = item.subtitle.split(whereSeparator: { !$0.isNumber }).first { $0.count == 4 }.map(String.init)
        let subtitle = track
            ? [MusicCatalogMatch.artist(item), item.album?.title ?? ""]
            : [MusicCatalogMatch.artist(item), item.kind == .playlist ? "" : L("Album"), year ?? ""]
        return HStack(spacing: 20) {
            MusicArtwork(item: item, size: 160, deferOffscreen: false)
                .frame(width: 80, height: 80)
                .clipShape(.rect(cornerRadius: 12, style: .continuous))
            VStack(alignment: .leading, spacing: 4) {
                Marquee(item.title, active: false)
                    .font(.system(size: 28, weight: .bold))
                Marquee(subtitle.filter { !$0.isEmpty }.joined(separator: " · "), active: false)
                    .font(.system(size: 22))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func panel(_ value: MusicMenuRequest) -> some View {
        let item = value.item
        let track = item.kind == .song || item.kind == .video
        let legacyKey = "music.localLikes." + profileID.uuidString
        let legacy = (MusicProfileFiles.value(for: legacyKey) as? String)?.split(separator: "\n").map(String.init) ?? []
        let liked = track ? (library.favorites.contains { $0.id == item.id } || legacy.contains(item.id)) : library.isSaved(item)
        let inLibrary = library.isSaved(item) || liked
        let canDownload = MusicLibraryManager.configured != nil && !MusicServerLibrary.isDisk(item)
        // Centred popup over the blur (like the language picker): what it is for
        // sits in a compact header inside the panel; nothing slides in beside it.
        return ZStack {
            VStack(alignment: .leading, spacing: 0) {
                preview(item)
                menuSeparator
                if let notice {
                    Text(notice).font(.system(size: 26)).foregroundStyle(.secondary)
                        .padding(.horizontal, 24).padding(.vertical, 18)
                    menuRow("first", title: L("OK"), symbol: "checkmark") { close() }
                } else {
                    menuRow("first", title: L("Listen"), symbol: "play.fill") { queue(.listen, value) }
                    if !track { menuRow("shuffle", title: L("Shuffle"), symbol: "shuffle") { queue(.shuffle, value) } }
                    menuRow("next", title: L("Play Next"), symbol: "text.line.first.and.arrowtriangle.forward") { queue(.next, value) }
                    menuRow("last", title: L("Play Last"), symbol: "text.line.last.and.arrowtriangle.forward") { queue(.last, value) }
                    menuSeparator
                    menuRow("library", title: L(inLibrary ? "Remove from library" : "Add to library"),
                            symbol: inLibrary ? "checkmark" : "plus") {
                        var updated = library
                        if inLibrary, track, legacy.contains(item.id) {
                            MusicProfileFiles.set(legacy.filter { $0 != item.id }.joined(separator: "\n"), for: legacyKey)
                        }
                        updated.toggleSaved(item)
                        saveLibrary(updated)
                        close()
                    }
                    menuRow("playlist", title: L("Add to playlist"), symbol: "text.badge.plus", chevron: true) {
                        choosingPlaylist = true
                        focus = library.playlists.first.map { "pl-" + $0.id.uuidString } ?? "new-playlist"
                    }
                    if canDownload {
                        menuRow("download", title: libraryState == .unavailable || libraryState.canAdd
                                ? L(track ? "Download track…" : "Download to disk…") : libraryState.label,
                                symbol: "arrow.down.circle", detail: "FLAC / MP3") { startDownload(value) }
                    }
                    menuRow("favorite", title: L(liked ? "Liked" : "Like"), symbol: liked ? "heart.fill" : "heart") {
                        var updated = library
                        if track {
                            if liked {
                                updated.favorites.removeAll { $0.id == item.id }
                                if legacy.contains(item.id) { MusicProfileFiles.set(legacy.filter { $0 != item.id }.joined(separator: "\n"), for: legacyKey) }
                            } else { updated.toggleFavorite(item) }
                        } else { updated.toggleSaved(item) }
                        saveLibrary(updated)
                        close()
                    }
                    if track {
                        menuRow("lyrics", title: L("Lyrics"), symbol: "quote.bubble") {
                            close(restoreFocus: false)
                            if MusicPlayer.shared.current?.id != item.id { MusicPlayer.shared.play(queue: [item], startAt: 0, source: item.title) }
                            NotificationCenter.default.post(name: .musicShowPlayer, object: nil)
                        }
                    }
                    if let remove = value.remove {
                        menuRow("remove", title: L("Remove"), symbol: "minus.circle") { remove(); close() }
                    }
                    menuSeparator
                    if track {
                        menuRow("album", title: L("Go to album"), symbol: "square.stack") { navigate(value, target: .album) }
                    }
                    menuRow("artist", title: L("Go to artist"), symbol: "music.mic") { navigate(value, target: .artist) }
                }
            }
            .padding(16)
            .frame(width: 640, alignment: .leading)
            .glassEffect(.regular, in: .rect(cornerRadius: 36, style: .continuous))
            .opacity(choosingPlaylist ? 0 : 1)
            .disabled(choosingPlaylist)
            .focusSection()
            if choosingPlaylist {
                // The playlist list takes the menu's place, in the same spot.
                playlistPicker(item)
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        .ignoresSafeArea()
        .environment(\.colorScheme, .dark)
        .defaultFocus($focus, "first", priority: .userInitiated)
        .onAppear { focus = "first" }
        .onExitCommand {
            if choosingPlaylist { choosingPlaylist = false; focus = "playlist" }
            else { close() }
        }
        .accessibilityAddTraits(.isModal)
    }

    private var menuSeparator: some View {
        Rectangle().fill(.white.opacity(0.13)).frame(height: 1).padding(.vertical, 8).padding(.horizontal, 20)
    }

    private func playlistPicker(_ item: MusicItem) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if creatingPlaylist {
                TextField(L("New playlist"), text: $playlistName)
                    .focused($focus, equals: "playlist-name")
                    .onSubmit {
                        var updated = library
                        guard updated.createPlaylist(playlistName, track: item) != nil else { return }
                        saveLibrary(updated)
                        close()
                    }
                    .padding(.horizontal, 8)
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(library.playlists) { playlist in
                            let contains = playlist.tracks.contains { $0.id == item.id }
                            menuRow("pl-" + playlist.id.uuidString, title: playlist.name, symbol: "music.note.list",
                                    detail: contains ? "✓ " + L("already there") : L("%d tracks", playlist.tracks.count)) {
                                guard !contains else { return }
                                var updated = library
                                updated.add(item, to: playlist.id)
                                saveLibrary(updated)
                                close()
                            }
                        }
                    }
                }
                .scrollClipDisabled()
                .frame(maxHeight: 420)
                .fixedSize(horizontal: false, vertical: true)
                if !library.playlists.isEmpty { menuSeparator }
                menuRow("new-playlist", title: L("New playlist…"), symbol: "plus") {
                    creatingPlaylist = true
                    focus = "playlist-name"
                }
            }
        }
        .padding(16)
        .frame(width: 620, alignment: .leading)
        .glassEffect(.regular, in: .rect(cornerRadius: 36, style: .continuous))
        .focusSection()
    }

    private func menuRow(_ id: String, title: String, symbol: String, detail: String? = nil, chevron: Bool = false,
                         action: @escaping () -> Void) -> some View {
        Button(action: action) {
            MusicMenuRowLabel(title: title, symbol: symbol, detail: detail, chevron: chevron, focused: focus == id)
        }
        .buttonStyle(LabelOnlyButtonStyle())
        .focusEffectDisabled()
        .focused($focus, equals: id)
        .accessibilityIdentifier("music.menu." + id)
    }

    private func navigate(_ value: MusicMenuRequest, target: MusicTrackLinks.Target) {
        close(restoreFocus: false)
        // Remove the menu in the same transaction, before navigating. Never
        // replace it with a loading panel or leave its blur over the new page.
        if let destination = MusicTrackLinks.direct(value.item, target: target) {
            value.open(destination)
            return
        }
        lookup = Task { @MainActor in
            let destination = await MusicTrackLinks.resolve(value.item, target: target, language: value.language)
            guard !Task.isCancelled else { return }
            lookup = nil
            if let destination {
                value.open(destination)
            } else {
                // An actual lookup failure still deserves an explanation.
                notice = L("No verified music relationship")
                request = value
                focus = "first"
            }
        }
    }

    private func close(restoreFocus: Bool = true) {
        let restore = request?.restore
        lookup?.cancel()
        lookup = nil
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            request = nil
            notice = nil
            choosingPlaylist = false
            creatingPlaylist = false
        }
        if restoreFocus, let restore {
            Task { @MainActor in
                await Task.yield()
                if request == nil { restore() }
            }
        }
    }
}

extension Notification.Name {
    /// Any Music screen can ask the Music section to show the full player.
    static let musicShowPlayer = Notification.Name("cine.music.showPlayer")
}

/// Board 13 row: icon, title, optional detail on the right; white when focused.
private struct MusicMenuRowLabel: View {
    let title: String
    let symbol: String
    let detail: String?
    let chevron: Bool
    let focused: Bool
    var body: some View {
        HStack(spacing: 22) {
            Image(systemName: symbol).font(.system(size: 26, weight: .medium)).frame(width: 34)
            Marquee(title, active: focused)
                .font(.system(size: 28, weight: focused ? .bold : .medium))
            Spacer(minLength: 12)
            if let detail {
                Text(detail).font(.system(size: 23)).lineLimit(1)
                    .foregroundStyle(focused ? Color.black.opacity(0.6) : Color.white.opacity(0.5))
            }
            if chevron {
                Image(systemName: "chevron.right").font(.system(size: 22, weight: .semibold)).opacity(0.6)
            }
        }
        .foregroundStyle(focused ? Color.black : Color.white)
        .padding(.horizontal, 24)
        .frame(height: 68)
        .background(.white.opacity(focused ? 1 : 0), in: .rect(cornerRadius: 18, style: .continuous))
        .scaleEffect(focused ? 1.04 : 1)
        .shadow(color: .black.opacity(focused ? 0.45 : 0), radius: 20, y: 18)
        .animation(.easeOut(duration: 0.15), value: focused)
    }
}

/// A card row: lazy (eager only in the perf A/B, CINE_PERF_OFF=lazy).
struct RowStack<Content: View>: View {
    var alignment: VerticalAlignment = .center
    var spacing: CGFloat
    @ViewBuilder let content: () -> Content
    var body: some View {
        if MusicPerfOptions.lazyRows {
            LazyHStack(alignment: alignment, spacing: spacing, content: content)
        } else {
            HStack(alignment: alignment, spacing: spacing, content: content)
        }
    }
}
