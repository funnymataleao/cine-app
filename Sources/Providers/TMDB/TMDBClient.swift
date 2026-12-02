import Foundation

struct TMDBClient {
    enum Scope: String { case all, movie, tv }
    enum Window: String { case day, week }
    let language: AppLanguage

    func localizedComponents(path: String, query: [URLQueryItem] = []) -> URLComponents {
        var components = URLComponents(string: "https://api.themoviedb.org/3/" + path)!
        components.queryItems = [URLQueryItem(name: "language", value: language.tmdbCode)] + query
        return components
    }

    fileprivate func get<T: Decodable>(_ type: T.Type, path: String, query: [URLQueryItem] = [], ttl: TimeInterval = 21_600) async throws -> T {
        guard let key = AppSecrets.tmdbKey else { throw HTTPFailure.missingConfiguration }
        var components = localizedComponents(path: path, query: query)
        let cacheKey = components.string ?? path
        if !key.hasPrefix("eyJ") { components.queryItems?.append(URLQueryItem(name: "api_key", value: key)) }
        guard let url = components.url else { throw HTTPFailure.invalidURL }
        var request = URLRequest(url: url, timeoutInterval: 8)
        if key.hasPrefix("eyJ") { request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization") }
        return try await HTTPClient.shared.decode(type, request: request, cacheKey: cacheKey, ttl: ttl)
    }

    func trending(_ scope: Scope, _ window: Window) async throws -> [Title] {
        let page = try await get(TMDBPage.self, path: "trending/\(scope.rawValue)/\(window.rawValue)", ttl: window == .day ? 3_600 : 10_800)
        return page.results.compactMap { $0.asTitle(kind: TitleKind(rawValue: scope.rawValue), language: language) }
    }

    func externalIMDbID(_ title: Title) async throws -> String? {
        let ids = try await get(TMDBRecord.ExternalIDs.self, path: "\(title.kind.rawValue)/\(title.tmdbID)/external_ids", ttl: 86_400)
        return ids.imdb_id
    }

    func details(_ title: Title) async throws -> Title {
        let append = title.kind == .movie ? "images,external_ids,release_dates" : "images,external_ids,content_ratings"
        let record = try await get(TMDBRecord.self, path: "\(title.kind.rawValue)/\(title.tmdbID)", query: [
            .init(name: "append_to_response", value: append),
            .init(name: "include_image_language", value: language.rawValue + ",en,null")
        ])
        var enriched = record.asTitle(kind: title.kind, language: language) ?? title
        if !enriched.logoMetadataResolved {
            enriched.logoURL = title.logoURL
            enriched.logoAspect = title.logoAspect
            enriched.logoMetadataResolved = title.logoMetadataResolved
        }
        if !enriched.homeReleaseChecked {
            enriched.homeReleaseDate = title.homeReleaseDate
            enriched.homeReleaseChecked = title.homeReleaseChecked
        }
        return enriched
    }

    /// Check public release-date metadata for recent movies only. Limit concurrency
    /// and do not query or infer availability from download/search servers.
    private func resolveRecentReleaseDates(_ titles: [Title]) async -> [Title] {
        let now = Date()
        var output = titles
        let candidates = titles.indices.filter {
            !titles[$0].homeReleaseChecked && CatalogReleasePolicy.isUnconfirmedRecentMovie(titles[$0], now: now)
        }
        for start in stride(from: 0, to: candidates.count, by: 4) {
            guard !Task.isCancelled else { break }
            let batch = candidates[start..<min(start + 4, candidates.count)]
            await withTaskGroup(of: (Int, TMDBRecord.ReleaseDates?).self) { group in
                for index in batch {
                    let id = titles[index].tmdbID
                    group.addTask { (index, try? await get(TMDBRecord.ReleaseDates.self, path: "movie/\(id)/release_dates")) }
                }
                for await (index, dates) in group {
                    if let dates {
                        output[index].homeReleaseDate = dates.earliestHomeRelease
                        output[index].homeReleaseChecked = true
                    }
                }
            }
        }
        return output
    }

    private func promoted(_ titles: [Title]) async -> [Title] {
        await resolveRecentReleaseDates(titles).filter { CatalogReleasePolicy.canPromote($0) }
    }

    struct Video: Decodable {
        let key: String; let site: String; let type: String
        let official: Bool?; let iso_639_1: String?; let iso_3166_1: String?; let published_at: String?
    }
    private struct Videos: Decodable { let results: [Video] }

    /// YouTube keys of the title's videos in the profile language only (no
    /// fallback to another language), best first: exact locale, then
    /// Trailer > Teaser > other, official first, newest first.
    /// `englishFallback` also accepts English videos, ranked after the profile language
    /// (shelf cards: many titles have no localized trailer at all).
    func trailerKeys(_ title: Title, englishFallback: Bool = false) async -> [String] {
        let parts = language.tmdbCode.lowercased().split(separator: "-").map(String.init)
        let base = parts.first ?? "en", region = parts.count > 1 ? parts[1] : nil
        let languages = englishFallback && base != "en" ? [base, "en"] : [base]
        let list = try? await get(Videos.self, path: "\(title.kind.rawValue)/\(title.tmdbID)/videos", query: [
            .init(name: "include_video_language", value: languages.joined(separator: ","))
        ])
        func rank(_ v: Video) -> (Int, Int, Int, Int) {
            (v.iso_639_1?.lowercased() == base ? 0 : 1,
             v.iso_3166_1?.lowercased() == region ? 0 : 1,
             v.type == "Trailer" ? 0 : v.type == "Teaser" ? 1 : 2,
             v.official == false ? 1 : 0)
        }
        var seen = Set<String>()
        return (list?.results ?? [])
            .filter { $0.site == "YouTube" && languages.contains($0.iso_639_1?.lowercased() ?? "") &&
                      ["Trailer", "Teaser"].contains($0.type) }
            .sorted { rank($0) != rank($1) ? rank($0) < rank($1) : ($0.published_at ?? "") > ($1.published_at ?? "") }
            .map(\.key)
            .filter { seen.insert($0).inserted }
    }

    struct ShelfPage {
        let titles: [Title]
        let hasMore: Bool
    }

    func shelfPage(_ source: String, page: Int) async throws -> ShelfPage {
        let parts = source.split(separator: "?", maxSplits: 1)
        let path = String(parts[0])
        var query = [URLQueryItem(name: "page", value: String(page))]
        if parts.count == 2, let components = URLComponents(string: "https://example.com/?" + parts[1]) {
            query += components.queryItems ?? []
        }
        let ttl = CatalogRefreshPolicy.interval(source)
        if path == "discover/tv", query.contains(where: { $0.name == "with_networks" }) {
            return try await networkPage(query: query, ttl: ttl)
        }
        if path.hasPrefix("discover/") {
            let today = ISO8601DateFormatter().string(from: .now).prefix(10)
            let dateKey = path == "discover/movie" ? "primary_release_date.lte" : "first_air_date.lte"
            query += [.init(name: "sort_by", value: "popularity.desc"), .init(name: "vote_count.gte", value: "50"),
                      .init(name: dateKey, value: String(today))]
        }
        let kind: TitleKind? = path.contains("/movie") || path.hasPrefix("movie/") ? .movie :
            path.contains("/tv") || path.hasPrefix("tv/") ? .tv : nil
        let result = try await get(TMDBPage.self, path: path, query: query, ttl: ttl)
        let titles = result.results.compactMap { $0.asTitle(kind: kind, language: language) }
        let filtered: [Title]
        switch path {
        case "movie/upcoming":
            filtered = titles.filter { CatalogReleasePolicy.isFuture($0) }
        case "movie/now_playing":
            filtered = await resolveRecentReleaseDates(titles).filter { CatalogReleasePolicy.isUnconfirmedRecentMovie($0) }
        default:
            filtered = await promoted(titles)
        }
        return ShelfPage(titles: filtered, hasMore: !result.results.isEmpty && page < 500)
    }

    /// Network shelves combine genuine recent series premieres and popular
    /// series. The recent lane is not gated by accumulated audience votes.
    private func networkPage(query: [URLQueryItem], ttl: TimeInterval) async throws -> ShelfPage {
        let today = String(ISO8601DateFormatter().string(from: .now).prefix(10))
        let since = String(ISO8601DateFormatter().string(from: Date().addingTimeInterval(-120 * 86_400)).prefix(10))
        let base = query.filter { !["sort_by", "vote_count.gte", "first_air_date.lte", "first_air_date.gte"].contains($0.name) }
            + [URLQueryItem(name: "first_air_date.lte", value: today)]
        let popularQuery = base + [.init(name: "sort_by", value: "popularity.desc"), .init(name: "vote_count.gte", value: "50")]
        let newestQuery = base + [.init(name: "sort_by", value: "first_air_date.desc"), .init(name: "first_air_date.gte", value: since)]
        async let newest = get(TMDBPage.self, path: "discover/tv", query: newestQuery, ttl: ttl)
        async let popular = get(TMDBPage.self, path: "discover/tv", query: popularQuery, ttl: ttl)
        let (recentPage, popularPage) = try await (newest, popular)
        let recentTitles = recentPage.results.compactMap { $0.asTitle(kind: .tv, language: language) }.filter { CatalogReleasePolicy.canPromote($0) }
        let popularTitles = popularPage.results.compactMap { $0.asTitle(kind: .tv, language: language) }.filter { CatalogReleasePolicy.canPromote($0) }
        return ShelfPage(titles: CatalogRefreshPolicy.interleave(recentTitles, popularTitles),
                         hasMore: !recentPage.results.isEmpty || !popularPage.results.isEmpty)
    }

    func shelf(_ source: String, page: Int) async throws -> [Title] {
        try await shelfPage(source, page: page).titles
    }

    func catalog(_ source: HeroSource) async throws -> [Title] {
        var path: String
        var kind: TitleKind = .tv
        var query: [URLQueryItem] = []
        switch source {
        case .trendingWeek: return try await promoted(trending(.all, .week))
        case .trendingToday: return try await promoted(trending(.all, .day))
        case .popularMovies: path = "movie/popular"; kind = .movie
        case .popularSeries: path = "tv/popular"
        case .nowPlaying: path = "movie/now_playing"; kind = .movie
        case .topRated: path = "movie/top_rated"; kind = .movie
        case .newSeries:
            path = "discover/tv"
            let date = DateFormatter()
            date.locale = Locale(identifier: "en_US_POSIX")
            date.dateFormat = "yyyy-MM-dd"
            query = [.init(name: "sort_by", value: "first_air_date.desc"), .init(name: "first_air_date.lte", value: date.string(from: .now))]
        case .netflix, .hbo, .appleTV, .disney, .prime:
            path = "discover/tv"
            let networks: [HeroSource: String] = [.netflix:"213", .hbo:"49", .appleTV:"2552", .disney:"2739", .prime:"1024"]
            return try await networkPage(query: [.init(name: "with_networks", value: networks[source])], ttl: 10_800).titles
        }
        let page = try await get(TMDBPage.self, path: path, query: query, ttl: source == .topRated ? 86_400 : 10_800)
        return await promoted(page.results.compactMap { $0.asTitle(kind: kind, language: language) })
    }
}

extension TMDBClient {
    func fullDetails(_ title: Title) async throws -> TitleDetails {
        let append = title.kind == .movie ? "credits,videos,recommendations,similar,images,external_ids,release_dates" : "aggregate_credits,videos,recommendations,similar,images,external_ids,content_ratings"
        let record = try await get(TMDBFullRecord.self, path: "\(title.kind.rawValue)/\(title.tmdbID)", query: [
            .init(name: "append_to_response", value: append),
            .init(name: "include_image_language", value: language.rawValue + ",en,null"),
            .init(name: "include_video_language", value: language.rawValue == "en" ? "en" : language.rawValue + ",en")
        ])
        var result = record.details(for: title, language: language)
        result.title.ratings = await MDBListClient().ratings(imdbID: result.title.imdbID, kind: title.kind)
        return result
    }

    func season(_ tvID: Int, _ number: Int) async throws -> [TitleDetails.Episode] {
        let response = try await get(TMDBSeasonRecord.self, path: "tv/\(tvID)/season/\(number)")
        return response.episodes.map(\.domain)
    }
}

extension TMDBClient {
    func searchMulti(_ query: String, page: Int = 1) async throws -> TMDBSearchPage {
        try await searchPage("multi", query: query, year: nil, page: page)
    }

    func searchMovies(_ query: String, year: Int? = nil, page: Int = 1) async throws -> TMDBSearchPage {
        try await searchPage("movie", query: query, year: year, page: page)
    }

    func searchShows(_ query: String, year: Int? = nil, page: Int = 1) async throws -> TMDBSearchPage {
        try await searchPage("tv", query: query, year: year, page: page)
    }

    private func searchPage(_ kind: String, query: String, year: Int?, page: Int) async throws -> TMDBSearchPage {
        var parameters: [URLQueryItem] = [
            .init(name: "query", value: query),
            .init(name: "page", value: String(page)),
            .init(name: "include_adult", value: "false")
        ]
        if let year {
            parameters.append(.init(name: kind == "tv" ? "first_air_date_year" : "year", value: String(year)))
        }
        let result = try await get(TMDBSearchPage.self, path: "search/" + kind, query: parameters, ttl: 0)
        try Task.checkCancellation()
        return result
    }
}
