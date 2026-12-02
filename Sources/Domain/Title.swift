import Foundation

enum TitleKind: String, Codable, Hashable { case movie, tv }
struct TitleRatings: Hashable {
    var imdb: Double?
    var tomatoes: Int?
    var metacritic: Int?
}
struct Title: Identifiable, Hashable {
    var id: String { "\(kind.rawValue):\(tmdbID)" }
    let tmdbID: Int
    let kind: TitleKind
    var name: String
    var originalName: String?
    var trailerURL: URL?
    var overview: String
    var year: Int?
    var genres: [String] = []
    var runtime: Int?
    var seasons: Int?
    var certification: String?
    var backdropURL: URL?
    var posterURL: URL?
    var logoURL: URL?
    // Catalog summaries do not establish that a logo is absent.
    var logoMetadataResolved = false
    var imdbID: String?
    var voteAverage: Double
    var ratings: TitleRatings?
    /// First release (movie) or first air date (show); a future date means no ratings exist yet.
    var releaseDate: Date? = nil
    /// Earliest documented digital, physical or TV release (not a streaming entitlement).
    var homeReleaseDate: Date? = nil
    var homeReleaseChecked = false
    /// Width / height of `logoURL`, so wide and tall logos can be shown at the same visual weight.
    var logoAspect: Double? = nil
    /// Production countries, localized (details only).
    var countries: [String] = []

    var showsTextTitle: Bool { logoURL == nil && logoMetadataResolved }

    /// A failed download or completed metadata lookup without a usable logo
    /// must render the title, not leave the slot permanently empty.
    func logoDisplay(lookupFinished: Bool, imageFailed: Bool) -> LogoDisplay {
        if logoURL != nil { return imageFailed ? .text : .image }
        return logoMetadataResolved || lookupFinished ? .text : .loading
    }
}


enum LogoDisplay: Equatable { case loading, image, text }

/// Editorial release policy, independent of language or any media server.
/// Missing release data is never evidence of playback availability.
enum CatalogReleasePolicy {
    static let uncertainMovieWindow: TimeInterval = 90 * 86_400

    static func isFuture(_ title: Title, now: Date = .now) -> Bool {
        title.releaseDate.map { $0 > now } ?? false
    }

    static func isUnconfirmedRecentMovie(_ title: Title, now: Date = .now) -> Bool {
        guard title.kind == .movie, let first = title.releaseDate, first <= now else { return false }
        if let home = title.homeReleaseDate { return home > now }
        return now.timeIntervalSince(first) < uncertainMovieWindow
    }

    static func canPromote(_ title: Title, now: Date = .now) -> Bool {
        guard let first = title.releaseDate, first <= now else { return false }
        return !isUnconfirmedRecentMovie(title, now: now)
    }

    static func blocksPlayback(_ title: Title, now: Date = .now) -> Bool {
        isFuture(title, now: now) || isUnconfirmedRecentMovie(title, now: now)
    }
}


/// Freshness of editorial catalog lists, independent of title metadata caches.
enum CatalogRefreshPolicy {
    static func interval(_ source: String) -> TimeInterval {
        if source == "trending/all/day" || source == "tv/on_the_air" { return 3_600 }
        if source == "trending/all/week" || source.contains("with_networks=") { return 10_800 }
        if source.contains("top_rated") { return 86_400 }
        if source.hasPrefix("discover/") { return 43_200 }
        return 10_800
    }

    static func isDue(last: Date?, interval: TimeInterval, now: Date = .now) -> Bool {
        guard let last else { return true }
        return now.timeIntervalSince(last) >= interval
    }

    static func interleave(_ newest: [Title], _ popular: [Title]) -> [Title] {
        var seen = Set<String>()
        var result: [Title] = []
        for i in 0..<max(newest.count, popular.count) {
            for list in [newest, popular] where list.indices.contains(i) {
                let item = list[i]
                if seen.insert(item.id).inserted { result.append(item) }
            }
        }
        return result
    }
}
