import XCTest
@testable import CineShowcase

final class PlaybackProgressTests: XCTestCase {
    func testProfileIsolationAndCompletion() throws {
        let suite = "cine.playback.tests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = PlaybackProgressStore(profileID: "one", defaults: defaults)
        let second = PlaybackProgressStore(profileID: "two", defaults: defaults)
        first.save(92, duration: 7200, titleID: "movie:42")
        XCTAssertEqual(first.position(for: "movie:42"), 92)
        XCTAssertNil(second.position(for: "movie:42"))
        first.save(7190, duration: 7200, titleID: "movie:42")
        XCTAssertNil(first.position(for: "movie:42"))
        first.save(15, duration: 7200, titleID: "movie:42")
        XCTAssertNil(first.position(for: "movie:42"))
        first.save(.nan, duration: 7200, titleID: "movie:42")
        XCTAssertNil(first.position(for: "movie:42"))
    }

    func testAspectFillKeepsProportions() {
        XCTAssertEqual(PlaybackZoom.fillScale(video: CGSize(width: 1920, height: 1080), viewport: CGSize(width: 1920, height: 1080)), 1, accuracy: 0.001)
        XCTAssertEqual(PlaybackZoom.fillScale(video: CGSize(width: 1920, height: 800), viewport: CGSize(width: 1920, height: 1080)), 1.35, accuracy: 0.001)
        XCTAssertEqual(PlaybackZoom.fillScale(video: CGSize(width: 1440, height: 1080), viewport: CGSize(width: 1920, height: 1080)), 4.0/3.0, accuracy: 0.001)
        XCTAssertEqual(PlaybackZoom.fillScale(video: .zero, viewport: CGSize(width: 1920, height: 1080)), 1)
    }
    func testEpisodeNavigationDoesNotGuessOrSkip() {
        let files = [
            TorrServerMedia.File(id: 1, path: "Show.S01E01.mkv", length: 10),
            TorrServerMedia.File(id: 2, path: "Show.S01E02.mkv", length: 20),
            TorrServerMedia.File(id: 3, path: "Show.S02E02.mkv", length: 90),
            TorrServerMedia.File(id: 4, path: "Show.S01E04.mkv", length: 40)
        ]
        let episode = PlaybackEpisode(season: 1, number: 1)
        XCTAssertEqual(PlaybackEpisode.neighbor(in: files, current: episode, offset: 1)?.id, 2)
        XCTAssertNil(PlaybackEpisode.neighbor(in: files, current: PlaybackEpisode(season: 1, number: 2), offset: 1))
        XCTAssertNil(PlaybackEpisode(filename: "Unnumbered.mkv"))
        XCTAssertEqual(episode.label, "S01E01")
    }
    func testEncodedLetterboxCrop() {
        let screen = CGSize(width: 1920, height: 1080)
        XCTAssertEqual(PlaybackZoom.cropScale(video: screen, viewport: screen, activeFraction: 1), 1, accuracy: 0.001)
        XCTAssertEqual(PlaybackZoom.cropScale(video: screen, viewport: screen, activeFraction: 0.75), 4.0/3.0, accuracy: 0.001)
        XCTAssertEqual(PlaybackZoom.cropScale(video: CGSize(width: 1920, height: 800), viewport: screen, activeFraction: 1), 1.35, accuracy: 0.001)
    }

    func testScrubBoundsAndAcceleration() {
        XCTAssertEqual(PlaybackScrub.clamp(-50, duration: 7200), 0)
        XCTAssertEqual(PlaybackScrub.clamp(9000, duration: 7200), 7200)
        XCTAssertEqual(PlaybackScrub.holdStep(elapsed: 0.5), 10)
        XCTAssertEqual(PlaybackScrub.holdStep(elapsed: 2), 30)
        XCTAssertEqual(PlaybackScrub.holdStep(elapsed: 4), 60)
        XCTAssertGreaterThan(PlaybackScrub.swipeDelta(points: 200, velocity: 700, duration: 7200), 1000)
        XCTAssertLessThan(PlaybackScrub.swipeDelta(points: 10, velocity: 20, duration: 7200), 15)
    }
    func testLetterboxDetection() {
        let dark = [UInt8](repeating: 3, count: 32)
        let bright = [UInt8](repeating: 100, count: 32)
        let rows = Array(repeating: dark, count: 18) + Array(repeating: bright, count: 108) + Array(repeating: dark, count: 18)
        XCTAssertEqual(LetterboxDetector.activeFraction(rows: rows), 0.75)
        XCTAssertEqual(LetterboxDetector.activeFraction(rows: Array(repeating: bright, count: 144)), 1)
        XCTAssertNil(LetterboxDetector.activeFraction(rows: Array(repeating: dark, count: 144)))
        XCTAssertNil(LetterboxDetector.activeFraction(rows: Array(repeating: dark, count: 18) + Array(repeating: bright, count: 126)))
    }
    func testLiveMetricsWithoutPreloadTarget() throws {
        let response = Data(#"{"active_peers":24,"connected_seeders":21,"download_speed":524288,"preloaded_bytes":78000000,"loaded_size":79000000}"#.utf8)
        let status = try JSONDecoder().decode(TorrServerStatus.self, from: response)
        var metrics = TorrentLoadingMetrics()
        metrics.update(status)
        XCTAssertEqual(metrics.peers, 24)
        XCTAssertEqual(metrics.seeders, 21)
        XCTAssertEqual(metrics.speed, 0.5)
        XCTAssertEqual(metrics.preloaded, 78000000)
        XCTAssertNil(metrics.total)
        let partial = try JSONDecoder().decode(TorrServerStatus.self, from: Data(#"{"loaded_size":1234}"#.utf8))
        metrics.update(partial)
        XCTAssertEqual(metrics.preloaded, 1234)
        XCTAssertNil(metrics.speed)
        XCTAssertNil(metrics.peers)
    }
    func testSubtitlePreferencePersistsOffAndIsolatesProfiles() throws {
        let suite = "cine.subtitle.tests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = SubtitlePreferenceStore(profileID: "one", defaults: defaults)
        let second = SubtitlePreferenceStore(profileID: "two", defaults: defaults)
        XCTAssertNil(first.load())
        first.save(.off)
        XCTAssertEqual(first.load(), .off)
        XCTAssertNil(second.load())
        let enabled = SubtitlePreference(enabled: true, language: "ru", name: "Russian")
        first.save(enabled)
        XCTAssertEqual(first.load(), enabled)
        XCTAssertTrue(enabled.matches(name: "Russian", language: "ru"))
        XCTAssertFalse(enabled.matches(name: "Forced", language: "ru"))
        XCTAssertFalse(SubtitlePreference.off.matches(name: "Russian", language: "ru"))
    }

    @MainActor
    func testOpeningStagesDoNotRegress() throws {
        let opening = TorrentOpeningState()
        opening.begin(label: "Fixture")
        opening.attach(hash: "one", label: "Fixture")
        XCTAssertEqual(opening.stage, .found)
        let peers = try JSONDecoder().decode(TorrServerStatus.self, from: Data(#"{"active_peers":4}"#.utf8))
        opening.update(peers, hash: "one")
        XCTAssertEqual(opening.stage, .peers)
        let buffering = try JSONDecoder().decode(TorrServerStatus.self, from: Data(#"{"active_peers":4,"download_speed":512000}"#.utf8))
        opening.update(buffering, hash: "one")
        XCTAssertEqual(opening.stage, .buffering)
        opening.advance(to: .opening)
        opening.attach(hash: "one", label: "Fixture")
        opening.update(peers, hash: "one")
        XCTAssertEqual(opening.stage, .opening)
        opening.attach(hash: "two", label: "New fixture")
        XCTAssertEqual(opening.stage, .found)
    }
    @MainActor
    func testDisplaySwitchDoesNotRestoreOpeningPanel() {
        let opening = TorrentOpeningState()
        opening.begin(label: "Fixture")
        opening.attach(hash: "one", label: "Fixture")
        XCTAssertTrue(opening.showsOverlay)
        opening.hidePanelForDisplaySwitch()
        XCTAssertTrue(opening.panelSuppressed)
        XCTAssertFalse(opening.showsOverlay)
        opening.advance(to: .opening)
        opening.attach(hash: "one", label: "Fixture")
        XCTAssertTrue(opening.panelSuppressed)
        XCTAssertFalse(opening.showsOverlay)
        opening.visible = true
        XCTAssertFalse(opening.showsOverlay)
        opening.visible = false
        opening.resetDisplaySwitch()
        XCTAssertFalse(opening.showsOverlay)
        XCTAssertFalse(opening.panelSuppressed)
        opening.hidePanelForDisplaySwitch()
        opening.begin(label: "New fixture")
        XCTAssertFalse(opening.panelSuppressed)
        XCTAssertTrue(opening.showsOverlay)
    }
    func testSubtitleStartupLanguageNeverFallsBackToAnotherLanguage() {
        let russian = SubtitlePreference.preferred(.ru)
        XCTAssertTrue(russian.matches(name: "Russian", language: "rus"))
        XCTAssertTrue(russian.matches(name: "Russian", language: "ru-RU"))
        XCTAssertFalse(russian.matches(name: "English", language: "eng"))
        XCTAssertFalse(russian.matches(name: "Ukrainian", language: "ukr"))
        XCTAssertFalse(russian.matches(name: "Unknown", language: nil))
        XCTAssertTrue(SubtitlePreference.automatic.matches(name: "French", language: "fra", profile: .fr))
        XCTAssertFalse(SubtitlePreference.automatic.matches(name: "Russian", language: "rus", profile: .fr))
        XCTAssertFalse(SubtitlePreference.off.matches(name: "Russian", language: "rus"))
    }
    func testZoomModePersistenceAndSourceSpecificCrop() throws {
        let suite = "cine.zoom.tests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = VideoZoomStore(profileID: "one", defaults: defaults)
        let second = VideoZoomStore(profileID: "two", defaults: defaults)
        XCTAssertFalse(first.load("movie:42").fill)
        first.save(VideoZoomPreference(fill: true, source: "hash:1", fraction: 0.75), titleID: "movie:42")
        let restored = first.load("movie:42")
        XCTAssertTrue(restored.fill)
        XCTAssertEqual(restored.crop(for: "hash:1"), 0.75)
        XCTAssertNil(restored.crop(for: "hash:2"))
        XCTAssertNil(restored.crop(for: nil))
        XCTAssertFalse(first.load("movie:43").fill)
        XCTAssertFalse(second.load("movie:42").fill)
        first.save(VideoZoomPreference(fill: false), titleID: "movie:42")
        XCTAssertFalse(first.load("movie:42").fill)
        XCTAssertNil(first.load("movie:42").crop(for: "hash:1"))
    }
    @MainActor
    func testOpeningOverlayCannotCoverVideoAfterPlaybackStarted() {
        let opening = TorrentOpeningState()
        opening.begin(label: "Fixture")
        opening.attach(hash: "one", label: "Fixture")
        XCTAssertTrue(opening.showsOverlay)
        opening.finishOpening()
        XCTAssertFalse(opening.showsOverlay)
        opening.visible = true
        opening.resetDisplaySwitch()
        XCTAssertFalse(opening.showsOverlay)
        opening.attach(hash: "one", label: "Fixture")
        XCTAssertFalse(opening.showsOverlay)
        opening.startPlaybackSession()
        XCTAssertTrue(opening.showsOverlay)
    }
}
