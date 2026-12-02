import Foundation

enum AppSecrets {
    private static func value(_ key: String) -> String? {
        guard let value = Bundle.main.object(forInfoDictionaryKey: key) as? String,
              !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !value.hasPrefix("$(") else { return nil }
        return value
    }

    static var tmdbKey: String? { ProcessInfo.processInfo.environment["CINE_DISABLE_TMDB"] == "1" ? nil : value("CineTMDBKey") }
    static var mdbListKey: String? { value("CineMDBListKey") }
    static var kinopubClientID: String? { value("CineKinopubClientID") }
    static var kinopubClientSecret: String? { value("CineKinopubClientSecret") }
}
