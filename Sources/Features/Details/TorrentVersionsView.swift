import SwiftUI
import AVKit
#if canImport(KSPlayerUI)
import KSPlayer
import KSPlayerUI
#endif

/// A playable stream picked from Kinopub, from releases on the user's TorrServer,
/// or from the user's Prowlarr (added to their TorrServer on demand).
struct PlaybackItem: Identifiable {
    let id = UUID()
    let url: URL
    var headers: [String: String] = [:]
    var label: String = ""
    /// Torrent files are mostly MKV/HEVC/DV: they go to the FFmpeg player, Kinopub HLS to AVPlayer.
    var torrent = false
    var initialPeers: Int? = nil
    var initialSpeed: Double? = nil
    var initialSeeders: Int? = nil
    var film: Title? = nil
    var preferredAudioLanguages: Set<AppLanguage>? = nil
    var profileAudioLanguage: AppLanguage? = nil
    /// Download speed samples (MB/s) measured while the torrent was starting.
    var initialSpeeds: [Double] = []
    var startPosition: Double = 0
    var sourceHash: String?
    var sourceFileID: Int?
    // A movie is the same title across providers and releases. An episode must
    // have a verified identity of its own; never restore a series-wide position.
    var episode: PlaybackEpisode?
    var previousEpisode: (@MainActor () async throws -> PlaybackItem)?
    var nextEpisode: (@MainActor () async throws -> PlaybackItem)?
    var changeEpisode: ((PlaybackItem) -> Void)?
    var zoomSource: String? {
        guard let sourceHash, let sourceFileID else { return nil }
        return sourceHash + ":" + String(sourceFileID)
    }
    var progressKey: String? {
        guard let film else { return nil }
        if film.kind == .movie { return film.id }
        return episode.map { film.id + ":" + String($0.season) + ":" + String($0.number) }
    }
}

struct PlaybackEpisode: Equatable {
    let season: Int
    let number: Int
    var name: String? = nil
    var label: String { String(format: "S%02dE%02d", season, number) }

    init(season: Int, number: Int, name: String? = nil) {
        self.season = season
        self.number = number
        self.name = name
    }

    init?(filename: String) {
        let info = ReleaseInfo(filename)
        guard let season = info.season, let number = info.episode, season > 0, number > 0 else { return nil }
        self.init(season: season, number: number)
    }

    static func neighbor(in files: [TorrServerMedia.File], current: Self, offset: Int) -> TorrServerMedia.File? {
        files.filter {
            guard $0.isVideo, let e = Self(filename: $0.filename) else { return false }
            return e.season == current.season && e.number == current.number + offset
        }.max(by: { $0.length < $1.length })
    }
}

/// Explicit subtitle choices are independent of system auto-selection and
/// survive closing the player, changing providers and restarting the app.
struct SubtitlePreference: Codable, Equatable {
    let enabled: Bool
    var language: String? = nil
    var name: String? = nil
    static let off = Self(enabled: false)
    static let automatic = Self(enabled: true, language: "profile")

    static func preferred(_ language: AppLanguage) -> Self {
        Self(enabled: true, language: language.rawValue)
    }

    var preferredLanguage: AppLanguage? {
        guard let language else { return nil }
        return AppLanguage.allCases.first { PlaybackValidation.languageMatches(language, $0) }
    }

    func matches(name: String, language: String?, profile: AppLanguage = Localizer.language) -> Bool {
        guard enabled else { return false }
        if let preferredName = self.name {
            guard preferredName.caseInsensitiveCompare(name) == .orderedSame else { return false }
        }
        if self.language == "profile" { return PlaybackValidation.languageMatches(language, profile) }
        if let preferredLanguage { return PlaybackValidation.languageMatches(language, preferredLanguage) }
        if let expected = self.language {
            return language?.caseInsensitiveCompare(expected) == .orderedSame
        }
        return self.name != nil
    }

}

struct SubtitlePreferenceStore {
    let profileID: String
    var defaults: UserDefaults = .standard
    static var active: Self {
        let profile = PlaylistStorage.active
        return Self(profileID: profile.profileID, defaults: profile.defaults)
    }
    private var key: String { "cine.subtitle.preference." + profileID }
    func load() -> SubtitlePreference? {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(SubtitlePreference.self, from: $0) }
    }
    func save(_ preference: SubtitlePreference) {
        if let data = try? JSONEncoder().encode(preference) { defaults.set(data, forKey: key) }
    }
}

/// Remember the viewing mode per movie/episode and profile. A measured
/// crop is reusable only for the exact same source file, never another cut.
struct VideoZoomPreference: Codable, Equatable {
    var fill: Bool
    var source: String? = nil
    var fraction: Double? = nil

    func crop(for source: String?) -> CGFloat? {
        guard fill, let source, source == self.source,
              let fraction, fraction.isFinite, (0.5...1).contains(fraction) else { return nil }
        return CGFloat(fraction)
    }
}

struct VideoZoomStore {
    let profileID: String
    var defaults: UserDefaults = .standard
    static var active: Self {
        let profile = PlaylistStorage.active
        return Self(profileID: profile.profileID, defaults: profile.defaults)
    }
    private func key(_ titleID: String) -> String { "cine.video.zoom." + profileID + "." + titleID }
    func load(_ titleID: String?) -> VideoZoomPreference {
        guard let titleID, let data = defaults.data(forKey: key(titleID)),
              let value = try? JSONDecoder().decode(VideoZoomPreference.self, from: data) else {
            return VideoZoomPreference(fill: false)
        }
        return value
    }
    func save(_ preference: VideoZoomPreference, titleID: String?) {
        guard let titleID, let data = try? JSONEncoder().encode(preference) else { return }
        defaults.set(data, forKey: key(titleID))
    }
}

/// Persistent, profile-scoped movie bookmarks. Never key by a transient URL.
struct PlaybackProgressStore {
    let profileID: String
    var defaults: UserDefaults = .standard
    static var active: Self {
        let profile = PlaylistStorage.active
        return Self(profileID: profile.profileID, defaults: profile.defaults)
    }

    private func key(_ titleID: String) -> String { "cine.playback.position." + profileID + "." + titleID }

    func position(for titleID: String?) -> Double? {
        guard let titleID else { return nil }
        let seconds = defaults.double(forKey: key(titleID))
        return seconds.isFinite && seconds >= 30 ? seconds : nil
    }

    func save(_ seconds: Double, duration: Double, titleID: String?) {
        guard let titleID, seconds.isFinite, duration.isFinite, duration > 0, seconds >= 0 else { return }
        if seconds < 30 || duration - seconds <= min(60, duration * 0.02) {
            clear(titleID)
        } else if seconds < duration {
            defaults.set(seconds, forKey: key(titleID))
        }
    }

    func clear(_ titleID: String?) {
        if let titleID { defaults.removeObject(forKey: key(titleID)) }
    }

    static func timeLabel(_ time: Double) -> String {
        let seconds = Int(max(0, min(time.isFinite ? time : 0, 360000)))
        return seconds >= 3600 ? String(format: "%d:%02d:%02d", seconds/3600, seconds/60%60, seconds%60) : String(format: "%d:%02d", seconds/60, seconds%60)
    }
}

/// A session records only real playback, not preparation or an uncompleted
/// initial resume seek. Periodic persistence survives app/TV termination.
final class PlaybackProgressRecorder {
    private let store = PlaybackProgressStore.active
    private var lastSave = Date.distantPast
    private var hasPosition = false
    private var completed = false

    func record(_ item: PlaybackItem, time: Double, duration: Double, force: Bool = false) {
        guard !completed, item.progressKey != nil, time.isFinite, time >= 0,
              duration.isFinite, duration > 0 else { return }
        if !hasPosition {
            guard time > 0, item.startPosition <= 0 || time >= item.startPosition - 5 else { return }
            hasPosition = true
        }
        let now = Date()
        guard force || now.timeIntervalSince(lastSave) >= 10 else { return }
        store.save(time, duration: duration, titleID: item.progressKey)
        lastSave = now
    }

    func finish(_ item: PlaybackItem) {
        completed = true
        store.clear(item.progressKey)
    }
}

/// Make the native resume dialog a gate: no decoder starts before the choice.
struct ResumablePlayback<Content: View>: View {
    let item: PlaybackItem
    let content: (PlaybackItem) -> Content
    private let store: PlaybackProgressStore
    @State private var selectedItem: PlaybackItem
    @State private var saved: Double?
    @Environment(\.dismiss) private var dismiss
    @State private var position: Double?
    @State private var showChoice: Bool

    init(item: PlaybackItem, @ViewBuilder content: @escaping (PlaybackItem) -> Content) {
        self.item = item
        self.content = content
        let store = PlaybackProgressStore.active
        self.store = store
        let saved = store.position(for: item.progressKey)
        _selectedItem = State(initialValue: item)
        _saved = State(initialValue: saved)
        _position = State(initialValue: saved == nil ? 0 : nil)
        _showChoice = State(initialValue: saved != nil)
    }

    var body: some View {
        if let position {
            content(preparedItem(position)).id(selectedItem.id)
        } else {
            Color.black.ignoresSafeArea()
                .alert(L("Resume playback"), isPresented: $showChoice) {
                    if let saved {
                        Button(L("Resume from %@", PlaybackProgressStore.timeLabel(saved))) { position = saved }
                    }
                    Button(L("Start from beginning")) {
                        store.clear(selectedItem.progressKey)
                        position = 0
                    }
                    Button(L("Cancel"), role: .cancel) { dismiss() }
                } message: {
                    Text([selectedItem.film?.name ?? selectedItem.label, selectedItem.episode?.label].compactMap { $0 }.joined(separator: " · "))
                }
                .onExitCommand { dismiss() }
        }
    }

    private func preparedItem(_ position: Double) -> PlaybackItem {
        var selected = selectedItem
        selected.startPosition = position
        selected.changeEpisode = { next in
            selectedItem = next
            saved = store.position(for: next.progressKey)
            positionForNext()
        }
        return selected
    }

    private func positionForNext() {
        position = saved == nil ? 0 : nil
        showChoice = saved != nil
    }
}

/// Aspect-fill is an actual transformation of the fitted video surface,
/// independent of whether the decoder honors its native contentMode.
enum PlaybackZoom {
    static func fillScale(video: CGSize, viewport: CGSize) -> CGFloat {
        guard video.width > 0, video.height > 0, viewport.width > 0, viewport.height > 0,
              video.width.isFinite, video.height.isFinite, viewport.width.isFinite, viewport.height.isFinite else { return 1 }
        let a = video.width / video.height, b = viewport.width / viewport.height
        return max(a / b, b / a)
    }

    static func cropScale(video: CGSize, viewport: CGSize, activeFraction: CGFloat) -> CGFloat {
        guard viewport.width > 0, viewport.height > 0 else { return 1 }
        let source = video.width > 0 && video.height > 0 ? video : viewport
        let fit = min(viewport.width / source.width, viewport.height / source.height)
        let activeHeight = source.height * min(1, max(0.5, activeFraction))
        return max(1, viewport.width / (source.width * fit), viewport.height / (activeHeight * fit))
    }
}

/// Detect only symmetric, contiguous, near-black borders. Ignore dark
/// or flat frames, and never crop more than a quarter from either edge.
enum LetterboxDetector {
    static func activeFraction(rows: [[UInt8]]) -> CGFloat? {
        guard rows.count >= 32, rows.allSatisfy({ !$0.isEmpty }) else { return nil }
        let count = rows.count
        let maxBorder = count / 4
        func dark(_ row: [UInt8]) -> Bool {
            row.filter { $0 <= 18 }.count >= Int(ceil(Double(row.count) * 0.94))
        }
        let center = rows[(count/3)..<(count*2/3)].flatMap { $0 }
        guard center.filter({ $0 > 40 }).count >= center.count / 8 else { return nil }
        let top = rows.prefix(maxBorder + 1).prefix(while: dark).count
        let bottom = rows.reversed().prefix(maxBorder + 1).prefix(while: dark).count
        if top <= 1 && bottom <= 1 { return 1 }
        guard top >= 2, bottom >= 2, top <= maxBorder, bottom <= maxBorder,
              abs(top - bottom) <= 2 else { return nil }
        // Use the smaller of the two detected borders, preserving picture
        // content when the frame has a one-sample asymmetry.
        let border = min(top, bottom)
        return CGFloat(count - 2 * border) / CGFloat(count)
    }

    static func sample(_ image: CGImage) -> CGFloat? {
        let w = 32, h = 144
        var bytes = [UInt8](repeating: 0, count: w*h)
        let drawn = bytes.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(data: raw.baseAddress, width: w, height: h,
                                          bitsPerComponent: 8, bytesPerRow: w,
                                          space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.interpolationQuality = .low
            context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return nil }
        return activeFraction(rows: (0..<h).map { Array(bytes[($0*w)..<(($0+1)*w)]) })
    }

    static func sample(_ buffer: CVPixelBuffer) -> CGFloat? {
        let type = CVPixelBufferGetPixelFormatType(buffer)
        let eight = type == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange || type == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        let ten = type == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange || type == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange
        guard eight || ten, CVPixelBufferGetPlaneCount(buffer) > 0 else { return nil }
        guard CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddressOfPlane(buffer, 0) else { return nil }
        let width = CVPixelBufferGetWidthOfPlane(buffer, 0)
        let height = CVPixelBufferGetHeightOfPlane(buffer, 0)
        let stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        guard width >= 32, height >= 144 else { return nil }
        let limited = type == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange || type == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
        let rows: [[UInt8]] = (0..<144).map { row in
            let y = min(height-1, (row * height + height/2) / 144)
            let line = base.advanced(by: y * stride)
            return (0..<32).map { column in
                let x = min(width-1, (column * width + width/2) / 32)
                let value = eight ? Int(line.load(fromByteOffset: x, as: UInt8.self)) : Int(line.load(fromByteOffset: x*2, as: UInt16.self) >> 8)
                return UInt8(clamping: limited ? (value - 16) * 255 / 219 : value)
            }
        }
        return activeFraction(rows: rows)
    }
}

/// Pure timeline math shared by the clickpad and continuous seek paths.
enum PlaybackScrub {
    static func clamp(_ time: Double, duration: Double) -> Double {
        guard time.isFinite, duration.isFinite, duration > 0 else { return 0 }
        return max(0, min(duration, time))
    }

    static func swipeDelta(points: Double, velocity: Double, duration: Double) -> Double {
        guard points.isFinite, velocity.isFinite, duration.isFinite, duration > 0 else { return 0 }
        return points * duration / 600 * min(1, max(0.08, abs(velocity) / 700))
    }

    static func holdStep(elapsed: Double) -> Double {
        elapsed < 1 ? 10 : elapsed < 3 ? 30 : 60
    }
}

#if canImport(KSPlayerUI)
/// Keep the actual KSPlayer UIKit rendering surface inside a clipped viewport.
/// A UIKit transform works for sample-buffer and Metal output; no decoder reload.
private struct VideoViewport: UIViewRepresentable {
    let coordinator: KSVideoPlayer.Coordinator
    let url: URL
    let options: KSOptions
    let fill: Bool
    let videoSize: CGSize
    let activeFraction: CGFloat

    final class Container: UIView {
        let surface: UIView
        let zoomSurface = UIView()
        var fill = false
        var videoSize: CGSize = .zero
        var activeFraction: CGFloat = 1

        init(surface: UIView) {
            self.surface = surface
            super.init(frame: .zero)
            backgroundColor = .black
            clipsToBounds = true
            addSubview(zoomSurface)
            zoomSurface.addSubview(surface)
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func layoutSubviews() {
            super.layoutSubviews()
            zoomSurface.bounds = CGRect(origin: .zero, size: bounds.size)
            zoomSurface.center = CGPoint(x: bounds.midX, y: bounds.midY)
            surface.frame = zoomSurface.bounds
            let scale = fill ? PlaybackZoom.cropScale(video: videoSize, viewport: bounds.size, activeFraction: activeFraction) : 1
            zoomSurface.transform = CGAffineTransform(scaleX: scale, y: scale)
        }
    }

    func makeCoordinator() -> KSVideoPlayer.Coordinator { coordinator }

    func makeUIView(context: Context) -> Container {
        Container(surface: context.coordinator.makeView(url: url, options: options))
    }

    func updateUIView(_ view: Container, context: Context) {
        context.coordinator.playerLayer?.updateUIView(view.surface)
        if let layer = context.coordinator.playerLayer, layer.player.contentMode != .scaleAspectFit {
            layer.player.contentMode = .scaleAspectFit
        }
        if context.coordinator.playerLayer?.url != url {
            _ = context.coordinator.makeView(url: url, options: options)
        }
        view.fill = fill
        view.videoSize = videoSize
        view.activeFraction = activeFraction
        view.setNeedsLayout()
        view.layoutIfNeeded()
    }

    static func dismantleUIView(_ view: Container, coordinator: KSVideoPlayer.Coordinator) {
        coordinator.resetPlayer()
    }
}

/// Remote touch and press events remain separate. Only capture horizontal
/// presses while the playback timeline (or hidden controls) owns focus.
private struct RemotePlaybackGestures: UIViewRepresentable {
    var zoomEnabled: Bool
    var seekEnabled: Bool
    var panEnabled: Bool
    var toggleZoom: () -> Void
    var click: (Int) -> Void
    var hold: (Int, Bool) -> Void
    var panChange: (Double, Double, UIGestureRecognizer.State) -> Void

    final class Attachment: UIView, UIGestureRecognizerDelegate {
        var config: RemotePlaybackGestures?
        private weak var attachedWindow: UIWindow?
        private var recognizers: [UIGestureRecognizer] = []
        private weak var pan: UIPanGestureRecognizer?
        private weak var zoom: UITapGestureRecognizer?
        private var directions: [ObjectIdentifier: Int] = [:]
        private var lastTranslation: CGFloat = 0

        override func didMoveToWindow() {
            super.didMoveToWindow()
            detach()
            guard let window else { return }
            attachedWindow = window
            let touchTypes = [NSNumber(value: UITouch.TouchType.indirect.rawValue), NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)]
            let tap = UITapGestureRecognizer(target: self, action: #selector(didZoom))
            tap.numberOfTapsRequired = 2
            tap.allowedTouchTypes = touchTypes
            tap.allowedPressTypes = []
            tap.cancelsTouchesInView = false
            tap.delegate = self
            zoom = tap
            recognizers.append(tap)

            let pan = UIPanGestureRecognizer(target: self, action: #selector(didPan(_:)))
            pan.allowedTouchTypes = touchTypes
            pan.allowedPressTypes = []
            pan.delegate = self
            self.pan = pan
            recognizers.append(pan)

            for (type, direction) in [(UIPress.PressType.leftArrow, -1), (.rightArrow, 1)] {
                let long = UILongPressGestureRecognizer(target: self, action: #selector(didHold(_:)))
                long.minimumPressDuration = 0.35
                long.allowedTouchTypes = []
                long.allowedPressTypes = [NSNumber(value: type.rawValue)]
                long.delegate = self
                let short = UITapGestureRecognizer(target: self, action: #selector(didClick(_:)))
                short.allowedTouchTypes = []
                short.allowedPressTypes = [NSNumber(value: type.rawValue)]
                short.require(toFail: long)
                short.delegate = self
                directions[ObjectIdentifier(long)] = direction
                directions[ObjectIdentifier(short)] = direction
                recognizers += [long, short]
            }
            recognizers.forEach { window.addGestureRecognizer($0) }
            refresh()
        }

        func configure(_ value: RemotePlaybackGestures) { config = value; refresh() }
        private func refresh() {
            for recognizer in recognizers {
                let enabled: Bool
                if recognizer === pan { enabled = config?.panEnabled == true }
                else if recognizer === zoom { enabled = config?.zoomEnabled == true }
                else { enabled = config?.seekEnabled == true }
                if recognizer.isEnabled != enabled { recognizer.isEnabled = enabled }
            }
        }

        @objc private func didZoom() { config?.toggleZoom() }
        @objc private func didClick(_ gesture: UITapGestureRecognizer) {
            if let direction = directions[ObjectIdentifier(gesture)] { config?.click(direction) }
        }
        @objc private func didHold(_ gesture: UILongPressGestureRecognizer) {
            guard let direction = directions[ObjectIdentifier(gesture)] else { return }
            if gesture.state == .began { config?.hold(direction, true) }
            else if gesture.state == .ended || gesture.state == .cancelled || gesture.state == .failed {
                config?.hold(direction, false)
            }
        }
        @objc private func didPan(_ gesture: UIPanGestureRecognizer) {
            if gesture.state == .began { lastTranslation = 0 }
            let translation = gesture.translation(in: attachedWindow).x
            let delta = translation - lastTranslation
            lastTranslation = translation
            config?.panChange(Double(delta), Double(gesture.velocity(in: attachedWindow).x), gesture.state)
        }
        override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            if let pan = gestureRecognizer as? UIPanGestureRecognizer {
                let velocity = pan.velocity(in: attachedWindow)
                return abs(velocity.x) > abs(velocity.y)
            }
            return true
        }
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            gestureRecognizer === zoom || otherGestureRecognizer === zoom
        }
        func detach() {
            if let window = attachedWindow { recognizers.forEach { window.removeGestureRecognizer($0) } }
            recognizers.removeAll()
            directions.removeAll()
            attachedWindow = nil
        }
    }

    func makeUIView(context: Context) -> Attachment {
        let view = Attachment()
        view.isUserInteractionEnabled = false
        view.configure(self)
        return view
    }
    func updateUIView(_ uiView: Attachment, context: Context) { uiView.configure(self) }
    static func dismantleUIView(_ uiView: Attachment, coordinator: ()) { uiView.detach() }
}
#endif

/// Validate the actual media, not its filename or advertised language.
enum PlaybackValidation {
    static func completeMovie(_ duration: Double, film: Title?) -> Bool {
        guard let film, film.kind == .movie else { return true }
        guard duration.isFinite, duration > 0 else { return false }
        if let minutes = film.runtime, minutes > 0 {
            return duration >= Double(minutes) * 60 * 0.65
        }
        // Without runtime metadata, a very short clip cannot be confirmed as a movie.
        return duration >= 600
    }

    static func languageMatches(_ code: String?, _ language: AppLanguage) -> Bool {
        guard let code else { return false }
        let base = code.lowercased().split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init) ?? ""
        let equivalents: [AppLanguage: [String]] = [
            .en: ["en", "eng"], .fr: ["fr", "fra", "fre"], .ru: ["ru", "rus"],
            .it: ["it", "ita"], .es: ["es", "spa"], .de: ["de", "deu", "ger"],
            .pt: ["pt", "por"], .uk: ["uk", "ukr"], .pl: ["pl", "pol"], .tr: ["tr", "tur"]
        ]
        return equivalents[language]?.contains(base) == true
    }
}
/// Kinopub entry shown at the top of the Quality panel.
struct KinopubChoice {
    let label: String
    let play: () async throws -> PlaybackItem
}

struct TorrentVersionsView: View {
    let title: Title
    let language: AppLanguage
    /// Start the best release without showing the list (Play with no Kinopub).
    let autoPlay: Bool
    let fixtures: Bool
    var kinopub: KinopubChoice? = nil
    var initialError: String? = nil
    var onValidated: () -> Void = {}
    var onUnavailable: () -> Void = {}
    let configure: (SettingsView.Row) -> Void

    private enum Phase: Equatable { case list, preparing(String), failed(String) }

    @Environment(\.dismiss) private var dismiss
    @Environment(Kinopub.self) private var availabilityKinopub
    @State private var existing: [TorrServerMedia] = []
    @State private var releases: [TorrentRelease] = []
    @State private var searching = false
    @State private var searchMessage = ""
    @State private var progress = ProwlarrSearch.Progress(answered: 0, total: 0)
    @State private var phase: Phase = .list
    @StateObject private var opening = TorrentOpeningState()
    @State private var playing: PlaybackItem?
    @State private var inventoryResolved = false
    @State private var job: Task<Void, Never>?
    @State private var lastTried: TorrentRelease?
    @State private var startingRelease: TorrentRelease?
    @FocusState private var firstFocused: Bool

    private var torr: TorrServerStream? { TorrServerStream.configured }
    private var prowlarr: ProwlarrSearch? { ProwlarrSearch.configured }
    private var matchingExisting: [TorrServerMedia] {
        let saved = LastRelease.hash(for: title)
        return existing.filter { $0.hash == saved || $0.matches(title) }
    }
    private var preferredExistingFocus: LastRelease.FocusTarget? {
        LastRelease.focusTarget(in: matchingExisting, title: title,
                                savedHash: LastRelease.hash(for: title),
                                savedID: LastRelease.fileID(for: title))
    }
    private var wantedLanguages: Set<AppLanguage> { TorrentPreferences.languages(for: language) }
    /// Filtered and grouped once per search update, not on every frame.
    @State private var shown: (TorrentPreferences.Fallback, [TorrentRelease]) = (.none, [])
    @State private var groups: [(ReleaseInfo.Resolution, [TorrentRelease])] = []
    private func refreshShown() {
        shown = TorrentPreferences.filter(releases, info: \.info, seeders: \.seedCount,
                                          languages: wantedLanguages, qualities: TorrentPreferences.qualities)
        shown = (.none, TorrentPreferences.strictSelection(shown))
        groups = grouped(shown.1)
    }

    var body: some View {
        ZStack {
            if let playing {
                ResumablePlayback(item: playing) { item in
                    if item.torrent {
                        TorrentPlayerView(item: item, opening: opening, onValidated: { validatedPlayback(item: item) }) { failed in
                            opening.visible = false
                            onUnavailable()
                            phase = .failed(failed)
                            self.playing = nil
                        }
                    } else {
                        MediaPlayerView(item: item, onValidated: { validatedPlayback(item: item) }) { failed in
                            opening.visible = false
                            onUnavailable()
                            phase = .failed(failed)
                            self.playing = nil
                        }
                    }
                }
                .id(playing.id)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.black.ignoresSafeArea())
                .ignoresSafeArea()
            } else if opening.visible {
                Color.clear
            } else if autoPlay && !fixtures && initialError == nil && !inventoryResolved {
                Color.clear
            } else {
                Color.black.opacity(0.4).ignoresSafeArea()
                panel
                    .defaultFocus($firstFocused, true)
            }
            if opening.showsOverlay {
                TorrentOpeningOverlay(film: title, opening: opening)
                    .allowsHitTesting(false)
                    .accessibilityIdentifier("playback.loading")
            }
        }
        .environment(\.colorScheme, .dark)
        .accessibilityAddTraits(.isModal)
        .task { if initialError == nil { await load() } }
        .onDisappear { job?.cancel() }
        .onExitCommand {
            // The player handles its own Back, including dismissing this cover.
            guard playing == nil else { return }
            if case .preparing = phase { cancel() }
            else { cancel(); dismiss() }
        }
    }

    // MARK: Panel

    private var panel: some View {
        VStack(alignment: .leading, spacing: 36) {
            header
            content
        }
        .padding(.horizontal, 64)
        .padding(.top, 56)
        .padding(.bottom, 48)
        .frame(width: 1100)
        .glassEffect(.regular, in: .rect(cornerRadius: 48, style: .continuous))
        .focusSection()
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title.name).font(PanelFont.title).lineLimit(1)
            HStack(spacing: 24) {
                Text(subtitle).font(PanelFont.body).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
                Spacer(minLength: 16)
                if case .list = phase, initialError == nil, searching, !shown.1.isEmpty, progress.total > 1 {
                    HStack(spacing: 10) {
                        ProgressView().scaleEffect(0.5).frame(width: 22, height: 22)
                        Text(String(format: L("Still searching · %1$d of %2$d"), progress.answered, progress.total))
                    }
                    .font(PanelFont.small).foregroundStyle(.white.opacity(0.55)).monospacedDigit()
                }
            }
        }
    }

    private var subtitle: String {
        if case .preparing(let name) = phase, name != "Kinopub", let release = startingRelease {
            let label = ReleaseLabel(release, kind: title.kind)
            return ([label.headline] + label.badges).joined(separator: " · ")
        }
        return L("Choose a release") + " · " + filterSummary
    }

    private var filterSummary: String {
        let q = TorrentPreferences.selectableQualities.filter(TorrentPreferences.qualities.contains).map(\.label)
        let l = AppLanguage.allCases.filter(wantedLanguages.contains).map(\.nativeName)
        return [q.joined(separator: ", "), l.joined(separator: ", ")].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    @ViewBuilder private var content: some View {
        if let initialError {
            message(initialError, icon: "exclamationmark.circle")
            QualityRow(title: L("OK"), icon: "checkmark") { dismiss() }.focused($firstFocused)
        } else {
            switch phase {
            case .preparing(let name): preparing(name)
            case .failed(let text):
                message(text, icon: "exclamationmark.triangle")
                VStack(spacing: 6) {
                    if let next = nextRelease, text != TorrentFailure.torrServerDown.message {
                        ReleaseRow(release: next, kind: title.kind, title: L("Try next release")) { start(next) }.focused($firstFocused)
                    }
                    QualityRow(title: L("Show all releases"), icon: "list.bullet") { phase = .list }
                        .modifier(FocusWhen(enabled: nextRelease == nil || text == TorrentFailure.torrServerDown.message, focus: $firstFocused))
                }
            case .list:
                if !inventoryResolved && !fixtures && torr != nil {
                    HStack(spacing: 20) {
                        ProgressView()
                        Text(L("Searching for releases")).font(PanelFont.headline)
                    }
                    .padding(.vertical, 8)
                } else {
                    list
                }
            }
        }
    }

    private func message(_ text: String, icon: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            Image(systemName: icon).font(.system(size: 25, weight: .semibold)).foregroundStyle(.white.opacity(0.6))
            Text(text).font(PanelFont.body).foregroundStyle(.white.opacity(0.75)).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 28)
        .padding(.bottom, 8)
    }

    @ViewBuilder private func preparing(_ name: String) -> some View {
        if name == "Kinopub" {
            HStack(spacing: 20) {
                ProgressView()
                Text(L("Opening Kinopub…")).font(PanelFont.headline)
            }
            .padding(.vertical, 8)
        } else {
            TorrentStartProgress(stage: opening.stage, metrics: opening.metrics)
        }
    }

    private var listHeight: CGFloat {
        let releaseRows = groups.reduce(0) { $0 + $1.1.count }
        let existingRows = matchingExisting.reduce(0) { $0 + max(1, $1.videos.count) }
        var height = CGFloat(kinopub == nil ? 0 : 108) + CGFloat(existingRows) * 108 + (existingRows > 0 ? 52 : 0)
        height += CGFloat(groups.count) * 52 + CGFloat(releaseRows) * 162
        if releaseRows == 0 { height += searching ? 90 : 190 }
        return min(max(height, 110), 660) + 24
    }

    @ViewBuilder private var list: some View {
        let (fallback, items) = shown
        let preferred = preferredExistingFocus
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                if let kinopub {
                    QualityRow(title: "Kinopub", detail: kinopub.label, icon: "bolt.fill") { playKinopub(kinopub) }
                        .modifier(FocusWhen(enabled: preferred == nil, focus: $firstFocused))
                }
                if !matchingExisting.isEmpty {
                    sectionLabel(L("On your TorrServer"))
                    ForEach(matchingExisting) { entry in
                        if entry.videos.isEmpty {
                            QualityRow(title: entry.displayName, icon: "externaldrive.fill") {
                                refreshExisting(entry)
                            }
                            .modifier(FocusWhen(enabled: preferred == .init(hash: entry.hash, fileID: nil), focus: $firstFocused))
                            .accessibilityIdentifier("versions.stored")
                        } else {
                            ForEach(entry.videos) { file in
                                QualityRow(title: file.filename, detail: ByteCountFormatter.string(fromByteCount: file.length, countStyle: .file), icon: "externaldrive.fill") {
                                    playExisting(hash: entry.hash, file: file)
                                }
                                .modifier(FocusWhen(enabled: preferred == .init(hash: entry.hash, fileID: file.id), focus: $firstFocused))
                                .accessibilityIdentifier("versions.stored")
                            }
                        }
                    }
                }
                if fixtures {
                    message(L("No matching media on TorrServer"), icon: "magnifyingglass").accessibilityIdentifier("versions.empty")
                    QualityRow(title: L("OK"), icon: "checkmark") { dismiss() }
                        .modifier(FocusWhen(enabled: preferred == nil && kinopub == nil, focus: $firstFocused))
                } else if torr != nil {
                    if prowlarr == nil {
                        QualityRow(title: L("Connect Prowlarr to search releases"), icon: "magnifyingglass") { configure(.prowlarr) }
                            .modifier(FocusWhen(enabled: preferred == nil && kinopub == nil, focus: $firstFocused))
                    } else if items.isEmpty {
                        if searching {
                            VStack(alignment: .leading, spacing: 16) {
                                HStack(alignment: .firstTextBaseline) {
                                    Text(L("Searching for releases")).font(PanelFont.headline)
                                    Spacer(minLength: 16)
                                    if progress.total > 1 {
                                        Text(String(format: L("%1$d of %2$d trackers"), progress.answered, progress.total))
                                            .font(PanelFont.body).foregroundStyle(.white.opacity(0.6)).monospacedDigit()
                                    }
                                }
                                SegmentedProgress(done: progress.answered, total: max(progress.total, 1))
                            }
                            .padding(.vertical, 4)
                        } else {
                            message(releases.isEmpty ? (searchMessage.isEmpty ? TorrentFailure.noResults.message : searchMessage)
                                                     : L("No releases in the chosen quality and language. Change them in Settings → Torrents."),
                                    icon: "magnifyingglass")
                            if kinopub == nil {
                                QualityRow(title: L("OK"), icon: "checkmark") { dismiss() }
                        .modifier(FocusWhen(enabled: preferred == nil && kinopub == nil, focus: $firstFocused))
                            }
                        }
                    } else {
                        if fallback == .original {
                            sectionLabel(L("Nothing in your language — original audio"))
                        } else if fallback == .otherQuality {
                            sectionLabel(L("Nothing in the chosen quality — other qualities"))
                        }
                        let first = groups.first?.1.first?.id
                        ForEach(groups, id: \.0) { group in
                            sectionLabel(group.0.label)
                            ForEach(group.1) { release in
                                ReleaseRow(release: release, kind: title.kind) { start(release) }
                                    .modifier(FocusWhen(enabled: preferred == nil && release.id == first && kinopub == nil, focus: $firstFocused))
                                    .accessibilityIdentifier(release.id == first ? "versions.best" : "versions.release")
                            }
                        }
                    }
                } else if kinopub == nil {
                    message(L("No playback source available"), icon: "exclamationmark.circle")
                    QualityRow(title: L("OK"), icon: "checkmark") { dismiss() }
                        .modifier(FocusWhen(enabled: preferred == nil && kinopub == nil, focus: $firstFocused))
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
        }
        .scrollIndicators(.hidden)
        .frame(height: listHeight)
        .padding(.horizontal, -16)
        .task {
            guard preferred != nil else { return }
            await Task.yield()
            guard !Task.isCancelled else { return }
            firstFocused = true
        }
    }

    /// 4K first, then 1080p, then 720p; each group by seeders, at most 15 rows.
    private func grouped(_ items: [TorrentRelease]) -> [(ReleaseInfo.Resolution, [TorrentRelease])] {
        [ReleaseInfo.Resolution.uhd2160, .hd1080, .hd720, .sd].compactMap { r in
            let group = items.filter { $0.info.resolution == r }.prefix(15)
            return group.isEmpty ? nil : (r, Array(group))
        }
    }

    private func sectionLabel(_ label: String) -> some View {
        Text(label.uppercased()).font(PanelFont.small.weight(.semibold)).tracking(1.2)
            .foregroundStyle(.white.opacity(0.5))
            .padding(.top, 14).padding(.bottom, 6).padding(.horizontal, 28)
    }

    private var nextRelease: TorrentRelease? {
        let items = shown.1
        guard let lastTried, let i = items.firstIndex(of: lastTried), i + 1 < items.count else { return nil }
        return items[i + 1]
    }

    // MARK: Loading

    @MainActor private func load() async {
        if fixtures { inventoryResolved = true; return }
        guard let torr else { inventoryResolved = true; return }
        let savedHash = LastRelease.hash(for: title)
        if let list = try? await ServerClient().torrserverInventory(address: torr.address, username: torr.username, password: torr.password) {
            existing = list
            // An idle persisted entry may have no file list until queried.
            for index in existing.indices where existing[index].videos.isEmpty &&
                (existing[index].hash == savedHash || existing[index].matches(title)) {
                if let status = try? await torr.status(existing[index].hash) {
                    existing[index].file_stats = status.file_stats
                }
            }
        }
        if autoPlay, !Task.isCancelled {
            let saved = matchingExisting.first(where: { $0.hash == savedHash })
            let candidate = saved ?? (title.kind == .movie && matchingExisting.count == 1 ? matchingExisting.first : nil)
            if let candidate, let file = LastRelease.file(in: candidate, title: title,
                savedID: candidate.hash == savedHash ? LastRelease.fileID(for: title) : nil) {
                playExisting(hash: candidate.hash, file: file)
                inventoryResolved = true
                return
            }
        }
        inventoryResolved = true
        guard !Task.isCancelled, let prowlarr else { return }
        searching = true
        defer { searching = false }
        do {
            var candidate = title
            if candidate.imdbID == nil { candidate.imdbID = try? await TMDBClient(language: language).externalIMDbID(title) }
            let outcome = try await prowlarr.releasesWithEvidence(for: candidate, language: language) { current, p in
                progress = p
                if playing == nil, current != releases { releases = current; refreshShown() }
            }
            releases = outcome.releases
            refreshShown()
            if releases.isEmpty { searchMessage = TorrentFailure.noResults.message }
            if shown.1.isEmpty && matchingExisting.isEmpty && kinopub == nil {
                onUnavailable()
                if outcome.complete {
                    await AvailabilityService.shared.configure(kinopub: availabilityKinopub, fixtures: fixtures)
                    _ = await AvailabilityService.shared.verdict(for: candidate, language: language, evidence: outcome)
                }
            }
        } catch {
            searchMessage = (error as? TorrentFailure)?.message ?? TorrentFailure.unavailable.message
        }
    }

    private func validatedPlayback(item: PlaybackItem) {
        if let hash = item.sourceHash {
            LastRelease.save(hash, fileID: item.sourceFileID, for: title)
        }
        let via = item.torrent ? "torrserver" : "kinopub"
        onValidated()
        guard !fixtures else { return }
        Task {
            await AvailabilityService.shared.configure(kinopub: availabilityKinopub, fixtures: fixtures)
            await AvailabilityService.shared.recordPlayable(title, language: language, via: via)
        }
    }

    // MARK: Playback

    private func headers(_ torr: TorrServerStream) -> [String: String] {
        torr.authorization.map { ["Authorization": $0] } ?? [:]
    }

    private static func localPlayback(torr: TorrServerStream, title: Title, language: AppLanguage,
                                      wanted: Set<AppLanguage>, hash: String, file: TorrServerMedia.File,
                                      files: [TorrServerMedia.File]) throws -> PlaybackItem {
        let url = try torr.streamURL(hash: hash, file: file)
        var item = PlaybackItem(url: url, headers: torr.authorization.map { ["Authorization": $0] } ?? [:],
                                label: file.filename, torrent: true, film: title,
                                preferredAudioLanguages: wanted, profileAudioLanguage: language)
        item.sourceHash = hash
        item.sourceFileID = file.id
        if title.kind == .tv, let episode = PlaybackEpisode(filename: file.filename) {
            item.episode = episode
            if let previous = PlaybackEpisode.neighbor(in: files, current: episode, offset: -1) {
                item.previousEpisode = { try localPlayback(torr: torr, title: title, language: language, wanted: wanted,
                                                           hash: hash, file: previous, files: files) }
            }
            if let next = PlaybackEpisode.neighbor(in: files, current: episode, offset: 1) {
                item.nextEpisode = { try localPlayback(torr: torr, title: title, language: language, wanted: wanted,
                                                       hash: hash, file: next, files: files) }
            }
        }
        return item
    }

    private func refreshExisting(_ entry: TorrServerMedia) {
        guard let torr else { return }
        job?.cancel()
        phase = .preparing(entry.displayName)
        startingRelease = nil
        opening.begin(label: entry.displayName)
        opening.attach(hash: entry.hash, label: entry.displayName)
        job = Task { @MainActor in
            do {
                let status = try await torr.status(entry.hash)
                try Task.checkCancellation()
                opening.update(status, hash: entry.hash)
                var refreshed = entry
                refreshed.file_stats = status.file_stats
                if let index = existing.firstIndex(where: { $0.hash == entry.hash }) {
                    existing[index] = refreshed
                }
                let savedID = LastRelease.hash(for: title) == entry.hash ? LastRelease.fileID(for: title) : nil
                phase = .list
                if let file = LastRelease.file(in: refreshed, title: title, savedID: savedID) {
                    playExisting(hash: entry.hash, file: file)
                } else {
                    opening.visible = false
                    if refreshed.videos.isEmpty { phase = .failed(TorrentFailure.unavailable.message) }
                }
            } catch is CancellationError {
                opening.visible = false
            } catch {
                opening.visible = false
                phase = .failed(TorrentFailure.unavailable.message)
            }
        }
    }

    private func playExisting(hash: String, file: TorrServerMedia.File) {
        guard let torr, let item = try? Self.localPlayback(torr: torr, title: title, language: language,
                                                            wanted: wantedLanguages, hash: hash, file: file,
                                                            files: existing.first(where: { $0.hash == hash })?.videos ?? [file]) else { return }
        beginPlayback(item)
    }

    private func beginPlayback(_ item: PlaybackItem) {
        MusicPlayer.shared.pauseForVideo()
        if item.torrent {
            opening.startPlaybackSession()
            opening.resetDisplaySwitch()
            opening.attach(hash: item.sourceHash, label: item.label)
            // While the system resume alert is visible, the decoder has not
            // started. The player re-enables the same overlay on confirmation.
            if PlaybackProgressStore.active.position(for: item.progressKey) != nil {
                opening.visible = false
            }
        } else {
            opening.visible = false
        }
        playing = item
    }

    private func playKinopub(_ choice: KinopubChoice) {
        job?.cancel()
        phase = .preparing("Kinopub")
        job = Task { @MainActor in
            do {
                let item = try await choice.play()
                phase = .list
                MusicPlayer.shared.pauseForVideo()
                playing = item
            } catch is CancellationError {
            } catch {
                phase = .failed((error as? LocalizedError)?.errorDescription ?? TorrentFailure.unavailable.message)
            }
        }
    }

    private func start(_ release: TorrentRelease) {
        guard let torr, let prowlarr else { return }
        job?.cancel()
        lastTried = release
        startingRelease = release
        opening.begin(label: release.title)
        phase = .preparing(release.title)
        job = Task { @MainActor in
            do {
                let link = try await prowlarr.link(for: release)
                let hash: String
                do { hash = try await torr.add(link, title: title) }
                catch let failure as TorrentFailure where failure == .unavailable || failure == .slow { throw TorrentFailure.torrServerDown }
                try Task.checkCancellation()
                opening.attach(hash: hash, label: release.title)
                var file: TorrServerMedia.File?
                var availableFiles: [TorrServerMedia.File] = []
                for _ in 0..<90 {
                    try Task.checkCancellation()
                    let status = try await torr.status(hash)
                    opening.update(status, hash: hash)
                    if let files = status.file_stats, !files.isEmpty {
                        availableFiles = files
                        file = TorrServerStream.pickFile(files, kind: title.kind, season: release.info.season ?? 1, episode: 1)
                        break
                    }
                    try await Task.sleep(for: .milliseconds(500))
                }
                guard let file else { throw TorrentFailure.timeout }
                var item = try Self.localPlayback(torr: torr, title: title, language: language, wanted: wantedLanguages,
                                                  hash: hash, file: file, files: availableFiles)
                item.label = release.title
                phase = .list
                beginPlayback(item)
            } catch is CancellationError {
                opening.visible = false
            } catch {
                opening.visible = false
                phase = .failed((error as? TorrentFailure)?.message ?? TorrentFailure.unavailable.message)
            }
        }
    }

    private func cancel() {
        job?.cancel()
        job = nil
        opening.visible = false
        if case .preparing = phase { phase = .list }
    }
}

// MARK: Style

let cineLime = Color(red: 184 / 255, green: 240 / 255, blue: 74 / 255)

/// One type scale for the torrent panels (tvOS points).
enum PanelFont {
    static let title = Font.system(size: 48, weight: .bold)
    static let headline = Font.system(size: 31, weight: .semibold)
    static let body = Font.system(size: 25)
    static let meta = Font.system(size: 23)
    static let small = Font.system(size: 21)
    static let tiny = Font.system(size: 19)
}

/// Frosted focus plate (as on the details page): text keeps its colours, no white fill.
struct FocusFrost: View {
    let focused: Bool
    var radius: CGFloat = 28
    var body: some View {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
            .fill(Color.white.opacity(focused ? 0.17 : 0))
            .overlay {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(Color.white.opacity(focused ? 0.24 : 0), lineWidth: 1)
            }
            .shadow(color: .black.opacity(focused ? 0.35 : 0), radius: 24, y: 16)
    }
}

/// Human-readable line for a release: "Season 35 · Episodes 1–18 · 2023" or "4K · Remux · 2021".
struct ReleaseLabel {
    let headline: String
    let badges: [String]
    let meta: String

    init(_ release: TorrentRelease, kind: TitleKind) {
        let info = release.info
        var head: [String] = []
        if kind == .tv, let season = info.season {
            head.append(String(format: L("Season %d"), season))
            if let range = Self.episodeRange(release.title) {
                head.append(range.0 == range.1 ? String(format: L("Episode %d"), range.0)
                                               : String(format: L("Episodes %1$d–%2$d"), range.0, range.1))
            } else if let episode = info.episode, !info.wholeSeason {
                head.append(String(format: L("Episode %d"), episode))
            }
        } else {
            head.append(info.resolution.label)
            if info.remux { head.append("Remux") } else if let source = info.source { head.append(source) }
        }
        if let year = ReleaseInfo.years(in: release.title).first { head.append(String(year)) }
        headline = head.joined(separator: " · ")
        var badges: [String] = []
        if kind == .tv, info.season != nil, let source = info.source { badges.append(source) }
        if info.dolbyVision { badges.append("DV") } else if info.hdr { badges.append("HDR") }
        if info.hevc { badges.append("HEVC") }
        self.badges = badges
        var meta: [String] = []
        if let audio = info.audioLabel { meta.append(audio) }
        if let size = release.size { meta.append(ByteCountFormatter.string(fromByteCount: size, countStyle: .file)) }
        self.meta = meta.joined(separator: " · ")
    }

    static func episodeRange(_ name: String) -> (Int, Int)? {
        let patterns = ["[Ee](\\d{1,3}) ?[-–] ?[Ee]?(\\d{1,3})",
                        "(?:серии|серия|эпизоды|episodes?|épisodes?) ?(\\d{1,3}) ?[-–] ?(\\d{1,3})"]
        let range = NSRange(name.startIndex..., in: name)
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
                  let m = regex.firstMatch(in: name, range: range),
                  let a = Range(m.range(at: 1), in: name), let b = Range(m.range(at: 2), in: name),
                  let first = Int(name[a]), let last = Int(name[b]), last >= first else { continue }
            return (first, last)
        }
        return nil
    }
}

// MARK: Rows

/// A release: readable name, badges + audio + size, the raw name; seeders on the right.
struct ReleaseRow: View {
    let release: TorrentRelease
    var kind: TitleKind = .movie
    var title: String? = nil
    let action: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        let label = ReleaseLabel(release, kind: kind)
        Button(action: action) {
            HStack(alignment: .top, spacing: 32) {
                VStack(alignment: .leading, spacing: 8) {
                    Marquee(title ?? label.headline, active: focused).font(PanelFont.headline)
                    HStack(spacing: 12) {
                        ForEach(label.badges, id: \.self) { ReleaseBadge(text: $0, focused: focused) }
                        if !label.meta.isEmpty {
                            Text(label.meta).font(PanelFont.meta).foregroundStyle(.white.opacity(focused ? 0.75 : 0.6)).lineLimit(1)
                        }
                    }
                    Marquee(release.title, active: focused).font(PanelFont.tiny).foregroundStyle(.white.opacity(0.42))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .trailing, spacing: 4) {
                    HStack(spacing: 8) {
                        Image(systemName: "arrow.up").font(.system(size: 22, weight: .bold))
                        Text("\(release.seedCount)")
                    }
                    .font(PanelFont.headline).monospacedDigit()
                    .foregroundStyle(release.seedCount >= 5 ? cineLime : Color.orange)
                    Text(L("seeders")).font(PanelFont.tiny).foregroundStyle(.white.opacity(0.5))
                }
                .frame(minWidth: 120, alignment: .trailing)
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 22)
            .foregroundStyle(.white)
            .background { FocusFrost(focused: focused) }
            .scaleEffect(focused ? 1.03 : 1)
            .animation(.easeOut(duration: 0.18), value: focused)
            .contentShape(Rectangle())
        }
        .buttonStyle(LabelOnlyButtonStyle())
        .focusEffectDisabled()
        .focused($focused)
        .accessibilityLabel(Text(label.headline))
        .accessibilityValue(Text(label.meta))
    }
}

private struct ReleaseBadge: View {
    let text: String
    let focused: Bool
    var body: some View {
        Text(text)
            .font(PanelFont.tiny.weight(.semibold))
            .lineLimit(1).fixedSize()
            .padding(.horizontal, 10).padding(.vertical, 1)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(focused ? 0.2 : 0.13)))
    }
}

/// One segment per tracker; segments of trackers that have not answered yet pulse.
struct SegmentedProgress: View {
    let done: Int
    let total: Int
    @State private var pulse = false
    var body: some View {
        HStack(spacing: 8) {
            ForEach(0..<total, id: \.self) { i in
                Capsule()
                    .fill(i < done ? cineLime : Color.white.opacity(pulse ? 0.42 : 0.16))
                    .frame(height: 8)
            }
        }
        .animation(.easeOut(duration: 0.3), value: done)
        .onAppear { withAnimation(.easeInOut(duration: 0.7).repeatForever(autoreverses: true)) { pulse = true } }
    }
}

/// Live telemetry for one opening session. Unknown fields are not zero.
struct TorrentLoadingMetrics: Equatable {
    var preloaded: Int64?
    var total: Int64?
    var seeders: Int?
    var peers: Int?
    var speed: Double?
    var speeds: [Double] = []

    mutating func update(_ status: TorrServerStatus) {
        preloaded = status.preloaded_bytes ?? status.loaded_size
        total = status.preload_size.flatMap { $0 > 0 ? $0 : nil }
        peers = status.active_peers
        seeders = status.connected_seeders
        speed = status.download_speed.flatMap { $0.isFinite && $0 >= 0 ? $0 / 1_048_576 : nil }
        if let speed {
            speeds.append(speed)
            if speeds.count > 40 { speeds.removeFirst(speeds.count - 40) }
        }
    }
}

@MainActor
final class TorrentOpeningState: ObservableObject {
    @Published var visible = false
    @Published private(set) var panelSuppressed = false
    @Published private(set) var playbackStarted = false
    /// Suppress the entire loading layer (including artwork) during HDMI
    /// switching, so the first decoded video frame is visible immediately.
    var showsOverlay: Bool { visible && !panelSuppressed && !playbackStarted }
    @Published var stage: TorrentStartProgress.Stage = .found
    @Published var label = ""
    @Published var metrics = TorrentLoadingMetrics()
    private var hash: String?

    func begin(label: String) {
        self.label = label
        hash = nil
        playbackStarted = false
        panelSuppressed = false
        metrics = TorrentLoadingMetrics()
        stage = .found
        visible = true
    }

    func attach(hash: String?, label: String) {
        if self.hash != hash {
            metrics = TorrentLoadingMetrics()
            self.hash = hash
            playbackStarted = false
            panelSuppressed = false
            stage = .found
        }
        self.label = label
        visible = true
    }

    func update(_ status: TorrServerStatus, hash: String) {
        if self.hash != hash { return }
        metrics.update(status)
        if (metrics.preloaded ?? 0) > 0 || (metrics.speed ?? 0) > 0 {
            advance(to: .buffering)
        } else if (metrics.peers ?? 0) > 0 {
            advance(to: .peers)
        }
    }

    func startPlaybackSession() {
        playbackStarted = false
    }

    func finishOpening() {
        playbackStarted = true
        visible = false
    }

    func hidePanelForDisplaySwitch() {
        panelSuppressed = true
    }

    func resetDisplaySwitch() {
        panelSuppressed = false
    }

    func advance(to next: TorrentStartProgress.Stage) {
        if next.rawValue > stage.rawValue { stage = next }
    }
}

/// Stages, bytes buffered, a progress bar, seeders/peers/speed and a live speed graph.
struct TorrentStartProgress: View {
    enum Stage: Int { case found, peers, buffering, opening }
    static let samples = 40
    let stage: Stage
    var metrics: TorrentLoadingMetrics
    private var preloaded: Int64 { max(0, metrics.preloaded ?? 0) }
    private var total: Int64 { max(0, metrics.total ?? 0) }

    private var fraction: Double? {
        switch stage {
        case .found, .peers: nil
        case .buffering: total > 0 ? Double(preloaded) / Double(total) : nil
        case .opening: nil
        }
    }

    private var amount: String {
        switch stage {
        case .found: L("Connecting to peers…")
        case .peers: L("Buffering")
        case .buffering:
            total > 0 ? String(format: L("%1$@ of %2$@"), ByteCountFormatter.string(fromByteCount: preloaded, countStyle: .file),
                               ByteCountFormatter.string(fromByteCount: total, countStyle: .file)) :
                (metrics.preloaded != nil ? L("Buffering") + " · " + ByteCountFormatter.string(fromByteCount: preloaded, countStyle: .file) : L("Buffering"))
        case .opening:
            metrics.preloaded.map { L("Loading video…") + " · " + ByteCountFormatter.string(fromByteCount: max(0, $0), countStyle: .file) } ?? L("Loading video…")
        }
    }

    private var eta: String? {
        guard stage == .buffering, total > preloaded, let speed = metrics.speed, speed > 0.05 else { return nil }
        let seconds = Int((Double(total - preloaded) / (speed * 1_048_576)).rounded(.up))
        return seconds > 0 && seconds < 600 ? String(format: L("≈ %d s left"), seconds) : nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            stages
            HStack(alignment: .firstTextBaseline) {
                Text(amount).font(PanelFont.headline).monospacedDigit()
                Spacer(minLength: 16)
                if let eta { Text(eta).font(PanelFont.body).foregroundStyle(.white.opacity(0.6)).monospacedDigit() }
            }
            StartProgressBar(fraction: fraction)
            HStack(spacing: 36) {
                if let seeders = metrics.seeders { stat("arrow.up", String(format: L("%d seeders"), seeders), tint: cineLime) }
                stat("person.2.fill", metrics.peers.map { String(format: L("%d peers"), $0) } ?? "–", tint: .white.opacity(0.72))
                Spacer(minLength: 16)
                stat("arrow.down", metrics.speed.map { String(format: "%.2f MB/s", $0) } ?? "–", tint: .white).fontWeight(.semibold).foregroundStyle(.white)
            }
            .font(PanelFont.meta).foregroundStyle(.white.opacity(0.72)).monospacedDigit()
            Sparkline(values: metrics.speeds, capacity: Self.samples).frame(height: 72)
            Text(L("Video opens automatically") + " · " + L("Press Menu to cancel"))
                .font(PanelFont.small).foregroundStyle(.white.opacity(0.42))
        }
    }

    private var stages: some View {
        let names = [L("Release found"), L("Peers connected"), L("Buffering"), L("Playback")]
        let current = max(1, stage.rawValue)
        return HStack(spacing: 12) {
            ForEach(Array(names.enumerated()), id: \.offset) { index, name in
                if index > 0 {
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.25))
                }
                HStack(spacing: 8) {
                    Image(systemName: index < current ? "checkmark.circle.fill" : index == current ? "circle.dotted" : "circle")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(index <= current ? cineLime : .white.opacity(0.3))
                    Text(name)
                        .lineLimit(1)
                        .fontWeight(index <= current ? .semibold : .regular)
                        .foregroundStyle(index <= current ? cineLime : .white.opacity(0.4))
                }
            }
        }
        .font(PanelFont.small)
        .animation(.easeInOut(duration: 0.2), value: stage)
    }

    private func stat(_ icon: String, _ text: String, tint: Color) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon).font(.system(size: 20, weight: .bold)).foregroundStyle(tint)
            Text(text)
        }
    }
}

private struct StartProgressBar: View {
    let fraction: Double?
    @State private var phase: CGFloat = 0
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.16))
                if let fraction {
                    Capsule()
                        .fill(cineLime)
                        .frame(width: max(0, g.size.width * min(max(fraction, 0), 1)))
                        .shadow(color: cineLime.opacity(0.55), radius: 8)
                        .animation(.easeOut(duration: 0.45), value: fraction)
                } else {
                    Capsule().fill(cineLime.opacity(0.85))
                        .frame(width: g.size.width * 0.25)
                        .offset(x: g.size.width * phase)
                        .onAppear { withAnimation(.easeInOut(duration: 1.1).repeatForever(autoreverses: true)) { phase = 0.75 } }
                }
            }
        }
        .frame(height: 10)
    }
}

/// Download speed over the last samples, right-aligned so it grows from the right edge.
struct Sparkline: View {
    let values: [Double]
    let capacity: Int
    var body: some View {
        GeometryReader { g in
            let points = Self.points(values, capacity: capacity, size: g.size)
            ZStack {
                if points.count > 1, let last = points.last {
                    Path { p in
                        p.move(to: CGPoint(x: points[0].x, y: g.size.height))
                        points.forEach { p.addLine(to: $0) }
                        p.addLine(to: CGPoint(x: last.x, y: g.size.height))
                        p.closeSubpath()
                    }
                    .fill(LinearGradient(colors: [cineLime.opacity(0.32), cineLime.opacity(0)], startPoint: .top, endPoint: .bottom))
                    Path { p in p.addLines(points) }
                        .stroke(cineLime, style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
                    Circle().fill(cineLime).frame(width: 10, height: 10).position(last)
                } else {
                    Rectangle().fill(Color.white.opacity(0.1)).frame(height: 2)
                        .frame(maxHeight: .infinity, alignment: .bottom)
                }
            }
            .animation(.easeOut(duration: 0.4), value: values)
        }
    }

    static func points(_ values: [Double], capacity: Int, size: CGSize) -> [CGPoint] {
        guard !values.isEmpty else { return [] }
        let top = max(values.max() ?? 0, 0.5)
        let step = size.width / CGFloat(max(capacity - 1, 1))
        return values.enumerated().map { i, v in
            CGPoint(x: size.width - CGFloat(values.count - 1 - i) * step,
                    y: size.height - 5 - (size.height - 10) * CGFloat(v / top))
        }
    }
}

/// Keep the video surface visible during network stalls; the renderer
/// retains its last decoded frame. Report only small live status text.
private struct RebufferStatus: View {
    let metrics: TorrentLoadingMetrics

    var body: some View {
        HStack(spacing: 14) {
            ProgressView().scaleEffect(0.65)
            Text(L("Buffering video…"))
            if let speed = metrics.speed {
                Text(String(format: "%.2f MB/s", speed))
                    .monospacedDigit()
            }
            if let peers = metrics.peers {
                Text(String(format: L("%d peers"), peers))
                    .monospacedDigit()
            }
        }
        .font(.caption2.weight(.medium))
        .foregroundStyle(.white.opacity(0.85))
        .padding(.horizontal, 22)
        .padding(.vertical, 12)
        .background(.black.opacity(0.48), in: Capsule())
        .allowsHitTesting(false)
        .accessibilityIdentifier("playback.rebuffering")
    }
}

/// Shown under the opening video instead of a black loading screen: the same panel over the film's art.
struct TorrentOpeningOverlay: View {
    let film: Title
    @ObservedObject var opening: TorrentOpeningState

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let url = film.backdropURL {
                RemoteImage(url: url, fit: .fill) { Color.clear }
                    .ignoresSafeArea()
                    .blur(radius: 60)
                    .overlay(Color.black.opacity(0.45).ignoresSafeArea())
            }
            VStack(alignment: .leading, spacing: 36) {
                VStack(alignment: .leading, spacing: 10) {
                    Text(film.name).font(PanelFont.title).lineLimit(1)
                    if !opening.label.isEmpty {
                        Text(opening.label).font(PanelFont.body).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
                    }
                }
                TorrentStartProgress(stage: opening.stage, metrics: opening.metrics)
            }
            .padding(.horizontal, 64).padding(.top, 56).padding(.bottom, 48)
            .frame(width: 1100)
            .glassEffect(.regular, in: .rect(cornerRadius: 48, style: .continuous))
        }
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
    }
}

struct QualityRow: View {
    let title: String
    var detail = ""
    var icon: String? = nil
    var checked = false
    var caption = ""
    let action: () -> Void
    @FocusState private var focused: Bool
    var body: some View {
        Button(action: action) {
            HStack(spacing: 22) {
                if let icon {
                    Image(systemName: icon)
                        .font(.system(size: 25, weight: .semibold))
                        .frame(width: 56, height: 56)
                        .background(Circle().fill(Color.white.opacity(focused ? 0.2 : 0.12)))
                }
                VStack(alignment: .leading, spacing: 4) {
                    Marquee(title, active: focused).font(PanelFont.headline)
                    if !detail.isEmpty {
                        Marquee(detail, active: focused).font(PanelFont.meta).foregroundStyle(.white.opacity(0.6))
                    }
                    if !caption.isEmpty {
                        Marquee(caption, active: focused).font(PanelFont.tiny).foregroundStyle(.white.opacity(0.6))
                    }
                }
                Spacer(minLength: 16)
                if checked { Image(systemName: "checkmark").font(.system(size: 25, weight: .bold)).foregroundStyle(cineLime) }
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 18)
            .frame(minHeight: 92)
            .foregroundStyle(.white)
            .background { FocusFrost(focused: focused) }
            .scaleEffect(focused ? 1.03 : 1)
            .animation(.easeOut(duration: 0.18), value: focused)
            .contentShape(Rectangle())
        }
        .buttonStyle(LabelOnlyButtonStyle())
        .focusEffectDisabled()
        .focused($focused)
        .accessibilityAddTraits(checked ? .isSelected : [])
    }
}

private struct FocusWhen: ViewModifier {
    let enabled: Bool
    let focus: FocusState<Bool>.Binding
    func body(content: Content) -> some View {
        if enabled { content.focused(focus) } else { content }
    }
}

// MARK: Players

struct PlaybackLoadingView: View {
    let item: PlaybackItem
    let started: Bool

    var body: some View {
        VStack(spacing: 24) {
            ProgressView().scaleEffect(1.35)
                .padding(.bottom, 8)
            Text(L(started ? "Buffering video…" : "Loading video…"))
                .font(.title3.bold())
                .accessibilityIdentifier("playback.loading")
            if !item.label.isEmpty {
                Text(item.label).font(.callout).foregroundStyle(.secondary)
                    .lineLimit(1).frame(maxWidth: 1000)
            }
            if !started && (item.initialPeers != nil || item.initialSpeed != nil || item.initialSeeders != nil) {
                HStack(spacing: 24) {
                    if let seeders = item.initialSeeders {
                        Label(String(format: L("%d seeders"), seeders), systemImage: "arrow.up.circle")
                    }
                    if let peers = item.initialPeers {
                        Label(String(format: L("%d peers"), peers), systemImage: "person.2")
                    }
                    if let speed = item.initialSpeed, speed > 0 {
                        Label(String(format: "%.1f MB/s", speed), systemImage: "arrow.down")
                    }
                }
                .font(.callout.monospacedDigit())
                Text(L("Last measured before playback")).font(.caption).foregroundStyle(.secondary)
            }
            Text(L("Press Menu to cancel")).font(.caption).foregroundStyle(.secondary)
        }
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .contain)
    }
}

private func filmMetadata(_ film: Title) -> String {
    ([film.year.map(String.init), film.runtime.map { "\($0) min" }, film.certification].compactMap { $0 }
        + film.genres).joined(separator: " · ")
}

private struct FilmInfoContent: View {
    let film: Title
    var playbackDuration: Double = 0
    var onBeginning: (() -> Void)? = nil
    var onClose: (() -> Void)? = nil
    var playback: PlaybackItem? = nil
    @State private var navigationTask: Task<Void, Never>?
    @State private var navigationFailed = false
    @State private var enriched: Title?
    @FocusState private var beginningFocused: Bool

    private var display: Title { enriched ?? film }
    private var runtime: Int? {
        display.runtime ?? (playbackDuration.isFinite && playbackDuration > 0 ? Int((playbackDuration / 60).rounded()) : nil)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 64) {
            VStack(alignment: .leading, spacing: 16) {
                Text(display.name).font(.title2.bold())
                if let episode = playback?.episode {
                    Text([episode.label, episode.name].compactMap { $0 }.joined(separator: " · "))
                        .font(.headline).foregroundStyle(.secondary)
                }
                HStack(spacing: 18) {
                    if let year = display.year { Text(String(year)) }
                    if let runtime { Label("\(runtime) min", systemImage: "clock") }
                    if let age = display.certification { AgeBadge(value: age) }
                    if !display.genres.isEmpty { Text(display.genres.joined(separator: " · ")) }
                }.font(.callout).foregroundStyle(.secondary)
                if !display.countries.isEmpty {
                    Label(display.countries.joined(separator: ", "), systemImage: "globe")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let original = display.originalName, original != display.name {
                    Text(original).font(.caption).foregroundStyle(.secondary)
                }
                ScrollView {
                    Text(display.overview).font(.callout)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }.frame(maxHeight: 225).scrollClipDisabled()
            }.frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .leading, spacing: 20) {
                Text(L("Ratings")).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                CatalogRatings(title: display, language: Localizer.language, spacing: 14)
                if let onBeginning {
                    Button(action: onBeginning) {
                        Label(L("From Beginning"), systemImage: "backward.end.fill")
                    }
                    .buttonStyle(.glass)
                    .buttonBorderShape(.capsule)
                    .focused($beginningFocused)
                    .onMoveCommand { direction in
                        if direction == .up { onClose?() }
                    }
                }
                if let previous = playback?.previousEpisode {
                    Button { navigate(previous) } label: {
                        Label(L("Previous episode"), systemImage: "backward.end.fill")
                    }
                    .buttonStyle(.glass)
                    .buttonBorderShape(.capsule)
                    .disabled(navigationTask != nil)
                }
                if let next = playback?.nextEpisode {
                    Button { navigate(next) } label: {
                        Label(L("Next episode"), systemImage: "forward.end.fill")
                    }
                    .buttonStyle(.glass)
                    .buttonBorderShape(.capsule)
                    .disabled(navigationTask != nil)
                }
            }.frame(minWidth: 350, alignment: .leading)
        }
        .padding(32)
        .frame(maxWidth: .infinity, alignment: .leading)
        .environment(\.colorScheme, .dark)
        .defaultFocus($beginningFocused, true)
        .onMoveCommand { direction in
            if direction == .up { onClose?() }
        }
        .alert(L("Episode unavailable"), isPresented: $navigationFailed) {
            Button(L("OK"), role: .cancel) {}
        }
        .onDisappear { navigationTask?.cancel() }
        .task(id: film.id) {
            let fixtures = ProcessInfo.processInfo.arguments.contains("-UITestFixtures")
            let store = TitleDetailsStore.shared(language: Localizer.language, fixtures: fixtures)
            if let cached = store.details[film.id] { apply(cached) }
            else {
                await store.load(film)
                if let loaded = store.details[film.id] { apply(loaded) }
            }
        }
    }

    private func navigate(_ load: @escaping @MainActor () async throws -> PlaybackItem) {
        guard navigationTask == nil, let change = playback?.changeEpisode else { return }
        navigationTask = Task { @MainActor in
            defer { navigationTask = nil }
            do {
                let item = try await load()
                guard !Task.isCancelled else { return }
                change(item)
            } catch {
                if !Task.isCancelled { navigationFailed = true }
            }
        }
    }

    private func apply(_ details: TitleDetails) {
        var value = details.title
        if !details.countries.isEmpty { value.countries = details.countries }
        if value.ratings == nil { value.ratings = film.ratings }
        if value.runtime == nil { value.runtime = film.runtime }
        if value.countries.isEmpty { value.countries = film.countries }
        enriched = value
    }
}

private struct FilmInfoPanel: View {
    let film: Title
    let playbackDuration: Double
    let onBeginning: () -> Void
    let onClose: () -> Void
    let playback: PlaybackItem
    var body: some View {
        FilmInfoContent(film: film, playbackDuration: playbackDuration, onBeginning: onBeginning, onClose: onClose, playback: playback)
            .glassEffect(.regular, in: .rect(cornerRadius: 36))
            .focusSection()
    }
}

#if canImport(KSPlayerUI)
/// FFmpeg-based player for torrent files: MKV, HEVC, HDR10, Dolby Vision, DTS/TrueHD audio.
struct TorrentPlayerView: View {
    let item: PlaybackItem
    @ObservedObject var opening: TorrentOpeningState
    var onValidated: () -> Void = {}
    let onFailure: (String) -> Void
    @StateObject private var coordinator = KSVideoPlayer.Coordinator()
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var progressRecorder = PlaybackProgressRecorder()
    @State private var zoomStore = VideoZoomStore.active
    @State private var zoomRestored = false
    @State private var needsInitialCrop = false
    @State private var fillVideo = false
    @State private var videoSize: CGSize = .zero
    @State private var activeFraction: CGFloat = 1
    @State private var cropTask: Task<Void, Never>?
    @State private var hasStarted = false
    @State private var readyTask: Task<Void, Never>?
    @State private var rebufferTask: Task<Void, Never>?
    @State private var rebufferIndicator = false
    @State private var subtitleStore = SubtitlePreferenceStore.active
    @State private var subtitlePreference = SubtitlePreferenceStore.active.load() ?? .off
    @State private var playbackValidated = false
    @State private var preparationRequested = false
    @State private var buffering = true
    @State private var reportedFailure = false
    @State private var controls = false
    @State private var hideTask: Task<Void, Never>?
    @State private var menu: TrackMenu?
    @State private var current = 0.0
    @State private var duration = 0.0
    @State private var buffered = 0.0
    @State private var seekTarget: Double?
    @State private var scrubWasPlaying = false
    @State private var holdTask: Task<Void, Never>?
    @State private var clickTask: Task<Void, Never>?
    @State private var moveFallbackTask: Task<Void, Never>?
    @State private var lastGestureTime = Date.distantPast
    @State private var pipAvailable = false
    @State private var trackRevision = 0
    @State private var showPlaylistPicker = false
    @AppStorage(PlaylistStorage.revisionKey) private var playlistRevision = 0
    @FocusState private var focus: Control?

    private enum Control: Hashable { case reveal, timeline, play, back, forward, audio, subtitles, speed, zoom, pip, information, playlist }
    private enum TrackMenu: String { case audio, subtitles, speed, zoom, information }

    private var videoOptions: KSOptions {
        coordinator.onStateChanged = { _, state in
            Task { @MainActor in
                synchronizeAudio()
                updateVideoSize()
                if state == .readyToPlay || state == .buffering || state == .bufferFinished {
                    validateAndStart()
                    if coordinator.playerLayer?.state == .bufferFinished { markPlaybackStarted() }
                }
            }
        }
        coordinator.onPlay = { time, total in
            if time.isFinite { current = max(0, time) }
            if total.isFinite { duration = max(0, total) }
            if let layer = coordinator.playerLayer { buffered = max(0, layer.player.playableTime) }
            updateVideoSize()
            restoreSubtitles()
            if zoomRestored, needsInitialCrop, playbackValidated, fillVideo,
               currentPixelBuffer() != nil {
                needsInitialCrop = false
                detectCrop()
            }
            if playbackValidated, hasStarted {
                progressRecorder.record(item, time: current, duration: duration)
            }
            updatePiP()
            if !playbackValidated { validateAndStart() }
            synchronizeAudio()
            if playbackValidated, !hasStarted, time.isFinite, time > 0.1 { markPlaybackStarted() }
        }
        return options
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VideoViewport(coordinator: coordinator, url: item.url, options: videoOptions,
                          fill: fillVideo, videoSize: videoSize, activeFraction: activeFraction)
                .ignoresSafeArea()
                .accessibilityHidden(true)
            if hasStarted && buffering && rebufferIndicator {
                VStack {
                    Spacer()
                    RebufferStatus(metrics: opening.metrics)
                        .padding(.bottom, 64)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .allowsHitTesting(false)
            }
            if controls && !buffering && menu == nil {
                controlPanel
            } else if menu == nil {
                Button {
                    if !buffering { showControls() }
                } label: {
                    // A tiny remote-focus target, never a full-screen button surface.
                    // A native tvOS focus highlight must not cover the decoded video.
                    Color.clear.frame(width: 2, height: 2).contentShape(Rectangle())
                }
                .buttonStyle(LabelOnlyButtonStyle())
                .focusEffectDisabled()
                .frame(width: 2, height: 2)
                .focused($focus, equals: .reveal)
                .accessibilityLabel(L("Playback controls"))
                .onMoveCommand { direction in
                    guard !buffering else { return }
                    if direction == .up || direction == .down { showControls() }
                    if direction == .down { focus = .timeline }
                    if direction == .left || direction == .right { fallbackMove(direction == .left ? -1 : 1) }
                }
            }
            if let menu, !buffering {
                if menu == .information, let film = item.film {
                    VStack {
                        Spacer()
                        FilmInfoPanel(film: film, playbackDuration: duration, onBeginning: {
                            coordinator.seek(time: 0); closeMenu()
                        }, onClose: { closeMenu() }, playback: item)
                        .padding(.horizontal, 90)
                        .padding(.bottom, 60)
                    }
                    .onMoveCommand { direction in
                        if direction == .up { closeMenu() }
                    }
                    .transition(.opacity)
                } else { trackPanel(menu) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea()
        .environment(\.colorScheme, .dark)
        .defaultFocus($focus, .reveal)
        .onAppear {
            MusicPlayer.shared.pauseForVideo()
            focus = .reveal
            coordinator.isMaskShow = false
            if !zoomRestored {
                let preference = zoomStore.load(item.progressKey)
                fillVideo = preference.fill
                activeFraction = preference.crop(for: item.zoomSource) ?? 1
                needsInitialCrop = preference.fill
                zoomRestored = true
            }
            if !hasStarted {
                opening.startPlaybackSession()
                opening.attach(hash: item.sourceHash, label: item.label)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name.AVDisplayManagerModeSwitchStart)) { _ in
            if !hasStarted || buffering { opening.hidePanelForDisplaySwitch() }
        }
        .task(id: buffering) {
            guard buffering, let hash = item.sourceHash, let torr = TorrServerStream.configured else { return }
            while !Task.isCancelled {
                if let status = try? await torr.status(hash), !Task.isCancelled {
                    opening.update(status, hash: hash)
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
        .background(RemotePlaybackGestures(
            zoomEnabled: hasStarted && !buffering && menu == nil && !showPlaylistPicker && seekTarget == nil,
            seekEnabled: hasStarted && !buffering && menu == nil && !showPlaylistPicker && canSeek && (focus == .timeline || focus == .reveal),
            panEnabled: hasStarted && !buffering && menu == nil && !showPlaylistPicker && canSeek && (focus == .timeline || focus == .reveal),
            toggleZoom: { setFill(!fillVideo) },
            click: { direction in remoteClick(direction) },
            hold: { direction, began in remoteHold(direction, began: began) },
            panChange: { delta, velocity, state in remotePan(delta: delta, velocity: velocity, state: state) }
        ))
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { saveProgress() }
        }
        .onReceive(coordinator.$state) { state in
            switch state {
            case .initialized, .preparing, .readyToPlay, .buffering:
                readyTask?.cancel()
                readyTask = nil
                buffering = true
                if !hasStarted {
                    opening.visible = true
                    if state == .readyToPlay { opening.advance(to: .opening) }
                } else if rebufferTask == nil {
                    opening.visible = false
                    rebufferTask = Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(750))
                        guard !Task.isCancelled, buffering else { return }
                        // HDMI format changes may blank the TV without a network stall.
                        while !Task.isCancelled, displayModeSwitching {
                            try? await Task.sleep(for: .milliseconds(150))
                        }
                        guard !Task.isCancelled, buffering else { return }
                        rebufferIndicator = true
                    }
                }
                restoreSubtitles()
                menu = nil
                hideTask?.cancel()
                if state == .readyToPlay {
                    trackRevision += 1
                    validateAndStart()
                }
            case .bufferFinished:
                validateAndStart()
                markPlaybackStarted()
            case .paused:
                readyTask?.cancel(); readyTask = nil
                rebufferTask?.cancel(); rebufferTask = nil
                rebufferIndicator = false
                saveProgress()
                if hasStarted { buffering = false; opening.visible = false; showControls() }
            case .playedToTheEnd:
                readyTask?.cancel(); readyTask = nil
                rebufferTask?.cancel(); rebufferTask = nil
                rebufferIndicator = false
                if playbackValidated { progressRecorder.finish(item) }
                if hasStarted { buffering = false; opening.visible = false; showControls() }
            case .error:
                if !reportedFailure {
                    reportedFailure = true
                    rebufferIndicator = false
                    opening.visible = false
                    onFailure(L("This video could not be played. Choose another release."))
                }
            @unknown default: break
            }
        }
        .onChange(of: focus) { _, _ in if controls && menu == nil { scheduleHide() } }
        .fullScreenCover(isPresented: $showPlaylistPicker, onDismiss: {
            controls = true
            focus = .playlist
            scheduleHide()
        }) {
            if let film = item.film {
                PlaylistPicker(title: film, includesLibrary: false)
            }
        }
        .onPlayPauseCommand {
            if seekTarget != nil { commitScrub(resume: true) }
            else if !buffering { togglePlayback() }
        }
        .onExitCommand {
            if menu != nil { closeMenu() }
            else if seekTarget != nil { cancelScrub() }
            else if buffering { dismiss() }
            else if controls { hideControls() }
            else { dismiss() }
        }
        .task {
            // Recover from a missed readiness notification and ensure the loading
            // screen cannot remain indefinitely on an older device.
            let deadline = ContinuousClock.now + .seconds(60)
            while !Task.isCancelled, !hasStarted, !reportedFailure {
                if displayModeSwitching { opening.hidePanelForDisplaySwitch() }
                if let layer = coordinator.playerLayer {
                    synchronizeAudio()
                    if layer.state == .initialized, !preparationRequested {
                        preparationRequested = true
                        layer.prepareToPlay()
                    }
                    if layer.player.isReadyToPlay {
                        validateAndStart()
                    }
                    if layer.state == .bufferFinished {
                        markPlaybackStarted()
                    }
                }
                if ContinuousClock.now >= deadline {
                    rejectPlayback(L("Video preparation timed out."))
                    return
                }
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
        .onDisappear { hideTask?.cancel(); holdTask?.cancel(); clickTask?.cancel(); moveFallbackTask?.cancel(); cropTask?.cancel(); readyTask?.cancel(); rebufferTask?.cancel(); saveProgress(); opening.visible = false }
    }

    private func updateVideoSize() {
        guard let size = coordinator.playerLayer?.player.naturalSize, size.width > 0, size.height > 0,
              size.width.isFinite, size.height.isFinite, (0.5...4).contains(size.width / size.height),
              size != videoSize else { return }
        videoSize = size
    }

    private func saveProgress() {
        guard playbackValidated, hasStarted else { return }
        progressRecorder.record(item, time: current, duration: duration, force: true)
    }

    private var displayModeSwitching: Bool {
        coordinator.playerLayer?.player.view.window?.avDisplayManager.isDisplayModeSwitchInProgress == true
    }

    private func markPlaybackStarted() {
        guard playbackValidated, !reportedFailure, readyTask == nil else { return }
        rebufferTask?.cancel()
        rebufferTask = nil
        if !hasStarted { opening.advance(to: .opening) }
        readyTask = Task { @MainActor in
            defer { if !Task.isCancelled { readyTask = nil } }
            // Readiness alone may precede HDMI mode matching or a new
            // buffering event. Keep the existing panel until playback settles.
            let initialTime = coordinator.playerLayer?.player.currentPlaybackTime ?? 0
            try? await Task.sleep(for: .milliseconds(650))
            while !Task.isCancelled, displayModeSwitching {
                try? await Task.sleep(for: .milliseconds(150))
            }
            // On the initial opening, require time to actually advance
            // rather than treating a metadata/seek readiness event as playback.
            if !hasStarted {
                let deadline = ContinuousClock.now + .seconds(2)
                while !Task.isCancelled, ContinuousClock.now < deadline,
                      coordinator.playerLayer?.state == .bufferFinished,
                      (coordinator.playerLayer?.player.currentPlaybackTime ?? 0) <= initialTime + 0.05 {
                    try? await Task.sleep(for: .milliseconds(150))
                }
            }
            guard !Task.isCancelled, !reportedFailure,
                  coordinator.playerLayer?.state == .bufferFinished, !displayModeSwitching else { return }
            if !hasStarted, (coordinator.playerLayer?.player.currentPlaybackTime ?? 0) <= initialTime + 0.05 { return }
            synchronizeAudio()
            restoreSubtitles()
            let first = !hasStarted
            hasStarted = true
            buffering = false
            rebufferIndicator = false
            opening.finishOpening()
            opening.resetDisplaySwitch()
            updatePiP()
            if first {
                onValidated()
                // Start with an unobstructed picture. Remote input or pause
                // reveals the transport controls, not decoder readiness.
                hideTask?.cancel()
                controls = false
                focus = .reveal
            } else if controls {
                scheduleHide()
            } else {
                focus = .reveal
            }
        }
    }

    private func validateAndStart() {
        guard !playbackValidated, !reportedFailure, let layer = coordinator.playerLayer,
              layer.player.isReadyToPlay else { return }
        // Some decoders report readiness before all track metadata arrives.
        if item.film?.kind == .movie && (!layer.player.duration.isFinite || layer.player.duration <= 0) { return }
        guard PlaybackValidation.completeMovie(layer.player.duration, film: item.film) else {
            rejectPlayback(L("This video is not a complete movie."))
            return
        }
        let profileLanguage = item.profileAudioLanguage ?? Localizer.language
        let requested = item.preferredAudioLanguages ?? TorrentPreferences.languages(for: profileLanguage)
        let order = [profileLanguage] + AppLanguage.allCases.filter { $0 != profileLanguage }
        let tracks = layer.player.tracks(mediaType: .audio)
        guard !tracks.isEmpty else { return }
        let selected = order.filter(requested.contains).lazy.compactMap { language in
            tracks.first { PlaybackValidation.languageMatches($0.languageCode, language) }
        }.first
        guard let selected else {
            rejectPlayback(L("No audio track in your selected language."))
            return
        }
        playbackValidated = true
        restoreSubtitles()
        // Selecting an already active track may needlessly reinitialize decoding.
        if !selected.isEnabled { layer.player.select(track: selected) }
        synchronizeAudio()
        // Do not restart an already running decoder.
        if !layer.state.isPlaying { layer.play() }
    }

    // Keep the coordinator and current decoder in agreement, including after
    // audio-track changes or decoder replacement. Never use a stale callback's
    // player instance to change the current audio state.
    private func synchronizeAudio() {
        guard let player = coordinator.playerLayer?.player else { return }
        let muted = !playbackValidated || reportedFailure
        if coordinator.isMuted != muted { coordinator.isMuted = muted }
        if player.isMuted != muted { player.isMuted = muted }
        if !muted && player.playbackVolume != coordinator.playbackVolume {
            player.playbackVolume = coordinator.playbackVolume
        }
    }

    private func rejectPlayback(_ message: String) {
        guard !reportedFailure else { return }
        reportedFailure = true
        rebufferIndicator = false
        opening.visible = false
        synchronizeAudio()
        coordinator.playerLayer?.pause()
        onFailure(message)
    }

    private var audioTracks: [any MediaPlayerTrack] {
        _ = trackRevision
        return coordinator.playerLayer?.player.tracks(mediaType: .audio) ?? []
    }
    private var subtitleTracks: [any SubtitleInfo] {
        _ = trackRevision
        return coordinator.playerLayer?.subtitleModel.subtitleInfos ?? []
    }
    private func selectSubtitle(_ track: (any SubtitleInfo)?) {
        let preference = track.map { SubtitlePreference(enabled: true, language: $0.languageCode, name: $0.name) } ?? .off
        subtitleStore.save(preference)
        subtitlePreference = preference
        if let layer = coordinator.playerLayer {
            layer.options.autoSelectEmbedSubtitle = false
            layer.select(subtitleInfo: track)
            layer.select(subtitleInfo: nil, isSecondary: true)
            layer.subtitleView.isHidden = !preference.enabled
            if !preference.enabled { layer.subtitleModel.cleanParts() }
        }
        trackRevision += 1
        closeMenu()
    }

    private func restoreSubtitles() {
        guard let layer = coordinator.playerLayer else { return }
        let preference = subtitlePreference
        layer.options.autoSelectEmbedSubtitle = false
        // Disabling selection alone is insufficient if the decoder has
        // retained subtitle parts or reselects an embedded forced track.
        layer.subtitleView.isHidden = !preference.enabled
        let selected = layer.subtitleModel.selectedSubtitleInfo
        if !preference.enabled {
            if selected != nil { layer.select(subtitleInfo: nil) }
            if layer.subtitleModel.secondarySubtitleInfo != nil { layer.select(subtitleInfo: nil, isSecondary: true) }
            if !layer.subtitleModel.parts.isEmpty { layer.subtitleModel.cleanParts() }
        } else if let track = layer.subtitleModel.subtitleInfos.first(where: { preference.matches(name: $0.name, language: $0.languageCode, profile: item.profileAudioLanguage ?? Localizer.language) })
            ?? preference.preferredLanguage.flatMap({ language in
                layer.subtitleModel.subtitleInfos.first { PlaybackValidation.languageMatches($0.languageCode, language) }
            }) {
            if selected?.subtitleID != track.subtitleID { layer.select(subtitleInfo: track) }
        } else if selected != nil {
            layer.select(subtitleInfo: nil)
        }
    }

    private var canSeek: Bool { duration > 0 && coordinator.playerLayer?.player.seekable == true }
    private var isPlaying: Bool { coordinator.state.isPlaying }
    private var isInPlaylist: Bool {
        _ = playlistRevision
        return item.film.map { PlaylistStorage.active.contains($0.id) } ?? false
    }

    private var controlPanel: some View {
        VStack {
            Spacer()
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .bottom, spacing: 36) {
                    VStack(alignment: .leading, spacing: 8) {
                        if let film = item.film {
                            Text(filmMetadata(film)).font(.caption.weight(.medium))
                                .foregroundStyle(.white.opacity(0.85)).lineLimit(1)
                        }
                        Text([item.film?.name ?? item.label, item.episode?.label].compactMap { $0 }.joined(separator: " · "))
                            .font(.largeTitle.bold()).lineLimit(2)
                            .frame(maxWidth: 1000, alignment: .leading)
                    }
                    Spacer(minLength: 10)
                    HStack(spacing: 16) {
                            if item.film != nil {
                                playerButton(.playlist, isInPlaylist ? "checkmark" : "plus", L("Playlists")) {
                                    hideTask?.cancel()
                                    showPlaylistPicker = true
                                }
                            }
                            if !audioTracks.isEmpty {
                                playerButton(.audio, "waveform", L("Audio")) { openMenu(.audio) }
                            }
                            if !subtitleTracks.isEmpty {
                                playerButton(.subtitles, "captions.bubble", L("Subtitles")) { openMenu(.subtitles) }
                            }
                            playerButton(.speed, "speedometer", L("Playback Speed")) { openMenu(.speed) }
                            playerButton(.zoom, "arrow.up.left.and.down.right.magnifyingglass", L("Zoom")) { openMenu(.zoom) }
                            if pipAvailable {
                                playerButton(.pip, "pip", L("Picture in Picture")) { startPiP() }
                            }
                    }
                }
                Button {
                    if seekTarget != nil { commitScrub(resume: true) }
                    else { togglePlayback() }
                    scheduleHide()
                } label: {
                    GeometryReader { g in
                        let width = g.size.width
                        let played = ratio(seekTarget ?? current)
                        let x = width * played
                        VStack(alignment: .leading, spacing: 8) {
                            ZStack(alignment: .leading) {
                                Capsule().fill(.white.opacity(0.18))
                                Capsule().fill(.white.opacity(0.32))
                                    .frame(width: width * ratio(buffered))
                                Capsule().fill(.white).frame(width: x)
                            }
                            .frame(height: 14)
                            .overlay {
                                Capsule().strokeBorder(.white.opacity(0.35), lineWidth: 1)
                            }
                            ZStack(alignment: .leading) {
                                HStack {
                                    Spacer()
                                    Text("-" + clock(max(0, duration - (seekTarget ?? current))))
                                }
                                HStack(spacing: 8) {
                                    Text(clock(seekTarget ?? current))
                                    Image(systemName: isPlaying ? "pause.circle" : "play.circle")
                                }
                                .offset(x: max(0, min(width - 180, x - 40)))
                            }
                            .font(.caption.weight(.medium).monospacedDigit())
                        }
                    }
                    .frame(height: 52)
                    .contentShape(Rectangle())
                }
                .buttonStyle(LabelOnlyButtonStyle())
                .focusEffectDisabled()
                .focused($focus, equals: .timeline)
                .accessibilityLabel(L("Seek"))
                .accessibilityValue(clock(seekTarget ?? current))
                .onMoveCommand { direction in
                    if direction == .down, item.film != nil {
                        openMenu(.information)
                        return
                    }
                    // Keep the focus-command path for remotes that deliver only
                    // move events. The gesture path cancels this fallback.
                    if direction == .left || direction == .right { fallbackMove(direction == .left ? -1 : 1) }
                }
                if item.film != nil {
                    Button { openMenu(.information) } label: {
                        Text(L("Information"))
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(focus == .information ? Color.black : Color.white)
                            .padding(.horizontal, 12)
                    }
                    .buttonStyle(.glass)
                    .buttonBorderShape(.capsule)
                    .focused($focus, equals: .information)
                    .onMoveCommand { direction in
                        if direction == .up { focus = .timeline }
                        else if direction == .down { openMenu(.information) }
                    }
                }
            }
            .padding(.horizontal, 100)
            .padding(.top, 120)
            .padding(.bottom, 50)
            .background(alignment: .bottom) {
                LinearGradient(colors: [.clear, .black.opacity(0.55), .black.opacity(0.88)], startPoint: .top, endPoint: .bottom)
                    .allowsHitTesting(false)
            }
            .focusSection()
        }
        .foregroundStyle(.white)
        .transition(.opacity)
    }

    private func playerButton(_ id: Control, _ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button {
            action()
            scheduleHide()
        } label: {
            Image(systemName: symbol)
                .resizable()
                .scaledToFit()
                .frame(width: 27, height: 27)
                .foregroundStyle(focus == id ? Color.black : Color.white)
                .frame(width: 42, height: 42)
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .focused($focus, equals: id)
        .accessibilityLabel(label)
    }

    private func trackPanel(_ selected: TrackMenu) -> some View {
        ZStack {
            Color.black.opacity(0.4).ignoresSafeArea()
            VStack(alignment: .leading, spacing: 14) {
                Text(L(menuTitle(selected))).font(.title3.bold())
                ScrollView {
                    VStack(spacing: 4) {
                        switch selected {
                        case .audio:
                            ForEach(audioTracks, id: \.trackID) { track in
                                QualityRow(title: trackLabel(track.name, language: track.languageCode), detail: track.description, checked: track.isEnabled) {
                                    coordinator.playerLayer?.player.select(track: track)
                                    trackRevision += 1
                                    closeMenu()
                                }
                            }
                        case .subtitles:
                            QualityRow(title: L("Off"), checked: !subtitlePreference.enabled || coordinator.playerLayer?.subtitleModel.selectedSubtitleInfo == nil) {
                                selectSubtitle(nil)
                            }
                            ForEach(subtitleTracks, id: \.subtitleID) { track in
                                QualityRow(title: trackLabel(track.name, language: track.languageCode), checked: coordinator.playerLayer?.subtitleModel.selectedSubtitleInfo?.subtitleID == track.subtitleID) {
                                    selectSubtitle(track)
                                }
                            }
                        case .speed:
                            ForEach([Float(0.5), 0.75, 1, 1.25, 1.5, 2], id: \.self) { rate in
                                QualityRow(title: String(format: "%g×", rate), checked: coordinator.playbackRate == rate) {
                                    coordinator.playbackRate = rate; closeMenu()
                                }
                            }
                        case .information:
                            EmptyView()
                        case .zoom:
                            QualityRow(title: L("Fit"), checked: !fillVideo) {
                                setFill(false); closeMenu()
                            }
                            QualityRow(title: L("Fill"), checked: fillVideo) {
                                setFill(true); closeMenu()
                            }
                        }
                    }
                    .padding(.horizontal, 40)
                    .padding(.vertical, 40)
                }
                .scrollIndicators(.visible)
                .scrollClipDisabled()
                .frame(height: CGFloat(min(trackCount(selected), 6)) * 96 + 80)
            }
            .padding(30)
            .frame(width: 740)
            .glassEffect(.regular, in: .rect(cornerRadius: 40))
            .focusSection()
        }
    }

    private func trackCount(_ selected: TrackMenu) -> Int {
        switch selected {
        case .audio: max(1, audioTracks.count)
        case .subtitles: subtitleTracks.count + 1
        case .speed: 6
        case .zoom: 2
        case .information: 1
        }
    }
    private func trackLabel(_ name: String, language: String?) -> String {
        guard let language, let localized = Locale.current.localizedString(forLanguageCode: language) else { return name }
        if name.isEmpty || name.lowercased() == language.lowercased() { return localized }
        return localized + " · " + name
    }
    private func menuTitle(_ value: TrackMenu) -> String {
        switch value {
        case .audio: "Audio"
        case .subtitles: "Subtitles"
        case .speed: "Playback Speed"
        case .zoom: "Zoom"
        case .information: "Information"
        }
    }
    private func openMenu(_ value: TrackMenu) {
        guard hasStarted, !buffering, controls, menu == nil else { return }
        hideTask?.cancel()
        if seekTarget != nil { cancelScrub() }
        trackRevision += 1
        menu = value
        focus = nil
    }
    private func closeMenu() {
        guard let old = menu else { return }
        menu = nil
        switch old {
        case .audio: focus = .audio
        case .subtitles: focus = .subtitles
        case .speed: focus = .speed
        case .zoom: focus = .zoom
        case .information:
            controls = true
            focus = .timeline
        }
        scheduleHide()
    }
    private func ratio(_ value: Double) -> Double {
        guard duration > 0, value.isFinite else { return 0 }
        return max(0, min(1, value / duration))
    }
    private func clock(_ value: Double) -> String {
        let seconds = Int(max(0, min(value.isFinite ? value : 0, 360000)))
        return seconds >= 3600 ? String(format: "%d:%02d:%02d", seconds/3600, seconds/60%60, seconds%60) : String(format: "%d:%02d", seconds/60, seconds%60)
    }
    private func setFill(_ value: Bool) {
        cropTask?.cancel()
        updateVideoSize()
        fillVideo = value
        activeFraction = 1
        needsInitialCrop = false
        zoomStore.save(VideoZoomPreference(fill: value), titleID: item.progressKey)
        guard value else { return }
        detectCrop()
    }

    private func detectCrop() {
        cropTask?.cancel()
        // Seek a consistent border estimate on real decoded frames. On a
        // dark frame or unavailable buffer use only the natural aspect ratio.
        cropTask = Task { @MainActor in
            var previous: CGFloat?
            for _ in 0..<8 {
                guard !Task.isCancelled, fillVideo else { return }
                if let pixel = currentPixelBuffer() {
                    let frame = CGSize(width: pixel.width, height: pixel.height)
                    if frame.width > 0, frame.height > 0 {
                        let ratio = frame.width / frame.height
                        let naturalRatio = videoSize.height > 0 ? videoSize.width / videoSize.height : 0
                        if naturalRatio < 0.5 || naturalRatio > 4 || abs(naturalRatio - ratio) > 0.25 {
                            videoSize = frame
                        }
                    }
                    let fraction: CGFloat?
                    if let buffer = pixel.cvPixelBuffer {
                        fraction = LetterboxDetector.sample(buffer)
                    } else if let image = pixel.cgImage() {
                        fraction = LetterboxDetector.sample(image)
                    } else { fraction = nil }
                    if let fraction {
                        if let previous, abs(previous - fraction) < 0.025 {
                            activeFraction = max(previous, fraction)
                            zoomStore.save(VideoZoomPreference(fill: true, source: item.zoomSource,
                                fraction: Double(activeFraction)), titleID: item.progressKey)
                            return
                        }
                        previous = fraction
                    }
                }
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
    }

    private func currentPixelBuffer() -> (any PixelBufferProtocol)? {
        guard let view = coordinator.playerLayer?.player.view else { return nil }
        func find(_ view: UIView) -> MetalPlayView? {
            if let metal = view as? MetalPlayView { return metal }
            return view.subviews.lazy.compactMap { find($0) }.first
        }
        return find(view)?.pixelBuffer
    }

    private func beginScrub() {
        guard canSeek, seekTarget == nil else { return }
        scrubWasPlaying = isPlaying
        seekTarget = current
        showControls()
        focus = .timeline
        if scrubWasPlaying { coordinator.playerLayer?.pause() }
    }

    private func stepScrub(_ delta: Double) {
        guard canSeek else { return }
        beginScrub()
        seekTarget = PlaybackScrub.clamp((seekTarget ?? current) + delta, duration: duration)
        hideTask?.cancel()
    }

    private func fallbackMove(_ direction: Int) {
        guard canSeek, holdTask == nil, Date().timeIntervalSince(lastGestureTime) > 0.4 else { return }
        moveFallbackTask?.cancel()
        moveFallbackTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(420))
            guard !Task.isCancelled, holdTask == nil, menu == nil,
                  focus == .timeline || focus == .reveal else { return }
            remoteClick(direction)
        }
    }

    private func remoteClick(_ direction: Int) {
        moveFallbackTask?.cancel()
        lastGestureTime = Date()
        guard canSeek else { return }
        stepScrub(Double(direction) * 10)
        clickTask?.cancel()
        if scrubWasPlaying {
            clickTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(230))
                guard !Task.isCancelled else { return }
                commitScrub(resume: true)
            }
        }
    }

    private func remoteHold(_ direction: Int, began: Bool) {
        moveFallbackTask?.cancel()
        lastGestureTime = Date()
        if began {
            clickTask?.cancel()
            holdTask?.cancel()
            stepScrub(Double(direction) * 10)
            holdTask = Task { @MainActor in
                let start = Date()
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(150))
                    guard !Task.isCancelled else { return }
                    stepScrub(Double(direction) * PlaybackScrub.holdStep(elapsed: Date().timeIntervalSince(start)))
                }
            }
        } else {
            holdTask?.cancel()
            holdTask = nil
            if scrubWasPlaying { commitScrub(resume: true) }
        }
    }

    private func remotePan(delta: Double, velocity: Double, state: UIGestureRecognizer.State) {
        moveFallbackTask?.cancel()
        lastGestureTime = Date()
        guard canSeek else { return }
        switch state {
        case .began:
            clickTask?.cancel()
            beginScrub()
        case .changed:
            stepScrub(PlaybackScrub.swipeDelta(points: delta, velocity: velocity, duration: duration))
        case .cancelled, .failed:
            cancelScrub()
        default: break
        }
    }

    private func commitScrub(resume: Bool) {
        guard let target = seekTarget else { return }
        clickTask?.cancel()
        holdTask?.cancel()
        seekTarget = nil
        scrubWasPlaying = false
        coordinator.playerLayer?.seek(time: target, autoPlay: resume)
        showControls()
    }

    private func cancelScrub() {
        let resume = scrubWasPlaying
        clickTask?.cancel()
        holdTask?.cancel()
        seekTarget = nil
        scrubWasPlaying = false
        if resume { coordinator.playerLayer?.play() }
        showControls()
    }

    private func togglePlayback() {
        if seekTarget != nil { commitScrub(resume: true); return }
        if isPlaying { coordinator.playerLayer?.pause() }
        else { coordinator.playerLayer?.play() }
        showControls()
    }
    private func showControls() {
        if !controls {
            withAnimation(.easeInOut(duration: 0.18)) { controls = true }
            focus = .timeline
        }
        scheduleHide()
    }
    private func hideControls() {
        hideTask?.cancel()
        seekTarget = nil
        withAnimation(.easeInOut(duration: 0.18)) { controls = false }
        focus = .reveal
    }
    private func scheduleHide() {
        hideTask?.cancel()
        guard controls, menu == nil, !showPlaylistPicker, !buffering, isPlaying, seekTarget == nil else { return }
        hideTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            hideControls()
        }
    }
    private func updatePiP() {
        let supported = AVPictureInPictureController.isPictureInPictureSupported()
        let layer = coordinator.playerLayer as? KSComplexPlayerLayer
        let controller = layer?.player.pipController as? AVPictureInPictureController
        let available = supported && (controller?.isPictureInPicturePossible == true || controller?.isPictureInPictureActive == true)
        if pipAvailable != available { pipAvailable = available }
    }
    private func startPiP() {
        guard let layer = coordinator.playerLayer as? KSComplexPlayerLayer,
              let controller = layer.player.pipController as? AVPictureInPictureController else { return }
        if controller.isPictureInPictureActive { layer.pipStop(restoreUserInterface: true) }
        else if controller.isPictureInPicturePossible { layer.pipStart(); hideControls() }
    }

    private var options: KSOptions {
        KSOptions.firstPlayerType = KSMEPlayer.self
        KSOptions.secondPlayerType = KSAVPlayer.self
        let options = KSOptions()
        if !item.headers.isEmpty { options.appendHeader(item.headers) }
        options.isAutoPlay = true
        options.autoSelectEmbedSubtitle = false
        options.startPlayTime = item.startPosition
        options.preferredForwardBufferDuration = 4
        options.maxBufferDuration = 60
        return options
    }
}

#else
/// The FFmpeg player ships only for Apple TV devices (no tvOS Simulator slice): fall back to AVPlayer there.
struct TorrentPlayerView: View {
    let item: PlaybackItem
    @ObservedObject var opening: TorrentOpeningState
    var onValidated: () -> Void = {}
    let onFailure: (String) -> Void
    var body: some View {
        MediaPlayerView(item: item, onValidated: { opening.visible = false; onValidated() }, onFailure: onFailure)
    }
}
#endif

/// Full-screen system player for HLS (Kinopub). Reports an unsupported format instead of a black screen.
struct MediaPlayerView: UIViewControllerRepresentable {
    let item: PlaybackItem
    var onValidated: () -> Void = {}
    let onFailure: (String) -> Void

    final class Coordinator: NSObject {
        var observation: NSKeyValueObservation?
        var validation: Task<Void, Never>?
        var timeObserver: Any?
        var endObserver: NSObjectProtocol?
        var inactiveObserver: NSObjectProtocol?
        var subtitleObserver: NSObjectProtocol?
        var legibleGroup: AVMediaSelectionGroup?
        var lastSubtitle: SubtitlePreference?
        let subtitleStore = SubtitlePreferenceStore.active
        let progress = PlaybackProgressRecorder()
        var validated = false
        var item: PlaybackItem?
    }
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        MusicPlayer.shared.pauseForVideo()
        let controller = AVPlayerViewController()
        controller.view.backgroundColor = .black
        let zoomStore = VideoZoomStore.active
        let savedZoom = zoomStore.load(item.progressKey)
        controller.videoGravity = savedZoom.fill ? .resizeAspectFill : .resizeAspect
        controller.showsPlaybackControls = true
        controller.playbackControlsIncludeTransportBar = true
        controller.playbackControlsIncludeInfoViews = true
        controller.transportBarIncludesTitleView = true
        let fit = UIAction(title: L("Fit"), state: savedZoom.fill ? .off : .on) { [weak controller] _ in
            controller?.videoGravity = .resizeAspect
            zoomStore.save(VideoZoomPreference(fill: false), titleID: item.progressKey)
        }
        let fill = UIAction(title: L("Fill"), state: savedZoom.fill ? .on : .off) { [weak controller] _ in
            controller?.videoGravity = .resizeAspectFill
            zoomStore.save(VideoZoomPreference(fill: true), titleID: item.progressKey)
        }
        let zoomMenu = UIMenu(title: L("Zoom"), image: UIImage(systemName: "arrow.up.left.and.down.right.magnifyingglass"), options: .singleSelection, children: [fit, fill])
        controller.transportBarCustomMenuItems = [zoomMenu]
        controller.requiresLinearPlayback = false
        controller.skippingBehavior = .default
        controller.isSkipBackwardEnabled = true
        controller.isSkipForwardEnabled = true
        controller.allowsPictureInPicturePlayback = AVPictureInPictureController.isPictureInPictureSupported()
        controller.appliesPreferredDisplayCriteriaAutomatically = true
        if let film = item.film {
            let info = UIHostingController(rootView: FilmInfoContent(film: film, onBeginning: { [weak controller] in
                controller?.player?.seek(to: .zero)
            }, playback: item))
            info.title = L("Information")
            info.preferredContentSize = CGSize(width: 1600, height: item.episode == nil ? 360 : 460)
            info.view.backgroundColor = .clear
            controller.customInfoViewControllers = [info]
            let playlists = PlaylistStorage.active.load()
            let actions = playlists.map { playlist in
                UIAction(title: playlist.displayName,
                         image: UIImage(systemName: "list.bullet"),
                         state: playlist.titleIDs.contains(film.id) ? .on : .off) { action in
                    let updated = PlaylistStorage.active.toggle(film.id, in: playlist.id)
                    action.state = updated.first(where: { $0.id == playlist.id })?.titleIDs.contains(film.id) == true ? .on : .off
                }
            }
            controller.transportBarCustomMenuItems = [
                UIMenu(title: L("Playlists"), image: UIImage(systemName: "plus"), children: actions),
                zoomMenu
            ]
        }
        var options: [String: Any] = [:]
        if !item.headers.isEmpty { options["AVURLAssetHTTPHeaderFieldsKey"] = item.headers }
        let asset = AVURLAsset(url: item.url, options: options)
        let playerItem = AVPlayerItem(asset: asset)
        playerItem.preferredForwardBufferDuration = 20
        if let film = item.film {
            let metadata = AVMutableMetadataItem()
            metadata.identifier = .commonIdentifierTitle
            metadata.value = film.name as NSString
            metadata.extendedLanguageTag = "und"
            playerItem.externalMetadata = [metadata]
        }
        let player = AVPlayer(playerItem: playerItem)
        player.appliesMediaSelectionCriteriaAutomatically = false
        controller.player = player
        let onFailure = onFailure
        let onValidated = onValidated
        let film = item.film
        let strictLanguage = item.torrent
        let profileLanguage = item.profileAudioLanguage ?? Localizer.language
        let preferred = item.preferredAudioLanguages ?? TorrentPreferences.languages(for: profileLanguage)
        let coordinator = context.coordinator
        coordinator.item = item
        coordinator.subtitleObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.mediaSelectionDidChangeNotification, object: playerItem, queue: .main) { [weak coordinator, weak playerItem] _ in
            guard let coordinator, coordinator.validated, let playerItem, let group = coordinator.legibleGroup else { return }
            let option = playerItem.currentMediaSelection.selectedMediaOption(in: group)
            let value = option.map { SubtitlePreference(enabled: true, language: $0.extendedLanguageTag ?? $0.locale?.language.languageCode?.identifier, name: $0.displayName) } ?? .off
            guard value != coordinator.lastSubtitle else { return }
            coordinator.lastSubtitle = value
            coordinator.subtitleStore.save(value)
        }
        coordinator.timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 2, preferredTimescale: 600), queue: .main) { [weak coordinator, weak player] time in
            guard let coordinator, coordinator.validated, let item = coordinator.item,
                  let duration = player?.currentItem?.duration.seconds else { return }
            coordinator.progress.record(item, time: time.seconds, duration: duration)
        }
        coordinator.endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: playerItem, queue: .main) { [weak coordinator] _ in
            guard let coordinator, coordinator.validated, let item = coordinator.item else { return }
            coordinator.progress.finish(item)
        }
        coordinator.inactiveObserver = NotificationCenter.default.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak coordinator, weak player] _ in
            guard let coordinator, coordinator.validated, let item = coordinator.item, let player,
                  let duration = player.currentItem?.duration.seconds else { return }
            coordinator.progress.record(item, time: player.currentTime().seconds, duration: duration, force: true)
        }
        coordinator.observation = playerItem.observe(\.status, options: [.initial, .new]) { observed, _ in
            DispatchQueue.main.async {
                if observed.status == .failed {
                    player.pause()
                    onFailure(L("This video could not be played. Choose another release."))
                    return
                }
                guard observed.status == .readyToPlay, coordinator.validation == nil else { return }
                coordinator.validation = Task { @MainActor in
                    guard PlaybackValidation.completeMovie(playerItem.duration.seconds, film: film) else {
                        onFailure(L("This video is not a complete movie."))
                        return
                    }
                    let order = [profileLanguage] + AppLanguage.allCases.filter { $0 != profileLanguage }
                    if let group = try? await asset.loadMediaSelectionGroup(for: .audible) {
                        guard !Task.isCancelled else { return }
                        let selected = order.filter(preferred.contains).lazy.compactMap { language in
                            group.options.first { PlaybackValidation.languageMatches($0.extendedLanguageTag ?? $0.locale?.language.languageCode?.identifier, language) }
                        }.first
                        if let selected { playerItem.select(selected, in: group) }
                        else if strictLanguage {
                            onFailure(L("No audio track in your selected language."))
                            return
                        }
                    } else if strictLanguage {
                        onFailure(L("No audio track in your selected language."))
                        return
                    }
                    guard !Task.isCancelled else { return }
                    if let group = try? await asset.loadMediaSelectionGroup(for: .legible) {
                        guard !Task.isCancelled else { return }
                        coordinator.legibleGroup = group
                        let pref = coordinator.subtitleStore.load() ?? .off
                        let selected = pref.enabled ? group.options.first(where: {
                            pref.matches(name: $0.displayName, language: $0.extendedLanguageTag ?? $0.locale?.language.languageCode?.identifier, profile: profileLanguage)
                        }) ?? pref.preferredLanguage.flatMap { language in
                            group.options.first { PlaybackValidation.languageMatches($0.extendedLanguageTag ?? $0.locale?.language.languageCode?.identifier, language) }
                        } : nil
                        playerItem.select(selected, in: group)
                        let option = playerItem.currentMediaSelection.selectedMediaOption(in: group)
                        coordinator.lastSubtitle = option.map { SubtitlePreference(enabled: true, language: $0.extendedLanguageTag ?? $0.locale?.language.languageCode?.identifier, name: $0.displayName) } ?? .off
                    }
                    guard !Task.isCancelled else { return }
                    if let item = coordinator.item, item.startPosition > 0,
                       item.startPosition < playerItem.duration.seconds {
                        _ = await player.seek(to: CMTime(seconds: item.startPosition, preferredTimescale: 600),
                                              toleranceBefore: .zero, toleranceAfter: .zero)
                    }
                    guard !Task.isCancelled else { return }
                    coordinator.validated = true
                    onValidated()
                    player.play()
                }
            }
        }
        return controller
    }
    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {}
    static func dismantleUIViewController(_ controller: AVPlayerViewController, coordinator: Coordinator) {
        coordinator.validation?.cancel()
        coordinator.observation = nil
        if let player = controller.player {
            if coordinator.validated, let item = coordinator.item, let duration = player.currentItem?.duration.seconds {
                coordinator.progress.record(item, time: player.currentTime().seconds, duration: duration, force: true)
            }
            if let observer = coordinator.timeObserver { player.removeTimeObserver(observer) }
            player.pause()
        }
        if let observer = coordinator.endObserver { NotificationCenter.default.removeObserver(observer) }
        if let observer = coordinator.inactiveObserver { NotificationCenter.default.removeObserver(observer) }
        if let observer = coordinator.subtitleObserver { NotificationCenter.default.removeObserver(observer) }
        controller.player = nil
    }
}
