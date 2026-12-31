import XCTest

final class MusicUITests: XCTestCase {
    @MainActor private func capture(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    @MainActor private func openMusic(song: Bool = false) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launchArguments = ["-UITestFixtures"] + (song ? ["-UITestMusicSong"] : [])
        app.launch()
        let hero = app.buttons["hero.play"]
        XCTAssertTrue(hero.waitForExistence(timeout: 25))
        let focus = NSPredicate(format: "hasFocus == true")
        expectation(for: focus, evaluatedWith: hero)
        waitForExpectations(timeout: 20)
        XCTAssertTrue(app.descendants(matching: .any)["rail.collapsed"].firstMatch.exists)
        remote.press(.menu)
        let music = app.buttons["rail.music"]
        XCTAssertTrue(music.waitForExistence(timeout: 10))
        remote.press(.down)
        expectation(for: focus, evaluatedWith: music)
        waitForExpectations(timeout: 10)
        remote.press(.select)
        let first = firstCard(app)
        XCTAssertTrue(first.waitForExistence(timeout: 45), app.debugDescription)
        capture(song ? "music-song-loaded" : "music-loaded")
        return app
    }

    @MainActor private func firstCard(_ app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "music.item.")).firstMatch
    }

    @MainActor private func focusFirstCard(_ app: XCUIApplication) {
        let first = firstCard(app)
        for _ in 0..<4 {
            if first.hasFocus { break }
            let focused = app.buttons.matching(NSPredicate(format: "hasFocus == true")).firstMatch
            if focused.exists && focused.identifier.hasPrefix("music.item.") { break }
            XCUIRemote.shared.press(.down)
        }
        for _ in 0..<8 {
            if first.hasFocus { break }
            XCUIRemote.shared.press(.left)
        }
        XCTAssertTrue(first.hasFocus, app.debugDescription)
    }

    @MainActor private func waitForFocus(_ element: XCUIElement) {
        expectation(for: NSPredicate(format: "hasFocus == true"), evaluatedWith: element)
        waitForExpectations(timeout: 10)
    }

    @MainActor private func verifyPlayer(_ app: XCUIApplication, name: String) {
        let control = app.buttons["music.player.toggle"]
        XCTAssertTrue(control.waitForExistence(timeout: 30), app.debugDescription)
        XCTAssertFalse(app.buttons["music.miniPlayer"].exists)
        capture(name + "-player")
        Thread.sleep(forTimeInterval: 15)
        XCTAssertEqual(app.state, .runningForeground)
        XCTAssertTrue(control.exists)
        capture(name + "-after-15s")
    }

    @MainActor private func selectSidebarPlayer(_ app: XCUIApplication) {
        let remote = XCUIRemote.shared
        let mini = app.buttons["music.miniPlayer"]
        let music = app.buttons["rail.music"]
        for _ in 0..<3 {
            if music.exists { break }
            remote.press(.menu)
            Thread.sleep(forTimeInterval: 0.7)
        }
        XCTAssertTrue(mini.waitForExistence(timeout: 15), app.debugDescription)
        let play = app.buttons["music.miniPlayer.play"]
        let previous = app.buttons["music.miniPlayer.prev"]
        let next = app.buttons["music.miniPlayer.next"]
        for _ in 0..<7 {
            if play.hasFocus { break }
            remote.press(.down)
        }
        waitForFocus(play)
        remote.press(.right)
        waitForFocus(next)
        remote.press(.right)
        remote.press(.left)
        waitForFocus(play)
        remote.press(.left)
        waitForFocus(previous)
        remote.press(.left)
        remote.press(.right)
        waitForFocus(play)
        remote.press(.up)
        waitForFocus(mini)
        remote.press(.down)
        waitForFocus(play)
        remote.press(.up)
        waitForFocus(mini)
        capture("sidebar-player-focused")
        remote.press(.select)
    }

    @MainActor private func openCollectionAndPlay(_ app: XCUIApplication, name: String) {
        let remote = XCUIRemote.shared
        let play = app.buttons["music.album.play"]
        XCTAssertTrue(app.staticTexts["music.album.title"].waitForExistence(timeout: 40), app.debugDescription)
        XCTAssertTrue(app.buttons["music.track.1"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(app.buttons["music.player.toggle"].exists, "Opening an album must not start playback")
        XCTAssertFalse(app.buttons["music.miniPlayer"].exists)
        XCTAssertTrue(play.waitForExistence(timeout: 10))
        capture(name + "-collection")
        waitForFocus(play)
        remote.press(.select)
        for delay in [0.5, 1.5, 3.0] {
            Thread.sleep(forTimeInterval: delay)
            capture(name + "-play-" + String(delay))
        }
        XCTAssertEqual(app.state, .runningForeground)
        XCTAssertTrue(app.buttons["music.track.1"].exists)
        XCTAssertFalse(app.buttons["music.miniPlayer"].exists, "No floating mini-player on an album page")
        remote.press(.menu)
        XCTAssertTrue(firstCard(app).waitForExistence(timeout: 15), app.debugDescription)
        // Mood content has one extra back step.
        if app.staticTexts["music.moodContent"].exists { remote.press(.menu) }
        remote.press(.menu)
        selectSidebarPlayer(app)
        verifyPlayer(app, name: name)
    }

    @MainActor func testAlbumUpperControlsAndTracksReachInlinePlayer() {
        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launchArguments = ["-UITestFixtures", "-UITestAlbumScrub"]
        app.launch()
        let play = app.buttons["music.album.play"]
        let inline = app.buttons["music.album.inline.toggle"]
        XCTAssertTrue(play.waitForExistence(timeout: 20))
        waitForFocus(play)
        let shuffle = app.buttons["music.album.shuffle"]
        let favorite = app.buttons["music.album.favorite"]
        remote.press(.right)
        waitForFocus(shuffle)
        remote.press(.right)
        waitForFocus(favorite)
        let previous = favorite.value as? String
        remote.press(.select)
        expectation(for: NSPredicate(format: "value != %@", previous ?? ""), evaluatedWith: favorite)
        waitForExpectations(timeout: 5)
        remote.press(.left)
        waitForFocus(shuffle)
        remote.press(.left)
        waitForFocus(play)
        remote.press(.down)
        let first = app.buttons["music.track.1"]
        waitForFocus(first)
        remote.press(.left)
        waitForFocus(inline)
        remote.press(.select)
        let progress = app.buttons["music.player.progress"]
        remote.press(.up)
        waitForFocus(progress)
        let initialFrame = progress.frame
        XCTAssertEqual(progress.value as? String, "0:00")
        remote.press(.right)
        XCTAssertTrue(progress.hasFocus, "Right must not enter the track list")
        XCTAssertEqual(progress.value as? String, "0:05")
        remote.press(.right)
        XCTAssertTrue(progress.hasFocus)
        XCTAssertEqual(progress.value as? String, "0:10")
        remote.press(.left)
        XCTAssertTrue(progress.hasFocus, "Left must stay on the slider")
        XCTAssertEqual(progress.value as? String, "0:05")
        XCTAssertEqual(progress.frame.width, initialFrame.width, accuracy: 1)
        XCTAssertEqual(progress.frame.height, initialFrame.height, accuracy: 1)
        capture("album-slider-direction-lock")
        remote.press(.down)
        waitForFocus(inline)
        remote.press(.up)
        waitForFocus(progress)
        remote.press(.up)
        waitForFocus(inline)
    }

    @MainActor func testArtistHeaderToBiographyAndTracks() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-CINEArtistDiagnostics"]
        app.launch()
        let play = app.buttons["music.artist.play"]
        XCTAssertTrue(play.waitForExistence(timeout: 40))
        waitForFocus(play)
        capture("artist-full-width-initial")
        let biography = app.buttons["music.artist.bio.more"]
        XCTAssertTrue(biography.waitForExistence(timeout: 10))
        XCUIRemote.shared.press(.down)
        waitForFocus(biography)
        capture("artist-biography-focus")
        XCUIRemote.shared.press(.down)
        let first = app.buttons["music.artist.firstCard"]
        XCTAssertTrue(first.waitForExistence(timeout: 10))
        waitForFocus(first)
        capture("artist-first-shelf-focus")
        XCUIRemote.shared.press(.up)
        waitForFocus(biography)
    }

    @MainActor func testPlayerOpensOnSelectedOffscreenTrack() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-UITestFixtures", "-UITestPlayerSelectedTrack"]
        app.launch()
        let selected = app.buttons["music.track.37"]
        XCTAssertTrue(selected.waitForExistence(timeout: 20), app.debugDescription)
        waitForFocus(selected)
        XCTAssertEqual(selected.label, "Track 37")
        XCUIRemote.shared.press(.down)
        waitForFocus(app.buttons["music.track.38"])
        XCTAssertTrue(app.buttons["music.track.38"].hasFocus)
    }

    @MainActor func testPlayerProgressAndFavorite() {
        let app = openMusic(song: true)
        focusFirstCard(app)
        let remote = XCUIRemote.shared
        remote.press(.select)
        let toggle = app.buttons["music.player.toggle"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 30))
        let first = app.buttons["music.track.1"]
        XCTAssertTrue(first.waitForExistence(timeout: 10))
        waitForFocus(first)
        remote.press(.left)
        waitForFocus(toggle)
        let progress = app.buttons["music.player.progress"]
        XCTAssertTrue(progress.exists)
        let initialFrame = progress.frame
        let controlFrame = toggle.frame
        remote.press(.up)
        waitForFocus(progress)
        let before = progress.value as? String
        remote.press(.right)
        Thread.sleep(forTimeInterval: 1)
        XCTAssertNotEqual(progress.value as? String, before)
        XCTAssertTrue(progress.hasFocus)
        XCTAssertEqual(progress.frame.width, initialFrame.width, accuracy: 1)
        XCTAssertEqual(progress.frame.height, initialFrame.height, accuracy: 1)
        capture("player-progress")
        remote.press(.down)
        waitForFocus(toggle)
        XCTAssertEqual(toggle.frame.minY, controlFrame.minY, accuracy: 1)
        remote.press(.left)
        remote.press(.left)
        let favorite = app.buttons["music.player.favorite"]
        waitForFocus(favorite)
        let initial = favorite.value as? String
        remote.press(.select)
        expectation(for: NSPredicate(format: "value != %@", initial ?? ""), evaluatedWith: favorite)
        waitForExpectations(timeout: 5)
        remote.press(.select)
        expectation(for: NSPredicate(format: "value == %@", initial ?? ""), evaluatedWith: favorite)
        waitForExpectations(timeout: 5)
        capture("player-favorite")
    }

    @MainActor func testAlbumPlaybackDoesNotCrash() {
        let app = openMusic()
        focusFirstCard(app)
        XCTAssertTrue(["album", "single"].contains(firstCard(app).value as? String ?? ""))
        XCTAssertFalse(app.buttons["music.search"].exists)
        XCUIRemote.shared.press(.select)
        openCollectionAndPlay(app, name: "album")
    }

    @MainActor func testSongPlaybackDoesNotCrash() {
        let app = openMusic(song: true)
        focusFirstCard(app)
        XCTAssertEqual(firstCard(app).value as? String, "song")
        let remote = XCUIRemote.shared
        remote.press(.select)
        verifyPlayer(app, name: "song")
        remote.press(.menu)
        XCTAssertTrue(firstCard(app).waitForExistence(timeout: 15))
        XCTAssertFalse(app.buttons["music.miniPlayer"].exists)
        remote.press(.menu)
        let home = app.buttons["rail.home"]
        XCTAssertTrue(home.waitForExistence(timeout: 10))
        remote.press(.up)
        waitForFocus(home)
        remote.press(.select)
        XCTAssertTrue(app.buttons["hero.play"].waitForExistence(timeout: 15))
        remote.press(.menu)
        selectSidebarPlayer(app)
        verifyPlayer(app, name: "song-from-home")
    }

    @MainActor func testMoodBackRestoresOriginatingCard() {
        let app = openMusic()
        focusFirstCard(app)
        let remote = XCUIRemote.shared
        let focusedMood = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND hasFocus == true", "music.mood.")).firstMatch
        for _ in 0..<24 {
            if focusedMood.exists { break }
            remote.press(.down)
        }
        XCTAssertTrue(focusedMood.exists, app.debugDescription)
        // Pick a non-first card, also exercising horizontal scroll restoration.
        for _ in 0..<4 { remote.press(.right) }
        XCTAssertTrue(focusedMood.exists, app.debugDescription)
        let origin = app.buttons[focusedMood.identifier]
        remote.press(.select)
        XCTAssertTrue(app.staticTexts["music.moodContent"].waitForExistence(timeout: 40), app.debugDescription)
        remote.press(.down)
        remote.press(.right)
        remote.press(.menu)
        XCTAssertTrue(origin.waitForExistence(timeout: 15), app.debugDescription)
        waitForFocus(origin)
        XCTAssertFalse(app.staticTexts["music.moodContent"].exists)
        capture("mood-return-origin")
    }

    @MainActor func testMoodPlaybackDoesNotCrash() {
        let app = openMusic()
        focusFirstCard(app)
        let focusedMood = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND hasFocus == true", "music.mood.")).firstMatch
        for _ in 0..<6 {
            if focusedMood.exists { break }
            XCUIRemote.shared.press(.down)
        }
        XCTAssertTrue(focusedMood.exists, app.debugDescription)
        capture("mood-focused")
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(app.staticTexts["music.moodContent"].waitForExistence(timeout: 40), app.debugDescription)
        XCTAssertTrue(firstCard(app).waitForExistence(timeout: 30))
        focusFirstCard(app)
        let kind = firstCard(app).value as? String
        XCUIRemote.shared.press(.select)
        if kind == "song" || kind == "video" {
            verifyPlayer(app, name: "mood")
        } else {
            openCollectionAndPlay(app, name: "mood")
        }
    }
}
