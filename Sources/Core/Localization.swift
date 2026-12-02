import Foundation

enum AppLanguage: String, CaseIterable, Codable {
    case en, fr, ru, es, de, it, pt, uk, pl, tr

    var flag: String {
        switch self {
        case .en: "🇬🇧"
        case .fr: "🇫🇷"
        case .ru: "🇷🇺"
        case .es: "🇪🇸"
        case .de: "🇩🇪"
        case .it: "🇮🇹"
        case .pt: "🇵🇹"
        case .uk: "🇺🇦"
        case .pl: "🇵🇱"
        case .tr: "🇹🇷"
        }
    }

    var nativeName: String {
        switch self {
        case .en: "English"
        case .fr: "Français"
        case .ru: "Русский"
        case .es: "Español"
        case .de: "Deutsch"
        case .it: "Italiano"
        case .pt: "Português"
        case .uk: "Українська"
        case .pl: "Polski"
        case .tr: "Türkçe"
        }
    }

    var tmdbCode: String {
        switch self {
        case .en: "en-US"
        case .fr: "fr-FR"
        case .ru: "ru-RU"
        case .es: "es-ES"
        case .de: "de-DE"
        case .it: "it-IT"
        case .pt: "pt-PT"
        case .uk: "uk-UA"
        case .pl: "pl-PL"
        case .tr: "tr-TR"
        }
    }

    var locale: Locale { Locale(identifier: tmdbCode) }
    var displayName: String { flag + " " + nativeName }
}

func L(_ key: String) -> String {
    Localizer.bundle?.localizedString(forKey: key, value: key, table: nil) ?? key
}

func L(_ key: String, _ args: CVarArg...) -> String {
    String(format: L(key), locale: Localizer.language.locale, arguments: args)
}

enum Localizer {
    private(set) static var language: AppLanguage = .en
    private(set) static var bundle: Bundle?

    static func setLanguage(_ language: AppLanguage) {
        self.language = language
        bundle = language == .en ? nil :
            Bundle.main.path(forResource: language.rawValue, ofType: "lproj").flatMap(Bundle.init(path:))
        UserDefaults.standard.set([language.rawValue], forKey: "AppleLanguages")
    }
}
