import XCTest

final class SettingsFocusUITests: XCTestCase {
    let ids = ["profile", "switchProfile", "language", "findServers", "kinopub", "torrserver", "jellyfin", "plex", "sourceOrder", "prowlarr", "radarr", "sonarr", "overseerr", "jellyseerr", "sliderContent", "backgroundTrailers", "askOnLaunch", "about"]

    @MainActor private func openSettings(_ theme: String = "Dark") -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-UITestFixtures", "-UITest" + theme, "-UITestServerAddress", "http://192.0.2.10:8090"]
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
        assertFocused("profile", app)
        return app
    }
    @MainActor private func assertFocused(_ id: String, _ app: XCUIApplication) {
        let element = app.buttons.matching(identifier: "settings.row." + id)
            .matching(NSPredicate(format: "hasFocus == true")).firstMatch
        XCTAssertTrue(element.waitForExistence(timeout: 5), "Expected \(id): \(app.debugDescription)")
    }
    @MainActor private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name + ".png"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
    @MainActor private func captureTorrServer(_ app: XCUIApplication, theme: String) {
        let row = app.buttons["settings.row.torrserver"]
        XCTAssertEqual(row.frame.width, 1100, accuracy: 40)
        XCTAssertEqual(row.frame.midX, app.frame.midX, accuracy: 20)
        capture(theme + "-settings-torrserver")
        XCUIRemote.shared.press(.select)
        let field = app.descendants(matching: .any).matching(identifier: "settings.server.address").firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertEqual(field.value as? String, "http://192.0.2.10:8090")
        capture(theme + "-settings-torrserver-address")
        XCUIRemote.shared.press(.menu)
        assertFocused("torrserver", app)
    }
    @MainActor func testServerFormConsistency() {
        continueAfterFailure = false
        let app = openSettings()
        let remote = XCUIRemote.shared
        for _ in 0..<5 { remote.press(.down) }
        assertFocused("torrserver", app)
        remote.press(.select)
        let address = app.buttons["settings.server.address"]
        XCTAssertTrue(address.waitForExistence(timeout: 5))
        XCTAssertEqual(address.value as? String, "http://192.0.2.10:8090")
        XCTAssertTrue(address.hasFocus)
        capture("r21-server-address-focus")
        remote.press(.select)
        let editor = app.textFields["settings.server.address.editor"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        XCTAssertEqual(editor.value as? String, "http://192.0.2.10:8090")
        capture("r25-compact-editor")
        remote.press(.menu)
        XCTAssertTrue(address.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["settings.server.username"].exists)
        XCTAssertFalse(app.buttons["settings.server.password"].exists)
        XCTAssertFalse(app.buttons["settings.server.remove"].exists)
        remote.press(.down)
        XCTAssertTrue(app.buttons["settings.server.auth"].hasFocus)
        remote.press(.select)
        XCTAssertTrue(app.buttons["settings.server.username"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["settings.server.password"].exists)
        capture("r25-optional-auth")
        remote.press(.select)
        XCTAssertFalse(app.buttons["settings.server.username"].exists)
        XCTAssertFalse(app.buttons["settings.server.password"].exists)
        remote.press(.down)
        XCTAssertTrue(app.buttons["settings.server.connect"].hasFocus)
        capture("r25-server-action-focus")
    }

    @MainActor func testLocalServiceDiscoveryFixture() {
        continueAfterFailure = false
        let app = openSettings()
        let remote = XCUIRemote.shared
        for _ in 0..<3 { remote.press(.down) }
        assertFocused("findServers", app)
        remote.press(.select)
        let result = app.buttons["settings.discovery.torrserver"]
        XCTAssertTrue(result.waitForExistence(timeout: 8))
        capture("C6-A-discovered")
        if !result.hasFocus { remote.press(.up) }
        XCTAssertTrue(result.hasFocus)
        remote.press(.select)
        let address = app.buttons["settings.server.address"]
        XCTAssertTrue(address.waitForExistence(timeout: 5))
        XCTAssertEqual(address.value as? String, "http://media.local:8090")
        capture("C6-A-selected")
    }
    @MainActor func testEverySettingsRow() {
        continueAfterFailure = false
        let app = openSettings()
        let remote = XCUIRemote.shared
        capture("dark-settings-top")
        for id in ids.dropFirst() {
            remote.press(.down)
            assertFocused(id, app)
            if id == "torrserver" { captureTorrServer(app, theme: "dark") }
        }
        capture("dark-settings-bottom")
        for id in ids.dropLast().reversed() {
            remote.press(.up)
            assertFocused(id, app)
        }
    }
    @MainActor func testReturnFromKinopub() {
        continueAfterFailure = false
        let app = openSettings()
        let remote = XCUIRemote.shared
        for _ in 0..<4 { remote.press(.down) }
        assertFocused("kinopub", app)
        remote.press(.select)
        XCTAssertTrue(app.buttons.matching(identifier: "kinopub.signin").matching(NSPredicate(format: "hasFocus == true")).firstMatch.waitForExistence(timeout: 5))
        remote.press(.menu)
        assertFocused("kinopub", app)
    }
    @MainActor func testSourceOrderAndSliderScreens() {
        continueAfterFailure = false
        let app = openSettings()
        let remote = XCUIRemote.shared
        for _ in 0..<8 { remote.press(.down) }
        assertFocused("sourceOrder", app)
        remote.press(.select)
        let first = app.buttons["settings.order.library"]
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        XCTAssertTrue(first.hasFocus)
        let originalY = first.frame.minY
        remote.press(.select)
        capture("dark-settings-order-lifted")
        remote.press(.down)
        expectation(for: NSPredicate { _, _ in first.frame.minY > originalY }, evaluatedWith: nil)
        waitForExpectations(timeout: 5)
        XCTAssertTrue(first.hasFocus)
        remote.press(.select)
        remote.press(.menu)
        assertFocused("sourceOrder", app)
        remote.press(.select)
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        XCTAssertTrue(first.frame.minY > originalY, "Order must persist")
        remote.press(.menu)
        assertFocused("sourceOrder", app)
        for _ in 0..<6 { remote.press(.down) }
        assertFocused("sliderContent", app)
        remote.press(.select)
        XCTAssertTrue(app.buttons["settings.slider.trendingWeek"].waitForExistence(timeout: 5))
        capture("dark-settings-slider")
    }

    @MainActor func testLightThemeScreens() {
        continueAfterFailure = false
        let app = openSettings("Light")
        let remote = XCUIRemote.shared
        capture("light-settings-top")
        for id in ids.dropFirst() {
            remote.press(.down)
            assertFocused(id, app)
            if id == "torrserver" { captureTorrServer(app, theme: "light") }
        }
        capture("light-settings-bottom")
        for _ in 0..<9 { remote.press(.up) }
        assertFocused("sourceOrder", app)
        remote.press(.select)
        let first = app.buttons["settings.order.library"]
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        remote.press(.select)
        capture("light-settings-order-lifted")
        remote.press(.menu)
        assertFocused("sourceOrder", app)
        for _ in 0..<6 { remote.press(.down) }
        assertFocused("sliderContent", app)
        remote.press(.select)
        XCTAssertTrue(app.buttons["settings.slider.trendingWeek"].waitForExistence(timeout: 5))
        capture("light-settings-slider")
    }
}
