import XCTest
@testable import CineShowcase

final class LocalizationTests: XCTestCase {
    func testAllLanguagesHaveSettingsTranslation() {
        defer { Localizer.setLanguage(.en) }
        XCTAssertEqual(AppLanguage.allCases.count, 10)
        for language in AppLanguage.allCases {
            Localizer.setLanguage(language)
            let value = L("Settings")
            XCTAssertFalse(value.isEmpty, language.rawValue)
            if language != .en {
                XCTAssertNotEqual(value, "Settings", language.rawValue)
            }
            XCTAssertNotNil(Bundle.main.path(forResource: language.rawValue, ofType: "lproj"), language.rawValue)
        }
    }

    func testSettingsTranslation() {
        defer { Localizer.setLanguage(.en) }
        Localizer.setLanguage(.fr)
        XCTAssertEqual(L("Settings"), "Réglages")
        Localizer.setLanguage(.ru)
        XCTAssertEqual(L("Settings"), "Настройки")
        Localizer.setLanguage(.en)
        XCTAssertEqual(L("Settings"), "Settings")
    }
}
