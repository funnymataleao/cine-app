import XCTest
@testable import CineShowcase

final class SourceOrderTests: XCTestCase {
    func testDefaultOrders() {
        XCTAssertEqual(AppLanguage.allCases.count, 10)
        for language in AppLanguage.allCases {
            let expected: [SourceKind] = [.ru, .uk].contains(language)
                ? [.library, .kinopub, .torrents]
                : [.library, .torrents, .kinopub]
            XCTAssertEqual(SourceKind.defaultOrder(for: language), expected, language.rawValue)
        }
    }

    func testLanguageChangeResetsOrder() {
        let profile = Profile(name: "Test", avatar: 0, language: .en)
        profile.sourceOrder = ["torrents", "kinopub", "library"]
        profile.language = .ru
        XCTAssertEqual(profile.sourceOrder, ["library", "kinopub", "torrents"])
        profile.language = .uk
        XCTAssertEqual(profile.sourceOrder, ["library", "kinopub", "torrents"])
        profile.language = .fr
        XCTAssertEqual(profile.sourceOrder, ["library", "torrents", "kinopub"])
    }
}
