import XCTest
import SwiftData
@testable import CineShowcase

final class ProfileStoreTests: XCTestCase {
    @MainActor
    func testRestoresLastSelectedProfile() throws {
        let suite = "cine.tests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            Localizer.setLanguage(.en)
        }
        let container = try ModelContainer(for: Profile.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let first = ProfileStore(context: ModelContext(container), defaults: defaults)
        _ = try XCTUnwrap(first.create(name: "One", avatar: 0, language: .en))
        let second = try XCTUnwrap(first.create(name: "Two", avatar: 1, language: .fr))
        first.select(second)
        let restored = ProfileStore(context: ModelContext(container), defaults: defaults)
        XCTAssertEqual(restored.profiles.count, 2)
        XCTAssertEqual(restored.active?.id, second.id)
        XCTAssertEqual(Localizer.language, .fr)
    }
}
