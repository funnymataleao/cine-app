import XCTest

final class TitleDetailsUITests: XCTestCase {
    let app = XCUIApplication()
    let remote = XCUIRemote.shared
    @MainActor private func focus(_ id: String, timeout: TimeInterval = 10) {
        let button = app.buttons[id]
        expectation(for: NSPredicate(format: "hasFocus == true"), evaluatedWith: button)
        waitForExpectations(timeout: timeout)
    }
    @MainActor private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
    @MainActor func testPagerNavigationAndDetails() {
        continueAfterFailure = false
        app.launchArguments = ["-UITestFixtures", "-UITestDark"]
        app.launchEnvironment = ["CINE_PERF": "1"]
        app.launch()
        focus("hero.play")
        remote.press(.down)
        focus("shelf.top10.movie:1")
        remote.press(.select)
        capture("C5-opening-diagnostic")
        focus("details.card")
        XCTAssertFalse(app.buttons["details.play"].exists)
        capture("C5-movie-dark")
        remote.press(.right)
        focus("details.card")
        XCTAssertEqual(app.buttons["details.card"].label, "Glass Horizon")
        remote.press(.left)
        focus("details.card")
        XCTAssertNotEqual(app.buttons["details.card"].label, "Glass Horizon")
        remote.press(.right)
        focus("details.card")
        XCTAssertEqual(app.buttons["details.card"].label, "Glass Horizon")
        capture("C5-series-dark")
        remote.press(.up)
        focus("details.play")
        XCTAssertFalse(app.buttons["details.card"].exists)
        capture("C5-r8-fullscreen-up-play")
        remote.press(.down)
        XCTAssertTrue(app.staticTexts["details.trailers"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["details.seasons"].exists)
        XCTAssertEqual(app.buttons.matching(identifier: "details.play").count, 1)
        XCTAssertEqual(app.buttons.matching(identifier: "details.trailer").count, 1)
        XCTAssertEqual(app.buttons.matching(identifier: "details.list").count, 1)
        capture("C5-full-page-dark")
        focus("details.video.fixture-1")
        remote.press(.up)
        focus("details.card")
        XCTAssertEqual(app.buttons["details.card"].label, "Glass Horizon")
        remote.press(.menu)
        focus("shelf.top10.tv:2")
    }
    @MainActor func testHorizontalActionFocusAndVersions() {
        continueAfterFailure = false
        app.launchArguments = ["-UITestFixtures", "-UITestDark"]
        app.launch()
        focus("hero.play")
        remote.press(.down)
        focus("shelf.top10.movie:1")
        remote.press(.select)
        focus("details.card")
        remote.press(.down)
        focus("details.play")
        capture("r27-focused-play")
        remote.press(.right)
        focus("details.versions")
        capture("r27-focused-versions")
        remote.press(.right)
        expectation(for: NSPredicate(format: "value == %@", "focused"), evaluatedWith: app.buttons["details.trailer"])
        waitForExpectations(timeout: 5)
        remote.press(.right)
        expectation(for: NSPredicate(format: "value == %@", "focused"), evaluatedWith: app.buttons["details.list"])
        waitForExpectations(timeout: 5)
        remote.press(.left)
        expectation(for: NSPredicate(format: "value == %@", "focused"), evaluatedWith: app.buttons["details.trailer"])
        waitForExpectations(timeout: 5)
        remote.press(.left)
        focus("details.versions")
        remote.press(.select)
        XCTAssertTrue(app.staticTexts["versions.empty"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["versions.close"].exists)
        capture("r29-versions-dialog")
        remote.press(.menu)
        focus("details.versions")
        remote.press(.left)
        focus("details.play")
        remote.press(.select)
        XCTAssertTrue(app.staticTexts["versions.empty"].waitForExistence(timeout: 8))
    }
    @MainActor func testMoviePageLight() {
        continueAfterFailure = false
        app.launchArguments = ["-UITestFixtures", "-UITestLight"]
        app.launchEnvironment = ["CINE_PERF": "1"]
        app.launch()
        focus("hero.play")
        remote.press(.down)
        focus("shelf.top10.movie:1")
        remote.press(.select)
        focus("details.card")
        capture("C5-movie-light")
        remote.press(.down)
        focus("details.play")
        XCTAssertFalse(app.buttons["details.card"].exists)
        capture("C5-r7-fullscreen-down")
        remote.press(.menu)
        focus("details.card")
        XCTAssertNotEqual(app.buttons["details.card"].value as? String, "unfolded")
        XCTAssertFalse(app.buttons["details.play"].exists)
        capture("C5-r7-folded-back")
        remote.press(.down)
        focus("details.play")
        XCTAssertFalse(app.buttons["details.card"].exists)
        remote.press(.down)
        XCTAssertTrue(app.staticTexts["details.trailers"].waitForExistence(timeout: 10))
        capture("C5-movie-full-light")
        // Move through the rows using the same focus engine as on Office.
        for _ in 0..<4 { remote.press(.down) }
        capture("C5-movie-lower-light")
        remote.press(.menu)
        focus("details.card")
    }
    @MainActor func testSeriesSeasonsLight() {
        continueAfterFailure = false
        app.launchArguments = ["-UITestFixtures", "-UITestLight"]
        app.launch()
        focus("hero.play")
        remote.press(.down)
        focus("shelf.top10.movie:1")
        remote.press(.right)
        focus("shelf.top10.tv:2")
        remote.press(.select)
        focus("details.card")
        capture("C5-series-light")
        remote.press(.down)
        focus("details.play")
        XCTAssertFalse(app.buttons["details.card"].exists)
        capture("C5-r7-fullscreen-down")
        remote.press(.down)
        XCTAssertTrue(app.staticTexts["details.seasons"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["details.episode.1.1"].waitForExistence(timeout: 10))
        // The first trailer is focused directly by the single-page scroll.
        focus("details.video.fixture-1")
        remote.press(.down)
        // The native focus engine aligns by center: depending on focus geometry,
        // moving down from the first wide trailer can land on season 2.
        if app.buttons["details.season.2"].hasFocus { remote.press(.left) }
        focus("details.season.1")
        XCTAssertTrue(app.buttons["details.episode.1.1"].waitForExistence(timeout: 10))
        remote.press(.right)
        focus("details.season.2")
        XCTAssertTrue(app.buttons["details.episode.2.1"].waitForExistence(timeout: 10))
        capture("C5-season2-light")
        remote.press(.menu)
        focus("details.card")
    }
    @MainActor func testCardAutoplay() {
        continueAfterFailure = false
        app.launchArguments = ["-UITestFixtures", "-UITestDark", "-UITestAutoplay"]
        app.launch()
        focus("hero.play")
        remote.press(.down)
        focus("shelf.top10.movie:1")
        remote.press(.select)
        focus("details.card")
        let card = app.buttons["details.card"]
        expectation(for: NSPredicate(format: "value == %@", "trailer-playing"), evaluatedWith: card)
        waitForExpectations(timeout: 12)
        capture("C5-r2-autoplay")
        remote.press(.right)
        focus("details.card")
        XCTAssertEqual(card.label, "Glass Horizon")
        expectation(for: NSPredicate(format: "value == %@", "trailer-playing"), evaluatedWith: card)
        waitForExpectations(timeout: 12)
        capture("r26-second-card-autoplay")
    }
    @MainActor func testShelfHeaderStableAfterDetailsBack() {
        continueAfterFailure = false
        app.launchArguments = ["-UITestFixtures", "-UITestDark"]
        app.launch()
        focus("hero.play")
        remote.press(.down)
        focus("shelf.top10.movie:1")
        remote.press(.down)
        let weekly = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND hasFocus == true", "shelf.weekly.")).firstMatch
        XCTAssertTrue(weekly.waitForExistence(timeout: 10))
        let destination = weekly.identifier
        let header = app.descendants(matching: .any).matching(identifier: "shelf.header.weekly").firstMatch
        let heading = app.staticTexts["shelf.title.weekly"]
        XCTAssertTrue(header.waitForExistence(timeout: 10))
        let meta = app.descendants(matching: .any).matching(identifier: "shelf.metadata.weekly").firstMatch
        let overview = app.descendants(matching: .any).matching(identifier: "shelf.overview.weekly").firstMatch
        XCTAssertTrue(meta.exists)
        XCTAssertTrue(overview.exists)
        let before = [heading.frame.minY, meta.frame.minY, overview.frame.minY]
        capture("C5-r9-shelf-before")
        remote.press(.select)
        focus("details.card")
        remote.press(.menu)
        focus(destination)
        let after = [heading.frame.minY, meta.frame.minY, overview.frame.minY]
        for (a,b) in zip(before, after) { XCTAssertEqual(a, b, accuracy: 2) }
        capture("C5-r9-shelf-after")
    }
}
