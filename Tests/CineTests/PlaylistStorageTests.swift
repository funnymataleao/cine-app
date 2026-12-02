import XCTest
@testable import CineShowcase

final class PlaylistStorageTests: XCTestCase {
    func testMigrationIsOneTimeAndProfileScoped() throws {
        let suite = "cine.test.playlists." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(try JSONEncoder().encode(["movie:1", "movie:1", "tv:2"]), forKey: "cine.myList")
        let first = PlaylistStorage(profileID: "one", defaults: defaults)
        let second = PlaylistStorage(profileID: "two", defaults: defaults)
        XCTAssertEqual(first.load().first?.titleIDs, ["movie:1", "tv:2"])
        XCTAssertTrue(second.load().first?.titleIDs.isEmpty == true)
        XCTAssertEqual(first.toggle("movie:1", in: Playlist.watchLaterID).first?.titleIDs, ["tv:2"])
        XCTAssertFalse(first.contains("movie:1"))
        XCTAssertFalse(second.contains("tv:2"))
        XCTAssertNotNil(defaults.data(forKey: "cine.myList"))
    }

    func testCreateAndToggle() throws {
        let suite = "cine.test.playlists." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let storage = PlaylistStorage(profileID: "one", defaults: defaults)
        XCTAssertNil(storage.create("   ", containing: "movie:1"))
        let lists = try XCTUnwrap(storage.create("  Weekend  ", containing: "movie:1"))
        XCTAssertEqual(lists.count, 2)
        XCTAssertEqual(lists[1].name, "Weekend")
        XCTAssertTrue(storage.contains("movie:1"))
        XCTAssertNil(storage.create("weekend", containing: "movie:2"))
        XCTAssertEqual(storage.toggle("movie:1", in: lists[1].id)[1].titleIDs, [])
        XCTAssertFalse(storage.contains("movie:1"))
    }
}
