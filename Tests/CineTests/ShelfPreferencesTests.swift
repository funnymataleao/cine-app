import XCTest
@testable import CineShowcase

final class ShelfPreferencesTests: XCTestCase {
    func testMergeKeepsSavedOrderDropsUnknownAppendsNew() {
        let saved = [ShelfEntry(id: "c", enabled: false), ShelfEntry(id: "gone", enabled: true), ShelfEntry(id: "a", enabled: true)]
        let merged = ShelfOrder.merge(saved: saved, catalog: ["a", "b", "c", "d"], disabledByDefault: ["d"])
        XCTAssertEqual(merged.map(\.id), ["c", "a", "b", "d"])
        XCTAssertEqual(merged.map(\.enabled), [false, true, true, false])
    }

    func testNothingSavedGivesCatalog() {
        XCTAssertEqual(ShelfOrder.merge(saved: nil, catalog: ["x", "y"]).map(\.id), ["x", "y"])
    }

    func testHomeShelvesFollowSavedOrderAndVisibility() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "shelf-tests"))
        defaults.removePersistentDomain(forName: "shelf-tests")
        let profile = UUID()
        var entries = HomeShelfPreferences.entries(profile, defaults: defaults)
        XCTAssertEqual(entries.map(\.id), HomeShelfPreferences.catalog.map(\.id))
        XCTAssertTrue(entries.allSatisfy(\.enabled))
        entries.swapAt(0, 1)
        entries[2].enabled = false
        HomeShelfPreferences.save(entries, profileID: profile, defaults: defaults)
        let reloaded = HomeShelfPreferences.entries(profile, defaults: defaults)
        XCTAssertEqual(reloaded, entries)
        HomeShelfPreferences.reset(profile, defaults: defaults)
        XCTAssertEqual(HomeShelfPreferences.entries(profile, defaults: defaults).map(\.id), HomeShelfPreferences.catalog.map(\.id))
    }
}
