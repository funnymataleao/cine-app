import XCTest

final class KinopubSettingsUITests: XCTestCase {
    @MainActor private func openSettings(theme: String, extra: [String] = [], mock: Bool = true) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-UITestFixtures", "-UITest" + theme] + (mock ? ["-UITestKinopubMock"] : []) + extra
        app.launch()
        let remote = XCUIRemote.shared
        let focused = NSPredicate(format: "hasFocus == true")
        let play = app.buttons.matching(identifier: "hero.play").matching(focused).firstMatch
        let home = app.buttons.matching(identifier: "rail.home").matching(focused).firstMatch
        let settings = app.buttons.matching(identifier: "rail.settings").matching(focused).firstMatch
        XCTAssertTrue(app.buttons["hero.play"].waitForExistence(timeout: 12))
        if !home.exists && !settings.exists {
            XCTAssertTrue(play.waitForExistence(timeout: 5), app.debugDescription)
            remote.press(.menu)
        }
        if !settings.exists {
            XCTAssertTrue(home.waitForExistence(timeout: 5), app.debugDescription)
            remote.press(.down)
        }
        XCTAssertTrue(settings.waitForExistence(timeout: 5), app.debugDescription)
        remote.press(.select)
        for id in ["profile", "switchProfile", "language", "kinopub"] {
            if id != "profile" { remote.press(.down) }
            assertFocused("settings.row." + id, app)
        }
        return app
    }
    @MainActor private func assertFocused(_ identifier: String, _ app: XCUIApplication) {
        XCTAssertTrue(app.buttons.matching(identifier: identifier).matching(NSPredicate(format: "hasFocus == true")).firstMatch.waitForExistence(timeout: 5), "Expected focus on \(identifier)")
    }
    @MainActor private func capture(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name + ".png"
        shot.lifetime = .keepAlways
        add(shot)
    }
    @MainActor private func verifyScreens(theme: String) {
        continueAfterFailure = false
        let prefix = theme.lowercased() + "-kinopub-"
        let remote = XCUIRemote.shared
        let app = openSettings(theme: theme)
        let row = app.buttons["settings.row.kinopub"]
        XCTAssertTrue(row.label.contains("Not connected"))
        capture(prefix + "list")
        remote.press(.select)
        assertFocused("kinopub.signin", app)
        capture(prefix + "signin")
        remote.press(.select)
        XCTAssertTrue(app.staticTexts["kinopub.code"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["kinopub.code"].label, "K7Q2M")
        XCTAssertEqual(app.staticTexts["kinopub.address"].label, "kino.watch/device")
        XCTAssertTrue(app.descendants(matching: .any)["kinopub.qr"].exists)
        XCTAssertTrue(app.staticTexts["kinopub.countdown"].exists)
        assertFocused("kinopub.cancel", app)
        capture(prefix + "code")
        remote.press(.select)
        assertFocused("kinopub.signin", app)
        remote.press(.menu)
        assertFocused("settings.row.kinopub", app)
    }

    @MainActor private func verifyConnected(theme: String) {
        continueAfterFailure = false
        let prefix = theme.lowercased() + "-kinopub-"
        let remote = XCUIRemote.shared
        let connected = openSettings(theme: theme, extra: ["-UITestKinopubConnected"])
        XCTAssertTrue(connected.buttons["settings.row.kinopub"].label.contains("Connected"))
        remote.press(.select)
        assertFocused("kinopub.signout", connected)
        XCTAssertTrue(connected.staticTexts["kinopub.username"].exists)
        XCTAssertEqual(connected.staticTexts["kinopub.username"].label, "cine_tester")
        XCTAssertTrue(connected.staticTexts["Subscription: 42 days"].exists)
        capture(prefix + "connected")
    }

    @MainActor private func verifyUnavailable(theme: String) {
        continueAfterFailure = false
        let prefix = theme.lowercased() + "-kinopub-"
        let remote = XCUIRemote.shared
        let failed = openSettings(theme: theme, extra: ["-UITestKinopubUnavailable"])
        remote.press(.select)
        assertFocused("kinopub.signin", failed)
        remote.press(.select)
        XCTAssertTrue(failed.staticTexts["kinopub.error"].waitForExistence(timeout: 5))
        XCTAssertEqual(failed.staticTexts["kinopub.error"].label, "Kinopub is unavailable. Check your connection.")
        assertFocused("kinopub.retry", failed)
        capture(prefix + "unavailable")
        remote.press(.menu)
        assertFocused("settings.row.kinopub", failed)
        XCTAssertTrue(failed.buttons["settings.row.kinopub"].label.contains("Unavailable"))
    }
    @MainActor func testDarkTheme() { verifyScreens(theme: "Dark") }
    @MainActor func testLightTheme() { verifyScreens(theme: "Light") }
    @MainActor func testConnectedDark() { verifyConnected(theme: "Dark") }
    @MainActor func testConnectedLight() { verifyConnected(theme: "Light") }
    @MainActor func testUnavailableDark() { verifyUnavailable(theme: "Dark") }
    @MainActor func testUnavailableLight() { verifyUnavailable(theme: "Light") }
}
