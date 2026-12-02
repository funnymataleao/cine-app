import SwiftUI
import SwiftData

@main
struct CineApp: App {
    @State private var kinopub = Kinopub()

    init() { MusicProfileFiles.migrate() }
    private var fixtureScheme: ColorScheme? {
        let args = ProcessInfo.processInfo.arguments
        guard args.contains("-UITestFixtures") else { return nil }
        if args.contains("-UITestLight") { return .light }
        if args.contains("-UITestDark") { return .dark }
        return nil
    }

    var body: some Scene {
        WindowGroup {
            Group {
                #if DEBUG
                if ProcessInfo.processInfo.arguments.contains("-UITestFixtures") &&
                    ProcessInfo.processInfo.arguments.contains("-UITestAlbumScrub") {
                    MusicScrubFixture()
                } else if ProcessInfo.processInfo.arguments.contains("-UITestFixtures") &&
                    ProcessInfo.processInfo.arguments.contains("-UITestPlayerSelectedTrack") {
                    MusicSelectedTrackFixture()
                } else {
                    RootView()
                }
                #else
                RootView()
                #endif
            }
            .environment(kinopub)
            .task { await kinopub.syncDevice() }
            .preferredColorScheme(fixtureScheme)
        }
        .modelContainer(for: Profile.self, inMemory: ProcessInfo.processInfo.arguments.contains("-UITestFixtures") || ProcessInfo.processInfo.environment["CINE_VERIFY_LANGUAGE"] != nil)
    }
}

#if DEBUG
/// Isolated UI fixture: no account, network playback, or persistent profile.
private struct MusicScrubFixture: View {
    @State private var player = MusicPlayer(engine: FixtureMusicEngine(), catalog: YTMusicClient(language: .en),
                                           resolveAudio: { _ in URL(string: "https://example.invalid/fixture")! },
                                           invalidateAudio: { _ in })
    @State private var profileID = UUID()
    private let album = MusicItem(id: "fixture-album", kind: .album, title: "Test Album", subtitle: "Test Artist",
                                  artists: [], album: nil, thumbnail: nil, duration: nil, explicit: false, playlistId: nil)
    private var page: MusicCollectionPage {
        MusicCollectionPage(item: album, description: nil, year: "2026", trackCount: 12, totalDuration: "36 min",
                            tracks: (1...12).map { n in
                                MusicItem(id: "fixture-track-\(n)", kind: .song, title: "Track \(n)", subtitle: "Test Artist",
                                          artists: [], album: nil, thumbnail: nil, duration: 180, explicit: false, playlistId: nil)
                            }, continuation: nil)
    }
    var body: some View {
        MusicDestinationView(item: album, profileID: profileID, client: YTMusicClient(language: .en),
                             select: { _ in }, showPlayer: {}, initialCollection: page)
            .environment(player)
            .background(Theme.pageBackground.ignoresSafeArea())
            .task { player.autoplay = false }
    }
}

private struct MusicSelectedTrackFixture: View {
    @State private var player = MusicPlayer(engine: FixtureMusicEngine(), catalog: YTMusicClient(language: .en),
                                           resolveAudio: { _ in URL(string: "https://example.invalid/fixture")! },
                                           invalidateAudio: { _ in })
    @State private var profileID = UUID()
    @State private var ready = false

    var body: some View {
        Group {
            if ready {
                MusicNowPlayingView(profileID: profileID, close: {})
            } else {
                ProgressView()
            }
        }
        .environment(player)
        .background(Theme.pageBackground.ignoresSafeArea())
        .task {
            guard !ready else { return }
            player.autoplay = false
            let tracks = (1...80).map { n in
                MusicItem(id: "fixture-track-\(n)", kind: .song, title: "Track \(n)", subtitle: "Test Artist",
                          artists: [], album: nil, thumbnail: nil, duration: 180, explicit: false, playlistId: nil)
            }
            player.play(queue: tracks, startAt: 36, source: "Test shelf")
            ready = true
        }
    }
}

@MainActor private final class FixtureMusicEngine: MusicPlaybackEngine {
    var onTick: ((TimeInterval, TimeInterval) -> Void)?
    var onState: ((Bool, Bool) -> Void)?
    var onEnd: ((UUID) -> Void)?
    var onFailure: ((UUID) -> Void)?
    func load(_ url: URL, token: UUID, position: TimeInterval, playing: Bool) { onState?(playing, false) }
    func enqueue(_ url: URL, token: UUID) -> Bool { false }
    func advance(to token: UUID, playing: Bool) -> Bool { false }
    func discardPrepared() {}
    func play() { onState?(true, false) }
    func pause() { onState?(false, false) }
    func seek(to seconds: TimeInterval) { onTick?(seconds, 180) }
    func stop() {}
}
#endif
