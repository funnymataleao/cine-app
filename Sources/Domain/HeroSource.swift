import Foundation

enum HeroSource: String, CaseIterable, Codable {
    case trendingWeek, trendingToday, popularMovies, popularSeries, nowPlaying, newSeries
    case netflix, hbo, appleTV, disney, prime, topRated

    var title: String {
        switch self {
        case .trendingWeek: L("Trending This Week")
        case .trendingToday: L("Most Watched Today")
        case .popularMovies: L("Popular Movies")
        case .popularSeries: L("Popular Series")
        case .nowPlaying: L("New in Theaters")
        case .newSeries: L("New Series")
        case .netflix: L("New on Netflix")
        case .hbo: L("New on HBO")
        case .appleTV: L("New on Apple TV")
        case .disney: L("New on Disney+")
        case .prime: L("New on Prime Video")
        case .topRated: L("Top Rated")
        }
    }

    static func key(_ profileID: UUID) -> String { "cine.heroSources." + profileID.uuidString }
    static func selected(_ profileID: UUID, defaults: UserDefaults = .standard) -> [HeroSource] {
        let values = defaults.stringArray(forKey: key(profileID))?.compactMap(HeroSource.init(rawValue:)) ?? []
        return values.isEmpty ? [.trendingWeek] : values
    }

    static func roundRobin(_ lists: [[Title]], limit: Int = 10) -> [Title] {
        guard limit > 0 else { return [] }
        var result: [Title] = []
        var seen = Set<String>()
        for index in 0..<(lists.map(\.count).max() ?? 0) {
            for list in lists where list.indices.contains(index) {
                let item = list[index]
                if item.backdropURL != nil && !item.name.isEmpty && seen.insert(item.id).inserted {
                    result.append(item)
                    if result.count == limit { return result }
                }
            }
        }
        return result
    }
}
