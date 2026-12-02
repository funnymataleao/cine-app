import Foundation

/// Identifiers derived from the build's bundle ID, so forks signed with their
/// own bundle ID get their own Keychain items and log subsystem.
enum AppIdentity {
    static let bundleID = Bundle.main.bundleIdentifier ?? "com.example.cine"
    static let homepage = "https://github.com/funnymataleao/cine-app"
    static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }
    /// Polite User-Agent for open metadata APIs (MusicBrainz, Wikidata, LRCLIB).
    static var userAgent: String { "CINE/\(version) (+\(homepage))" }
}
