import SwiftUI
import AVFoundation

/// «Клип» tab: the official video of the current track on the whole 16:9 screen.
/// The music player pauses while the clip plays and continues from the clip's
/// position when the clip closes. Controls hide after 5 s; any press shows them.
struct MusicClipView: View {
    let track: MusicItem
    let selectTab: (String) -> Void
    let close: () -> Void
    @Environment(MusicPlayer.self) private var music
    @State private var video = AVPlayer()
    @State private var state: LoadState = .loading
    @State private var resumeMusic = false
    @State private var controlsVisible = true
    @State private var hideTask: Task<Void, Never>?
    @State private var elapsed: TimeInterval = 0
    @State private var duration: TimeInterval = 0
    @State private var playing = false
    @State private var timeObserver: Any?
    @FocusState private var focus: String?

    private enum LoadState: Equatable { case loading, ready, unavailable }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            MusicVideoSurface(player: video)
                .frame(width: 1920, height: 1080)
                .ignoresSafeArea()
                .accessibilityHidden(true)
            if state == .loading {
                ProgressView().accessibilityLabel(L("Loading"))
            } else if state == .unavailable {
                Text(L("No official clip for this track"))
                    .font(Theme.Typography.detailItemTitle)
                    .foregroundStyle(.white.opacity(0.8))
            }
            overlay
                .opacity(controlsVisible || state != .ready ? 1 : 0)
                .animation(.easeInOut(duration: 0.35), value: controlsVisible)
        }
        .environment(\.colorScheme, .dark)
        .focusSection()
        .defaultFocus($focus, "clip-toggle", priority: .userInitiated)
        .onMoveCommand { _ in revealControls() }
        .onChange(of: focus) { _, _ in revealControls() }
        .onExitCommand { finish(); close() }
        .task(id: track.id) { await load() }
        .onAppear {
            resumeMusic = music.isPlaying
            if music.isPlaying { music.togglePlayPause() }
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(80))
                focus = "clip-toggle"
            }
            revealControls()
        }
        .onDisappear { finish() }
        .accessibilityIdentifier("music.clip")
    }

    private var overlay: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 20) {
                tab("tab-lyrics", symbol: "quote.bubble", title: L("Lyrics"))
                tab("tab-queue", symbol: "list.bullet", title: L("Queue"))
                tab("tab-clip", symbol: "play.rectangle", title: L("Clip"), selected: true)
            }
            .focusSection()
            Spacer(minLength: 0)
            // Board 2c: caption, title 52, artist 31, full-width progress, centered transport.
            VStack(alignment: .leading, spacing: 0) {
                Text(L("Official clip").uppercased())
                    .font(.system(size: 23, weight: .semibold)).tracking(2.3)
                    .foregroundStyle(.white.opacity(0.7))
                Marquee(track.title, active: controlsVisible)
                    .font(.system(size: 52, weight: .heavy))
                    .padding(.top, 10)
                Marquee(MusicCatalogMatch.artist(track), active: false)
                    .font(.system(size: 31, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.8))
                    .padding(.top, 6)
                progress.padding(.top, 30)
                HStack(spacing: 40) {
                    control("clip-prev", "backward.fill", label: L("Previous")) { switchTrack(next: false) }
                    control("clip-back15", "gobackward.10", label: L("Seek backward")) { seek(by: -10) }
                    control("clip-toggle", playing ? "pause.fill" : "play.fill", label: L(playing ? "Pause" : "Listen"), main: true) {
                        playing ? video.pause() : video.play()
                        revealControls()
                    }
                    control("clip-fwd15", "goforward.10", label: L("Seek forward")) { seek(by: 10) }
                    control("clip-next", "forward.fill", label: L("Next")) { switchTrack(next: true) }
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 8)
                .focusSection()
            }
        }
        .foregroundStyle(.white)
        .padding(EdgeInsets(top: 70, leading: 120, bottom: 70, trailing: 120))
        .frame(width: 1920, height: 1080, alignment: .topLeading)
        .ignoresSafeArea()
        .background {
            VStack(spacing: 0) {
                LinearGradient(colors: [.black.opacity(0.55), .clear], startPoint: .top, endPoint: .bottom).frame(height: 260)
                Spacer(minLength: 0)
                LinearGradient(colors: [.clear, .black.opacity(0.75)], startPoint: .top, endPoint: .bottom).frame(height: 420)
            }
            .ignoresSafeArea()
            .allowsHitTesting(false)
        }
    }

    private var progress: some View {
        VStack(spacing: 8) {
            GeometryReader { geo in
                let value = duration > 0 ? min(1, max(0, elapsed / duration)) : 0
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.32)).frame(height: 8)
                    Capsule().fill(.white).frame(width: geo.size.width * value, height: 8)
                }
            }
            .frame(height: 8)
            HStack {
                Text(musicTime(elapsed))
                Spacer()
                Text("−" + musicTime(max(0, duration - elapsed)))
            }
            .font(.system(size: 20).monospacedDigit())
            .foregroundStyle(.white.opacity(0.7))
        }
        .frame(width: 1680)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L("Playback position"))
        .accessibilityValue(musicTime(elapsed))
    }

    private func tab(_ id: String, symbol: String, title: String, selected: Bool = false) -> some View {
        Button {
            if !selected { finish(); selectTab(id) }
        } label: {
            MusicTabPillLabel(symbol: symbol, title: title, selected: selected)
        }
        .buttonStyle(LabelOnlyButtonStyle())
        .focusEffectDisabled()
        .focused($focus, equals: id)
        .accessibilityIdentifier("music.clip." + id)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func control(_ id: String, _ symbol: String, label: String, main: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            MusicTransportLabel(symbol: symbol, main: main, tint: .white)
        }
        .buttonStyle(LabelOnlyButtonStyle())
        .focusEffectDisabled()
        .focused($focus, equals: id)
        .accessibilityLabel(label)
    }

    private func revealControls() {
        controlsVisible = true
        hideTask?.cancel()
        hideTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled, state == .ready else { return }
            #if DEBUG
            if ProcessInfo.processInfo.environment["CINE_DEBUG_MUSIC"] == "clip" { return }
            #endif
            controlsVisible = false
        }
    }

    private func seek(by delta: TimeInterval) {
        let target = max(0, min(duration > 0 ? duration : .infinity, elapsed + delta))
        video.seek(to: CMTime(seconds: target, preferredTimescale: 600))
        revealControls()
    }

    private func switchTrack(next: Bool) {
        finish()
        if next { music.next() } else { music.previous() }
        if music.isPlaying { music.togglePlayPause() }
        resumeMusic = true
    }

    @MainActor private func load() async {
        state = .loading
        video.replaceCurrentItem(with: nil)
        guard let clip = await MusicClipAvailability.shared.clip(for: track),
              let url = try? await MusicStreamResolver.shared.videoURL(for: clip.id),
              !Task.isCancelled else {
            // No clip (e.g. after Next inside the clip): go back to the player
            // instead of showing an empty screen.
            if !Task.isCancelled { state = .unavailable; close() }
            return
        }
        let item = HLSQualityFilter.playerItem(url)
        #if targetEnvironment(simulator)
        video.isMuted = true
        #endif
        video.replaceCurrentItem(with: item)
        let start = music.clock.elapsed
        if start > 1 { await video.seek(to: CMTime(seconds: start, preferredTimescale: 600)) }
        if let timeObserver { video.removeTimeObserver(timeObserver) }
        timeObserver = video.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.5, preferredTimescale: 600), queue: .main) { time in
            MainActor.assumeIsolated {
                elapsed = time.seconds.isFinite ? time.seconds : 0
                let total = video.currentItem?.duration.seconds ?? 0
                duration = total.isFinite ? total : 0
                playing = video.timeControlStatus != .paused
            }
        }
        video.play()
        state = .ready
        revealControls()
    }

    /// Stop the clip and hand the position back to the music player.
    private func finish() {
        hideTask?.cancel()
        guard video.currentItem != nil else { return }
        let position = elapsed
        video.pause()
        if let timeObserver { video.removeTimeObserver(timeObserver); self.timeObserver = nil }
        video.replaceCurrentItem(with: nil)
        if position > 1 { music.seek(to: position) }
        if resumeMusic && !music.isPlaying { music.togglePlayPause() }
    }
}

/// Glass pill used by Lyrics / Queue / Clip: the chosen one is bold.
struct MusicTabPillLabel: View {
    let symbol: String
    let title: String
    let selected: Bool
    @Environment(\.isFocused) private var focused
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 25, weight: .semibold))
            Text(title).font(.system(size: 29, weight: selected ? .heavy : .medium)).lineLimit(1).fixedSize()
        }
        .foregroundStyle(focused ? Color.black : Color.white.opacity(selected ? 1 : 0.68))
        .padding(.horizontal, 32)
        .frame(height: 76)
        .background {
            if focused { Capsule().fill(.white) }
            else { FrostedPanelSurface(focused: false, radius: 38, alwaysVisible: true) }
        }
        .scaleEffect(focused ? 1.05 : 1)
        .animation(.easeOut(duration: 0.16), value: focused)
        .contentShape(.capsule)
    }
}

/// Which tracks have an official clip. The player shows the «Клип» tab only
/// once the lookup has found one, so the tab never leads to an empty screen.
@MainActor @Observable
final class MusicClipAvailability {
    static let shared = MusicClipAvailability()
    private(set) var clips: [String: MusicItem] = [:]
    private var checked: Set<String> = []
    private var running: [String: Task<MusicItem?, Never>] = [:]

    func hasClip(_ track: MusicItem?) -> Bool {
        guard let track else { return false }
        return clips[track.id] != nil
    }

    func clip(for track: MusicItem) async -> MusicItem? {
        if let clip = clips[track.id] { return clip }
        if checked.contains(track.id) { return nil }
        if let task = running[track.id] { return await task.value }
        let task = Task { await MusicClipFinder.officialClip(for: track) }
        running[track.id] = task
        let clip = await task.value
        running[track.id] = nil
        checked.insert(track.id)
        if let clip { clips[track.id] = clip }
        return clip
    }
}

enum MusicClipFinder {
    /// The official music video for a track: the track itself when it already is
    /// one, otherwise the first OMV search result by the same artist.
    static func officialClip(for track: MusicItem) async -> MusicItem? {
        if track.musicVideoType == "MUSIC_VIDEO_TYPE_OMV" { return track }
        let artist = MusicCatalogMatch.artist(track)
        let title = MusicCatalogMatch.title(track)
        guard !title.isEmpty else { return nil }
        let results = (try? await YTMusicClient(language: Localizer.language).search(artist + " " + title, filter: .videos)) ?? []
        let artistKey = MusicCatalogMatch.normalize(artist)
        let titleKey = MusicCatalogMatch.normalize(title)
        return results.first { item in
            guard item.kind == .video else { return false }
            let sameArtist = artistKey.isEmpty || MusicCatalogMatch.normalize(MusicCatalogMatch.artist(item)).contains(artistKey)
            return sameArtist && MusicCatalogMatch.normalize(item.title).contains(titleKey)
        }
    }
}

private struct MusicVideoSurface: UIViewRepresentable {
    let player: AVPlayer
    final class Surface: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }
    func makeUIView(context: Context) -> Surface {
        let view = Surface()
        view.playerLayer.player = player
        view.playerLayer.videoGravity = .resizeAspect
        view.backgroundColor = .black
        return view
    }
    func updateUIView(_ view: Surface, context: Context) {
        if view.playerLayer.player !== player { view.playerLayer.player = player }
    }
}
