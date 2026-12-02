import XCTest

final class HeroTests: XCTestCase {
    let app = XCUIApplication()
    let remote = XCUIRemote.shared

    @MainActor
    private func launch(_ flags: [String] = []) {
        continueAfterFailure = false
        app.launchArguments = ["-UITestFixtures"] + flags
        app.launch()
    }

    @MainActor
    private var page: XCUIElement {
        app.descendants(matching: .any).matching(identifier: "hero.page").firstMatch
    }

    @MainActor
    private func button(_ id: String) -> XCUIElement {
        app.buttons.matching(identifier: id).firstMatch
    }

    @MainActor
    private func requireFocus(_ id: String, timeout: TimeInterval = 10) {
        let button = button(id)
        expectation(for: NSPredicate(format: "hasFocus == true"), evaluatedWith: button)
        waitForExpectations(timeout: timeout)
    }

    @MainActor
    private func requirePage(_ value: String, timeout: TimeInterval = 8) {
        expectation(for: NSPredicate(format: "value == %@", value), evaluatedWith: page)
        waitForExpectations(timeout: timeout)
    }

    @MainActor
    func testLiveColdLaunchFocus() throws {
        app.launchEnvironment = ["CINE_VERIFY_LANGUAGE": "ru"]
        app.launchArguments = []
        app.launch()
        requireFocus("hero.play", timeout: 45)
        // The native navigation must remain closed even after metadata arrives.
        sleep(3)
        XCTAssertTrue(button("hero.play").hasFocus, app.debugDescription)
        capture("r3-live-cold-launch-focus")
    }

    @MainActor
    func testPlaylistPicker() {
        launch(["-UITestDark"])
        requireFocus("hero.play")
        remote.press(.right)
        requireFocus("hero.list")
        remote.press(.select)
        let watchLater = button("playlists.watch-later")
        XCTAssertTrue(watchLater.waitForExistence(timeout: 8))
        requireFocus("playlists.watch-later")
        XCTAssertTrue(button("playlists.new").exists)
        XCTAssertEqual(watchLater.value as? String, "not selected")
        remote.press(.select)
        expectation(for: NSPredicate(format: "value == %@", "selected"), evaluatedWith: watchLater)
        waitForExpectations(timeout: 5)
        capture("C6-playlists-selected")
        remote.press(.select)
        expectation(for: NSPredicate(format: "value == %@", "not selected"), evaluatedWith: watchLater)
        waitForExpectations(timeout: 5)
        remote.press(.menu)
        requireFocus("hero.list")
        remote.press(.select)
        XCTAssertTrue(watchLater.waitForExistence(timeout: 8))
        XCTAssertEqual(watchLater.value as? String, "not selected")
        remote.press(.menu)
        requireFocus("hero.list")
    }

    @MainActor
    func testHeroNavigation() {
        launch(["-UITestDark"])
        requireFocus("hero.play")
        requirePage("1")
        capture("r3-hero-launch")
        for _ in 0..<3 { remote.press(.right) }
        requireFocus("hero.next")
        for expected in ["2", "3", "4"] {
            remote.press(.right)
            requirePage(expected)
            requireFocus("hero.next")
            XCTAssertFalse(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND hasFocus == true", "shelf.")).firstMatch.exists)
        }
        capture("r3-hero-page4")
        remote.press(.select)
        requirePage("5")
        requireFocus("hero.next")
        remote.press(.down)
        requireFocus("shelf.top10.movie:1")
        requireShelfTop("top10")
        XCTAssertFalse(app.descendants(matching: .any)["rail.collapsed"].exists)
        capture("r3-top10-focus")
        XCTAssertFalse(app.descendants(matching: .any).matching(identifier: "shelf.header.top10").firstMatch.exists)
        remote.press(.right)
        requireFocus("shelf.top10.tv:2")
        capture("r3-top10-adjacent")
        remote.press(.down)
        let weekly = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND hasFocus == true", "shelf.weekly.")).firstMatch
        XCTAssertTrue(weekly.waitForExistence(timeout: 8))
        requireShelfTop("weekly")
        let header = app.descendants(matching: .any).matching(identifier: "shelf.header.weekly").firstMatch
        XCTAssertTrue(header.exists)
        let heading = app.staticTexts["shelf.title.weekly"]
        let firstCard = button("shelf.weekly.movie:1")
        let cardY = firstCard.frame.minY
        XCTAssertEqual(cardY - heading.frame.maxY, 16 + 200 + 16, accuracy: 5)
        capture("r3-weekly")
        remote.press(.right)
        Thread.sleep(forTimeInterval: 0.7)
        XCTAssertEqual(firstCard.frame.minY, cardY, accuracy: 1)
        capture("r3-weekly-next")
        remote.press(.up)
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND hasFocus == true", "shelf.top10.")).firstMatch.waitForExistence(timeout: 8))
        requireShelfTop("top10")
        remote.press(.up)
        requireFocus("hero.play")
    }

    @MainActor
    func testBackFromFeedReturnsToHeroThenTogglesNavigation() {
        launch(["-UITestDark"])
        requireFocus("hero.play")
        for shelf in ["top10", "weekly", "movies", "series"] {
            remote.press(.down)
            let focused = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND hasFocus == true", "shelf." + shelf + ".")).firstMatch
            XCTAssertTrue(focused.waitForExistence(timeout: 10), app.debugDescription)
        }
        remote.press(.menu)
        requireFocus("hero.play")
        XCTAssertFalse(button("rail.home").exists)
        remote.press(.menu)
        requireFocus("rail.home")
        remote.press(.menu)
        requireFocus("hero.play")
        XCTAssertFalse(button("rail.home").exists)
    }

    @MainActor
    func testPreviousAndSidebar() {
        launch()
        requireFocus("hero.play")
        remote.press(.left)
        requirePage("10")
        requireFocus("hero.play")
        remote.press(.left)
        requirePage("9")
        requireFocus("hero.play")
        remote.press(.menu)
        requireFocus("rail.home", timeout: 5)
        XCTAssertEqual(page.value as? String, "9")
        capture("r3-sidebar")
    }

    @MainActor
    func testLightThemeHomeAndShelf() {
        launch(["-UITestLight"])
        requireFocus("hero.play")
        capture("r2-hero-light")
        remote.press(.down)
        requireFocus("shelf.top10.movie:1")
        capture("r2-hero-light-shelf")
    }

    @MainActor
    func testAutoplayWithoutTrailerAndReduceMotion() {
        launch(["-UITestAutoplay"])
        requireFocus("hero.play")
        requirePage("1")
        requirePage("2", timeout: 12)
        requireFocus("hero.play")
        app.terminate()
        launch(["-UITestAutoplay", "-UITestReduceMotion"])
        requireFocus("hero.play")
        requirePage("1")
        sleep(9)
        XCTAssertEqual(page.value as? String, "1")
        capture("r2-reduce-motion")
        for _ in 0..<3 { remote.press(.right) }
        requireFocus("hero.next")
        remote.press(.select)
        requirePage("2")
        requireFocus("hero.next")
    }

    @MainActor
    func testTransitionSamples() {
        launch(["-UITestSlowTransition"])
        requireFocus("hero.play")
        for _ in 0..<3 { remote.press(.right) }
        requireFocus("hero.next")
        remote.press(.select)
        Thread.sleep(forTimeInterval: 0.30)
        capture("r2-transition-25")
        Thread.sleep(forTimeInterval: 0.18)
        capture("r2-transition-50")
        Thread.sleep(forTimeInterval: 0.35)
        capture("r2-transition-75")
        requirePage("2")
    }

    @MainActor
    func testIndicatorProgressSamples() {
        for (index, value) in ["0", "0.5", "1"].enumerated() {
            if index > 0 { app.terminate() }
            launch(["-UITestIndicator=" + value])
            requireFocus("hero.play")
            capture("r2-indicator-" + value)
        }
    }

    @MainActor
    func testSeeAllGrid() {
        launch(["-UITestDark"])
        requireFocus("hero.play")
        remote.press(.down)
        requireFocus("shelf.top10.movie:1")
        remote.press(.down)
        let all = button("shelf.weekly.all")
        XCTAssertTrue(all.waitForExistence(timeout: 5))
        for _ in 0..<20 {
            if all.hasFocus { break }
            remote.press(.right)
        }
        XCTAssertTrue(all.hasFocus)
        remote.press(.select)
        let grid = app.scrollViews["shelf.grid"]
        XCTAssertTrue(grid.waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["hero.play"].exists)
        XCTAssertFalse(app.buttons["details.card"].exists)
        capture("r28-see-all-grid")
        remote.press(.down)
        capture("r28-see-all-scroll")
        remote.press(.menu)
        requireFocus("shelf.weekly.all")
    }

    @MainActor
    func testCatalogFeed() {
        launch(["-UITestDark"])
        requireFocus("hero.play")
        remote.press(.down)
        let ids = ["top10","weekly","theaters","upcoming","movies","series","onair","netflix","hbo","apple","disney","prime","hulu","marvel","pixar","a24","topmovies","topseries","action","comedy","scifi","horror","crime","animation","docs","anime","kdrama","french","russian"]
        for (index, id) in ids.enumerated() {
            let item = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND hasFocus == true", "shelf."+id+".")).firstMatch
            XCTAssertTrue(item.waitForExistence(timeout: 8), "Row " + id + "\n" + app.debugDescription)
            if index == 0 { capture("r2-feed-top") }
            if index == 9 { capture("r2-feed-middle") }
            if index == 28 { capture("r2-feed-end") }
            if index < ids.count - 1 { remote.press(.down) }
        }
        let bottom = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND hasFocus == true", "shelf.russian.")).firstMatch
        for _ in 0..<4 {
            let previous = bottom.identifier
            remote.press(.right)
            XCTAssertTrue(bottom.waitForExistence(timeout: 5))
            XCTAssertNotEqual(bottom.identifier, previous)
        }
        for id in ids.reversed().dropFirst() {
            remote.press(.up)
            let item = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND hasFocus == true", "shelf."+id+".")).firstMatch
            XCTAssertTrue(item.waitForExistence(timeout: 8), "Return row " + id)
        }
    }

    @MainActor
    func testShelfRemembersHeaderWhenFocusLeaves() {
        launch(["-UITestDark"])
        requireFocus("hero.play")
        remote.press(.down)
        requireFocus("shelf.top10.movie:1")
        for id in ["weekly", "theaters", "upcoming", "movies", "series"] {
            remote.press(.down)
            let focused = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND hasFocus == true", "shelf."+id+".")).firstMatch
            XCTAssertTrue(focused.waitForExistence(timeout: 8))
        }
        let focused = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND hasFocus == true", "shelf.series.")).firstMatch
        for _ in 0..<3 { remote.press(.right) }
        XCTAssertTrue(focused.waitForExistence(timeout: 8))
        let selected = String(focused.identifier.dropFirst("shelf.series.".count))
        XCTAssertNotEqual(selected, "movie:1")
        let header = app.descendants(matching: .any).matching(identifier: "shelf.header.series").firstMatch
        expectation(for: NSPredicate(format: "value == %@", selected), evaluatedWith: header)
        waitForExpectations(timeout: 8)
        remote.press(.up)
        let movies = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND hasFocus == true", "shelf.movies.")).firstMatch
        XCTAssertTrue(movies.waitForExistence(timeout: 8))
        XCTAssertEqual(header.value as? String, selected)
        let moviesSelected = String(movies.identifier.dropFirst("shelf.movies.".count))
        let moviesHeader = app.descendants(matching: .any).matching(identifier: "shelf.header.movies").firstMatch
        remote.press(.down)
        XCTAssertTrue(focused.waitForExistence(timeout: 8))
        XCTAssertEqual(moviesHeader.value as? String, moviesSelected)
        let seriesSelected = String(focused.identifier.dropFirst("shelf.series.".count))
        remote.press(.down)
        let onair = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND hasFocus == true", "shelf.onair.")).firstMatch
        XCTAssertTrue(onair.waitForExistence(timeout: 8))
        XCTAssertEqual(header.value as? String, seriesSelected)
    }

    @MainActor
    func testCatalogError() {
        app.launchEnvironment = ["CINE_DISABLE_TMDB": "1", "CINE_VERIFY_LANGUAGE": "en"]
        app.launchArguments = []
        app.launch()
        XCTAssertTrue(app.staticTexts["Couldn't load the catalog"].waitForExistence(timeout: 10))
        requireFocus("catalog.retry")
        capture("r1-catalog-error")
    }

    @MainActor
    private func requireShelfTop(_ id: String) {
        let heading = app.staticTexts.matching(identifier: "shelf.title." + id).firstMatch
        XCTAssertTrue(heading.exists)
        let top = app.frame.minY + 120
        let settled = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            abs(heading.frame.minY - top) < 5
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [settled], timeout: 5), .completed)
        XCTAssertEqual(heading.frame.minY, top, accuracy: 5)
    }

    @MainActor
    private func capture(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name + ".png"
        shot.lifetime = .keepAlways
        add(shot)
    }
}
