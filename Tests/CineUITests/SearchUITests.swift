import XCTest

final class SearchUITests: XCTestCase {
    @MainActor
    func testBackFromEmptySearchOpensRail() {
        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launchArguments = ["-UITestFixtures", "-UITestReduceMotion"]
        app.launch()
        let focused = NSPredicate(format: "hasFocus == true")
        expectation(for: focused, evaluatedWith: app.buttons["hero.play"])
        waitForExpectations(timeout: 20)
        remote.press(.menu)
        let search = app.buttons["rail.search"]
        XCTAssertTrue(search.waitForExistence(timeout: 8))
        remote.press(.up)
        expectation(for: focused, evaluatedWith: search)
        waitForExpectations(timeout: 8)
        remote.press(.select)
        XCTAssertTrue(app.searchFields.firstMatch.waitForExistence(timeout: 8))
        remote.press(.menu)
        XCTAssertTrue(search.waitForExistence(timeout: 8))
        XCTAssertEqual(app.state, .runningForeground)
    }

    @MainActor
    func testSearchResultsAndReturnFocus() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launchArguments = ["-UITestFixtures", "-UITestReduceMotion"]
        app.launch()
        let play = app.buttons["hero.play"]
        let initial = NSPredicate(format: "hasFocus == true")
        expectation(for: initial, evaluatedWith: play)
        waitForExpectations(timeout: 20)
        remote.press(.menu)
        let search = app.buttons["rail.search"]
        XCTAssertTrue(search.waitForExistence(timeout: 8))
        XCTAssertLessThan(search.frame.minY, app.buttons["rail.home"].frame.minY)
        remote.press(.up)
        expectation(for: initial, evaluatedWith: search)
        waitForExpectations(timeout: 8)
        remote.press(.select)
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        field.typeText("dune")
        XCTAssertTrue(app.staticTexts["Best match"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Movies"].exists)
        let poster = app.buttons["search.poster.movies|movie:438631"]
        XCTAssertTrue(poster.waitForExistence(timeout: 8))
        for _ in 0..<8 {
            if poster.hasFocus { break }
            remote.press(.down)
        }
        XCTAssertTrue(poster.hasFocus, app.debugDescription)
        remote.press(.select)
        XCTAssertTrue(app.buttons["details.play"].waitForExistence(timeout: 12))
        remote.press(.menu)
        expectation(for: initial, evaluatedWith: poster)
        waitForExpectations(timeout: 12)
    }
}
