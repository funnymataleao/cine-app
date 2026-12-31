import SwiftUI
import UIKit

/// Top-level sections of the profile shell.
enum AppSection: Hashable, CaseIterable {
    case search, home, music, settings

    var title: String {
        switch self {
        case .search: L("Search")
        case .home: L("Home")
        case .music: L("Music")
        case .settings: L("Settings")
        }
    }
    var symbol: String {
        switch self {
        case .search: "magnifyingglass"
        case .home: "house"
        case .music: "headphones"
        case .settings: "gearshape"
        }
    }
    var accessibilityID: String {
        switch self {
        case .search: "rail.search"
        case .home: "rail.home"
        case .music: "rail.music"
        case .settings: "rail.settings"
        }
    }
    var filledSymbol: String {
        let candidate = symbol + ".fill"
        return UIImage(systemName: candidate) == nil ? symbol : candidate
    }
}

/// The navigation control becomes reachable after the initial Home focus lands.
/// Back can open it from either section without intercepting shelf movement.
/// Owns the rail's focus states and nothing else: a view that owns @FocusState
/// is re-evaluated on every focus move in the app (measured: 3 times per swipe),
/// so the rail itself sits behind an Equatable panel.
struct NavigationRail: View {
    @Binding var selection: AppSection
    @Binding var isOpen: Bool
    let reachable: Bool
    let showsCollapsed: Bool
    let profile: Profile?
    let openMusicPlayer: () -> Void
    @FocusState private var focused: AppSection?
    @FocusState private var pillFocused: Bool
    @FocusState private var miniFocus: String?

    var body: some View {
        NavigationRailPanel(selection: selection, isOpen: isOpen, select: { selection = $0 }, setOpen: { isOpen = $0 }, reachable: reachable, showsCollapsed: showsCollapsed,
                            profile: profile, openMusicPlayer: openMusicPlayer,
                            focused: $focused, pillFocused: $pillFocused, miniFocus: $miniFocus,
                            focusSnapshot: .init(section: focused, pill: pillFocused, mini: miniFocus))
            .equatable()
    }
}

struct NavigationRailPanel: View, Equatable {
    /// Plain values, not Bindings: a Binding made by the parent on each pass
    /// counts as changed and defeated .equatable() (measured: ~3 rebuilds per swipe).
    let selection: AppSection
    let isOpen: Bool
    let select: (AppSection) -> Void
    let setOpen: (Bool) -> Void
    let reachable: Bool
    let showsCollapsed: Bool
    let profile: Profile?
    let openMusicPlayer: () -> Void
    @Environment(MusicPlayer.self) private var musicPlayer

    @FocusState.Binding var focused: AppSection?
    @FocusState.Binding var pillFocused: Bool
    @FocusState.Binding var miniFocus: String?
    /// The focus values when the owner evaluated: the panel redraws (and its
    /// focus onChange handlers run) only when one of them really changed.
    struct FocusSnapshot: Equatable { let section: AppSection?; let pill: Bool; let mini: String? }
    let focusSnapshot: FocusSnapshot

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.focusSnapshot == rhs.focusSnapshot && lhs.selection == rhs.selection && lhs.isOpen == rhs.isOpen && lhs.reachable == rhs.reachable &&
            lhs.showsCollapsed == rhs.showsCollapsed && lhs.profile === rhs.profile
    }
    @Namespace private var panelFocus
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let _ = CineRenderTrace.log("NavigationRail")
        #if DEBUG
        let _ = PerfProbe.enabled ? Self._printChanges() : ()
        #endif
        ZStack(alignment: .topLeading) {
            Group {
                if isOpen {
                    openPanel
                        .padding(.bottom, 40)
                } else if showsCollapsed {
                    pill
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .focusSection()
                        .transition(.opacity)
                }
            }
            // Same distance from the left and the top edge of the screen.
            .padding(.leading, Theme.Spacing.chrome)
            .padding(.top, Theme.Spacing.chrome)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .ignoresSafeArea(.container)
        .animation(reduceMotion ? nil : .smooth(duration: 0.3), value: isOpen)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.3), value: showsCollapsed)
        .onReceive(NotificationCenter.default.publisher(for: UIFocusSystem.movementDidFailNotification)) { note in
            // Only a section can dismiss the rail with Right. A swipe can
            // also report a failed move after landing on the last control.
            guard isOpen, focused != nil, miniFocus == nil,
                  let context = note.userInfo?[UIFocusSystem.focusUpdateContextUserInfoKey] as? UIFocusUpdateContext,
                  context.focusHeading.contains(.right) else { return }
            close(selection)
        }
    }

    // Like the Apple TV app: a thin back chevron, then a glass capsule whose
    // section icon sits in its own round well.
    private var pill: some View {
        HStack(spacing: 12) {
            Image(systemName: "chevron.compact.left")
                .font(.title3.weight(.medium))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            HStack(spacing: 14) {
                // Board: a 26 pt glyph inside the 52 pt circle, whatever its width.
                Image(systemName: NavigationPillOverride.shared.symbol ?? selection.filledSymbol)
                    .resizable()
                    .scaledToFit()
                    .fontWeight(.semibold)
                    .frame(width: 27, height: 27)
                    .frame(width: 52, height: 52)
                    .background(.white.opacity(0.16), in: .circle)
                    .accessibilityHidden(true)
                Text(NavigationPillOverride.shared.title ?? selection.title)
                    .font(.callout.weight(.semibold))
                    .lineLimit(1)
            }
            .padding(.leading, 6)
            .padding(.trailing, 26)
            .frame(height: 64)
            .foregroundStyle(pillFocused ? Color.black : Color.primary)
            .background { if pillFocused { Capsule().fill(.white) } }
            .glassEffect(pillFocused ? .identity : .regular, in: .capsule)
        }
            .scaleEffect(pillFocused ? 1.06 : 1)
            .shadow(color: .black.opacity(pillFocused ? 0.3 : 0), radius: 18, y: 10)
            .animation(.easeOut(duration: 0.18), value: pillFocused)
            .focusable(reachable || pillFocused)
            .focusEffectDisabled()
            .focused($pillFocused)
            .onChange(of: pillFocused) { _, value in
                // Music keeps focus on the pill (right leads to the library pill);
                // Select or Back opens the panel there.
                if value && selection != .music { setOpen(true) }
                if !value { MusicChromeFocus.shared.navReachable = false }
            }
            .onTapGesture { setOpen(true) }
            // Music: Right from the pill goes straight to «Music Library»
            // (the focus engine does not cross into the Music view by itself).
            .onMoveCommand { direction in
                guard selection == .music, direction == .right else { return }
                NotificationCenter.default.post(name: .musicFocusLibraryPill, object: nil)
            }
            .onReceive(NotificationCenter.default.publisher(for: .musicFocusNavigation)) { _ in
                Task { @MainActor in
                    await Task.yield()
                    pillFocused = true
                }
            }
            .accessibilityLabel(selection.title)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { setOpen(true) }
            .accessibilityIdentifier("rail.collapsed")
    }

    private var openPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let profile {
                HStack(spacing: 14) {
                    Avatar(index: profile.avatar, size: 48)
                        .accessibilityHidden(true)
                    Text(profile.name)
                        .font(.callout.weight(.semibold))
                        .lineLimit(1)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 18)
                .accessibilityAddTraits(.isHeader)
            }
            ForEach(AppSection.allCases, id: \.self) { section in
                Button { close(section) } label: {
                    sectionLabel(section)
                        .font(.callout)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 16)
                        .frame(minHeight: 66)
                        .foregroundStyle(focused == section ? Theme.onAccent : Color.primary)
                        .background(focused == section ? Theme.accent : Color.clear, in: .capsule)
                        .contentShape(.capsule)
                }
                .buttonStyle(LabelOnlyButtonStyle())
                .focusEffectDisabled()
                .focused($focused, equals: section)
                .prefersDefaultFocus(section == selection, in: panelFocus)
                .accessibilityAddTraits(section == selection ? .isSelected : [])
                .accessibilityIdentifier(section.accessibilityID)
            }
            Spacer(minLength: 24)
            if let item = musicPlayer.current {
                miniPlayer(item)
            }
        }
        .padding(14)
        .frame(width: 360)
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .glassEffect(.regular, in: .rect(cornerRadius: 32, style: .continuous))
        .focusScope(panelFocus)
        .focusSection()
        .defaultFocus($focused, selection)
        .background { FocusResetOnRequest(trigger: 0, scope: panelFocus, onAppear: true) }
        .task {
            await Task.yield()
            if !Task.isCancelled && focused == nil { focused = selection }
        }
        .onExitCommand { close(selection) }
        .transition(.opacity)
    }

    /// Square artwork (opens the full player), track, artist and album, and
    /// the three transport buttons. Shown only while something is loaded.
    private func miniPlayer(_ item: MusicItem) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Button(action: openMusicPlayer) {
                MusicArtwork(item: item, size: 480)
                    .frame(width: 300, height: 300)
                    .clipShape(.rect(cornerRadius: 20, style: .continuous))
                    .cardDepth(cornerRadius: 20)
                    .contentShape(.hoverEffect, .rect(cornerRadius: 20, style: .continuous))
                    .hoverEffect(.highlight, isEnabled: !MusicPerfOptions.off("hover"))
            }
            .buttonStyle(.borderless)
            .focused($miniFocus, equals: "art")
            .accessibilityLabel(L("Now Playing") + ": " + item.title)
            .accessibilityIdentifier("music.miniPlayer")
            .frame(maxWidth: .infinity)
            VStack(alignment: .leading, spacing: 4) {
                Marquee(item.title)
                    .font(.callout.weight(.semibold))
                Marquee([item.artists.map(\.name).joined(separator: ", "), item.album?.title ?? ""]
                        .filter { !$0.isEmpty }.joined(separator: " — "))
                    .font(Theme.Typography.detailItemMeta)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16)
            HStack(spacing: 18) {
                miniControl("prev", symbol: "backward.fill", label: L("Previous")) { musicPlayer.previous() }
                miniControl("play", symbol: musicPlayer.isPlaying ? "pause.fill" : "play.fill",
                            label: L(musicPlayer.isPlaying ? "Pause" : "Listen"), main: true) { musicPlayer.togglePlayPause() }
                miniControl("next", symbol: "forward.fill", label: L("Next")) { musicPlayer.next() }
            }
            .frame(maxWidth: .infinity)
            .focusSection()
        }
        .padding(.bottom, 4)
        .onChange(of: miniFocus) { previous, current in
            // Enter on Play/Pause, even if tvOS targets the large cover or
            // remembers a side button. Up from the controls still opens focus
            // on the cover, where Select brings up Now Playing.
            guard let current, current != "play", !UIAccessibility.isVoiceOverRunning else { return }
            if previous == nil || previous == "art" {
                miniFocus = "play"
            }
        }
    }

    private func miniControl(_ id: String, symbol: String, label: String, main: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            MusicTransportLabel(symbol: symbol, main: main, tint: .primary)
        }
        .buttonStyle(LabelOnlyButtonStyle())
        .focusEffectDisabled()
        .focused($miniFocus, equals: id)
        .accessibilityLabel(label)
        .accessibilityIdentifier("music.miniPlayer." + id)
    }

    private func sectionLabel(_ section: AppSection) -> some View {
        HStack(spacing: 12) {
            Image(systemName: section.symbol)
                .frame(width: 32)
                .accessibilityHidden(true)
            Text(section.title)
                .lineLimit(1)
        }
    }

    private func close(_ section: AppSection) {
        select(section)
        setOpen(false)
    }
}

/// A screen inside a section can rename the navigation capsule while it is
/// open (Music › «Audio library»), like the Apple TV app.
@MainActor @Observable final class NavigationPillOverride {
    static let shared = NavigationPillOverride()
    var title: String?
    var symbol: String?
    func set(_ title: String?, symbol: String? = nil) {
        guard self.title != title || self.symbol != symbol else { return }
        self.title = title
        self.symbol = symbol
    }
}
