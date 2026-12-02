import SwiftUI

/// Glass capsule at the top right of the Music home: opens the audio library.
/// Where focus sits in the Music chrome (hero / top pill), shared with RootView
/// so the navigation pill becomes reachable from the top of Music.
@MainActor @Observable
final class MusicChromeFocus {
    static let shared = MusicChromeFocus()
    var heroFocused = false
    var pillFocused = false
    /// Set by the Back chain: the next Back step parks focus on the «Music» nav pill.
    var navReachable = false
    /// The Music home is on screen (no library, album, grid or mood page).
    var atHome = true
    /// The home is scrolled down: the top bar (Music / Music Library) is out of the way.
    var scrolled = false
    /// The audio library is open (no album page over it).
    var libraryOpen = false
    /// Focus is on the library's category bar: Up reaches the navigation pill.
    var libraryTop = false
}

extension Notification.Name {
    static let musicFocusHero = Notification.Name("cine.music.focusHero")
    static let musicFocusLibraryPill = Notification.Name("cine.music.focusLibraryPill")
    static let musicOpenShelfSettings = Notification.Name("cine.music.openShelfSettings")
    /// Back chain step: park focus on the collapsed «Music» navigation pill.
    static let musicFocusNavigation = Notification.Name("cine.music.focusNavigation")
    /// Back on the navigation pill while the audio library is open.
    static let musicCloseLibrary = Notification.Name("cine.music.closeLibrary")
}

struct MusicLibraryPill: View {
    /// On the YouTube Music home the pill is reached from the chips only, so
    /// Up from a shelf always lands on the shelf above, never on the top bar.
    var homeFeed = false
    let action: () -> Void
    @FocusState private var focused: Bool
    /// Right from the «Music» navigation pill asked for this pill.
    @State private var requested = false
    var body: some View {
        let _ = CineRenderTrace.log("MusicLibraryPill")
        #if DEBUG
        let _ = PerfProbe.enabled ? Self._printChanges() : ()
        #endif
        let chrome = MusicChromeFocus.shared
        Button(action: action) {
            MusicPillLabel(title: L("Music Library"), symbol: "books.vertical.fill", height: 64, size: 27)
        }
        .buttonStyle(LabelOnlyButtonStyle())
        .focusEffectDisabled()
        .disabled(!(!homeFeed || focused || requested || chrome.heroFocused || chrome.navReachable))
        .focused($focused)
        .onChange(of: focused) { _, value in
            MusicChromeFocus.shared.pillFocused = value
            if value { requested = false }
        }
        .onReceive(NotificationCenter.default.publisher(for: .musicFocusLibraryPill)) { _ in
            // Enable first, focus on the next pass (a disabled button cannot take focus).
            requested = true
            Task { @MainActor in
                await Task.yield()
                focused = true
                try? await Task.sleep(for: .milliseconds(300))
                if !focused { requested = false }
            }
        }
        .accessibilityIdentifier("music.libraryPill")
    }
}

/// Shared capsule: frosted glass at rest, white with dark text in focus.
struct MusicPillLabel: View {
    let title: String
    let symbol: String
    var height: CGFloat = 76
    var size: CGFloat = 29
    var prominent = false
    @Environment(\.isFocused) private var focused

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: size * 0.8, weight: .semibold))
            Text(title)
                .font(.system(size: size, weight: .semibold))
                .lineLimit(1)
        }
        .foregroundStyle(focused || prominent ? Color.black : Color.primary)
        .padding(.horizontal, height * 0.42)
        .frame(height: height)
        .background {
            if focused || prominent { Capsule().fill(.white) }
            else { FrostedPanelSurface(focused: false, radius: height / 2, alwaysVisible: true) }
        }
        .scaleEffect(focused ? 1.06 : 1)
        .cachedArtworkShadow(corner: height / 2, opacity: focused ? 0.3 : 0, radius: 18, y: 10)
        .animation(.easeOut(duration: 0.18), value: focused)
        .contentShape(.capsule)
    }
}

/// «New this week from your artists»: one large banner, up to five slides.
struct MusicHeroBanner: View {
    let items: [MusicItem]
    var label = L("New this week · from your artists")
    let canDownload: (MusicItem) -> Bool
    let listen: (MusicItem) -> Void
    let download: (MusicItem) -> Void
    @State private var index = 0
    @State private var visible = true
    @FocusState private var focus: String?
    @MainActor private static var focusedOnce = false
    @Environment(\.musicArtworkActive) private var artworkActive

    private var item: MusicItem { items[min(index, items.count - 1)] }
    private func step(_ delta: Int) {
        guard items.count > 1 else { return }
        withAnimation(.easeInOut(duration: 0.35)) { index = (index + delta + items.count) % items.count }
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            HStack(alignment: .center, spacing: 64) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(label.uppercased())
                        .font(.system(size: 22, weight: .bold))
                        .tracking(3)
                        .foregroundStyle(.white.opacity(0.72))
                    Marquee(item.title, active: focus != nil)
                        .font(.system(size: 92, weight: .heavy))
                        .foregroundStyle(.white)
                        .padding(.top, 22)
                    Text(MusicCatalogMatch.artist(item))
                        .font(.system(size: 38, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .padding(.top, 12)
                    if let meta = meta {
                        Text(meta)
                            .font(.system(size: 25))
                            .foregroundStyle(.white.opacity(0.72))
                            .lineLimit(1)
                            .padding(.top, 10)
                    }
                    Spacer(minLength: 0)
                    HStack(spacing: 20) {
                        // Left/right past the buttons turns the slide (same
                        // invisible edge targets as the film hero).
                        edge(-1).padding(.trailing, -20)
                        Button { listen(item) } label: {
                            MusicPillLabel(title: L("Listen"), symbol: "play.fill")
                        }
                        .buttonStyle(LabelOnlyButtonStyle())
                        .focusEffectDisabled()
                        .focused($focus, equals: "listen")
                        .accessibilityIdentifier("music.hero.listen")
                        if canDownload(item) {
                            Button { download(item) } label: {
                                MusicPillLabel(title: L("Download"), symbol: "arrow.down")
                            }
                            .buttonStyle(LabelOnlyButtonStyle())
                            .focusEffectDisabled()
                            .focused($focus, equals: "download")
                            .accessibilityIdentifier("music.hero.download")
                        }
                        edge(1)
                    }
                    .padding(.leading, -2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                MusicArtwork(item: item, size: 880, deferOffscreen: false)
                    .frame(width: 440, height: 440)
                    .clipShape(.rect(cornerRadius: 24, style: .continuous))
                    .cachedArtworkShadow(corner: 24, opacity: 0.5, radius: 40, y: 30)
                    .id(item.id)
                    .transition(.opacity)
            }
            .padding(.horizontal, 64)
            .padding(.vertical, 60)
            if items.count > 1 { pager.padding(.bottom, 30) }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 560)
        // The oversized blurred cover must never size the banner itself.
        .background { background }
        .clipShape(.rect(cornerRadius: 44, style: .continuous))
        .cachedArtworkShadow(corner: 44, opacity: 0.35, radius: 35, y: 30)
        .environment(\.colorScheme, .dark)
        .focusSection()
        .onScrollVisibilityChange(threshold: 0.01) { visible = $0 }
        .task(id: "\(index)|\(artworkActive)|\(visible)") {
            // Slides advance on their own every 9 s, also while «Listen» is
            // focused (like the film hero); a manual turn restarts the timer.
            guard artworkActive, visible, items.count > 1 else { return }
            try? await Task.sleep(for: .seconds(9))
            if !Task.isCancelled { step(1) }
        }
        .onChange(of: focus) { _, value in MusicChromeFocus.shared.heroFocused = value != nil }
        .onReceive(NotificationCenter.default.publisher(for: .musicFocusHero)) { _ in focus = "listen" }
        .task {
            // The Music home opens on «Listen», like the film hero.
            guard !Self.focusedOnce else { return }
            Self.focusedOnce = true
            try? await Task.sleep(for: .milliseconds(250))
            focus = "listen"
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("music.hero")
    }

    private func edge(_ delta: Int) -> some View {
        SilentSentinel(enabled: focus != nil && items.count > 1) { fromRow in
            if fromRow { step(delta) }
        }
        .frame(width: 2, height: 76)
        .accessibilityHidden(true)
    }

    private var meta: String? {
        let artist = MusicCatalogMatch.artist(item)
        let parts = item.subtitle.components(separatedBy: " • ")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && $0.caseInsensitiveCompare(artist) != .orderedSame }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private var background: some View {
        ZStack {
            Color.black
            MusicBannerBackdrop(item: item)
                .frame(width: 1760, height: 1760)
                .opacity(0.9)
                .id(item.id)
                .transition(.opacity)
            LinearGradient(stops: [.init(color: .black.opacity(0.78), location: 0),
                                   .init(color: .black.opacity(0.5), location: 0.42),
                                   .init(color: .black.opacity(0.08), location: 0.78),
                                   .init(color: .clear, location: 1)],
                           startPoint: .leading, endPoint: .trailing)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .accessibilityHidden(true)
    }

    private var pager: some View {
        HStack(spacing: 10) {
            ForEach(items.indices, id: \.self) { i in
                Capsule()
                    .fill(.white.opacity(i == index ? 1 : 0.45))
                    .frame(width: i == index ? 36 : 10, height: 10)
            }
        }
        .animation(.easeInOut(duration: 0.3), value: index)
        .accessibilityLabel(L("%d of %d", index + 1, items.count))
    }
}

/// Mood & genre tile: soft mesh gradient and a fan of three covers that
/// opens a little when the tile is focused.
struct MusicMoodTile: View {
    let mood: MusicMood
    let palette: Int
    let covers: [MusicItem]
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            MusicMoodTileLabel(title: mood.title, palette: MusicMoodPalette.all[palette % MusicMoodPalette.all.count], covers: covers)
                .contentShape(.hoverEffect, .rect(cornerRadius: 26, style: .continuous))
                .hoverEffect(.highlight, isEnabled: !MusicPerfOptions.off("hover"))
        }
        .buttonStyle(LabelOnlyButtonStyle())
        .accessibilityLabel(mood.title)
    }
}

private struct MusicMoodTileLabel: View {
    let title: String
    let palette: MusicMoodPalette
    let covers: [MusicItem]
    @Environment(\.isFocused) private var focused
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 26, style: .continuous)
        ZStack(alignment: .topLeading) {
            palette.mesh
                .saturation(scheme == .light ? 1.22 : 1.18)
                .brightness(scheme == .light ? 0.09 : 0.05)
            if covers.count >= 3 { fan }
            Text(title)
                .font(.system(size: 36, weight: .heavy))
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.25), radius: 12, y: 2)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .padding(.leading, 30)
                .padding(.top, 24)
                .padding(.trailing, 30)
        }
        .frame(width: 416, height: 270)
        .clipShape(shape)
        .contentShape(shape)
        // The system hover effect gives the 3D tilt and light, as on film posters.
        .cachedArtworkShadow(corner: 26, opacity: focused ? 0.32 : (scheme == .light ? 0.14 : 0.25), radius: focused ? 20 : 15, y: focused ? 22 : 12)
        .animation(.spring(response: 0.32, dampingFraction: 0.82), value: focused)
    }

    private var fan: some View {
        let open = focused
        return ZStack(alignment: .bottomTrailing) {
            cover(0, side: 170, angle: open ? -20 : -11, trailing: open ? 150 : 120, bottom: -50)
            cover(2, side: 170, angle: open ? 20 : 11, trailing: open ? -10 : 12, bottom: -50)
            cover(1, side: 180, angle: 0, trailing: 58, bottom: open ? -26 : -44)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
        .accessibilityHidden(true)
    }

    @ViewBuilder private func cover(_ i: Int, side: CGFloat, angle: Double, trailing: CGFloat, bottom: CGFloat) -> some View {
        MusicArtwork(item: covers[i], size: 360)
        .frame(width: side, height: side)
        .clipShape(.rect(cornerRadius: 14, style: .continuous))
        .cachedArtworkShadow(corner: 14, opacity: 0.35, radius: 17, y: 14)
        .rotationEffect(.degrees(angle), anchor: .bottom)
        .padding(.trailing, trailing)
        .padding(.bottom, bottom)
    }
}

struct MusicMoodPalette {
    let k1: Color, k2: Color, k3: Color, k4: Color

    var mesh: some View {
        MeshGradient(width: 3, height: 3, points: [
            [0, 0], [0.55, 0], [1, 0],
            [0, 0.45], [0.42, 0.5], [1, 0.4],
            [0, 1], [0.6, 1], [1, 1]
        ], colors: [
            k1, k1.mix(with: k3, by: 0.5), k3,
            k4.mix(with: k1, by: 0.45), k1, k3.mix(with: k2, by: 0.45),
            k2.mix(with: k1, by: 0.4), k2, k2.mix(with: k3, by: 0.3)
        ], smoothsColors: true)
    }

    private static func hex(_ value: UInt32) -> Color {
        Color(red: Double((value >> 16) & 0xFF) / 255, green: Double((value >> 8) & 0xFF) / 255, blue: Double(value & 0xFF) / 255)
    }
    private init(_ k1: UInt32, _ k2: UInt32, _ k3: UInt32, _ k4: UInt32) {
        self.k1 = Self.hex(k1); self.k2 = Self.hex(k2); self.k3 = Self.hex(k3); self.k4 = Self.hex(k4)
    }
    /// The approved palettes from the design (two related hues, one accent, one light).
    static let all: [MusicMoodPalette] = [
        .init(0xd79a7f, 0x8fa89a, 0xb86b78, 0xf0d2b0),
        .init(0x4f8f98, 0x9db8a8, 0x34507a, 0xd9e2c8),
        .init(0xd4693f, 0xe8b25a, 0x8c3a4a, 0xf3d39a),
        .init(0xb85a8a, 0xe09a6e, 0x5d4a9a, 0xf0c3c8),
        .init(0x3f5a9a, 0x6f6aa8, 0x2f7a86, 0xc8cbe8),
        .init(0xc48a3e, 0x8a3f34, 0x5f6f5a, 0xf0d6a0),
        .init(0x2f9a9a, 0x6a6fd0, 0x9ad0b0, 0xe0f0e8),
        .init(0xb89a6a, 0x7a5f80, 0x6f8a8a, 0xefe2c8)
    ]
}

/// Back on a scrolled Music page first returns to its top (and focus to the
/// first item there), like the Apple TV app; at the top Back falls through to
/// the page's own handler (close / previous screen).
struct MusicBackToTop: ViewModifier {
    @State private var position = ScrollPosition(edge: .top)
    @State private var scrolled = false
    @Namespace private var scope
    @Environment(\.resetFocus) private var resetFocus

    func body(content: Content) -> some View {
        content
            .scrollPosition($position)
            .onScrollGeometryChange(for: Bool.self, of: { $0.contentOffset.y + $0.contentInsets.top > 60 }) { _, value in
                scrolled = value
            }
            .focusScope(scope)
            .onExitCommand(perform: scrolled ? {
                withAnimation(.easeInOut(duration: 0.35)) { position.scrollTo(edge: .top) }
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(150))
                    resetFocus(in: scope)
                }
            } : nil)
    }
}

extension View {
    func musicBackToTop() -> some View { modifier(MusicBackToTop()) }
}
