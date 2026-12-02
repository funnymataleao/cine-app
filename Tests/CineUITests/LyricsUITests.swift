import XCTest

final class LyricsUITests: XCTestCase {
    @MainActor private func openTrack(artist: String, title: String, seek: Double? = nil) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-UITestFixtures"]
        app.launchEnvironment = [
            "CINE_LYRICS_TEST_QUERY": artist + " " + title,
            "CINE_LYRICS_TEST_TITLE": title,
            "CINE_LYRICS_TEST_ARTIST": artist
        ]
        if let seek {
            app.launchEnvironment["CINE_LYRICS_TEST_SEEK"] = String(seek)
            app.launchEnvironment["CINE_PERF"] = "1"
            app.launchEnvironment["CINE_PERF_LYRICS"] = "1"
        }
        app.launch()
        XCTAssertTrue(app.buttons["music.player.toggle"].waitForExistence(timeout: 45), "Playback screen did not open")
        return app
    }

    @MainActor private func shot(_ name: String) {
        let capture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        capture.name = name
        capture.lifetime = .keepAlways
        add(capture)
    }

    @MainActor func testSyncedLyrics() {
        let app = openTrack(artist: "Coldplay", title: "Yellow", seek: 48)
        let tab = app.descendants(matching: .any)["music.player.lyrics-picker"].firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout: 35))
        let credit = app.staticTexts["music.lyrics.credit"]
        XCTAssertTrue(credit.waitForExistence(timeout: 10))
        XCTAssertEqual(credit.value as? String, "synced")
        Thread.sleep(forTimeInterval: 14)
        shot("synced")
        XCTAssertTrue(app.descendants(matching: .any)["music.player.lyrics-picker"].firstMatch.exists)
    }

    @MainActor func testPlainLyrics() {
        let app = openTrack(artist: "The Sea and Cake", title: "Choice Blanket")
        XCTAssertTrue(app.descendants(matching: .any)["music.player.lyrics-picker"].firstMatch.waitForExistence(timeout: 35))
        let credit = app.staticTexts["music.lyrics.credit"]
        XCTAssertTrue(credit.waitForExistence(timeout: 10))
        XCTAssertEqual(credit.value as? String, "plain")
        shot("plain")
    }

    @MainActor func testInstrumentalHasNoLyricsSegment() {
        let app = openTrack(artist: "Brian Eno", title: "An Ending (Ascent)")
        Thread.sleep(forTimeInterval: 16)
        XCTAssertFalse(app.descendants(matching: .any)["music.player.lyrics-picker"].firstMatch.exists)
        XCTAssertFalse(app.staticTexts["music.lyrics.credit"].exists)
        XCTAssertTrue(app.buttons["music.player.header.listen"].exists)
        shot("instrumental")
    }
}
