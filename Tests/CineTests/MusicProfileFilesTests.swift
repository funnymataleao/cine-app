import XCTest
@testable import CineShowcase

final class MusicProfileFilesTests: XCTestCase {
    func testMigrationMovesLargeValuesOutOfPreferencesKeyByKey() {
        let defaults = UserDefaults.standard
        let id = UUID().uuidString
        let recent = "music.recent.v1." + id
        let snapshot = "music.account.snapshot.v1." + id
        let unrelated = "cine.tests.unrelated." + id
        let blob = Data(repeating: 7, count: 64 * 1_024)
        defaults.set(blob, forKey: recent)
        defaults.set(blob, forKey: snapshot)
        defaults.set("keep", forKey: unrelated)
        defer {
            MusicProfileFiles.remove(recent)
            MusicProfileFiles.remove(snapshot)
            defaults.removeObject(forKey: unrelated)
        }

        MusicProfileFiles.migrate()

        XCTAssertNil(defaults.object(forKey: recent))
        XCTAssertNil(defaults.object(forKey: snapshot))
        XCTAssertEqual(defaults.string(forKey: unrelated), "keep")
        XCTAssertEqual(MusicProfileFiles.value(for: recent) as? Data, blob)
        XCTAssertEqual(MusicProfileFiles.value(for: snapshot) as? Data, blob)

        // Running again on an already migrated domain changes nothing.
        MusicProfileFiles.migrate()
        XCTAssertEqual(MusicProfileFiles.value(for: recent) as? Data, blob)
        XCTAssertEqual(defaults.string(forKey: unrelated), "keep")
    }
}
