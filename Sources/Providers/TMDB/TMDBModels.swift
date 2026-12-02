import Foundation

struct TMDBPage: Decodable { let results: [TMDBRecord] }
struct TMDBImage: Decodable {
    let file_path: String
    let iso_639_1: String?
    let vote_average: Double
    let width: Int
    let aspect_ratio: Double?
}
struct TMDBRecord: Decodable {
    struct Genre: Decodable { let name: String }
    struct Images: Decodable { let logos: [TMDBImage]? }
    struct ExternalIDs: Decodable { let imdb_id: String? }
    struct ReleaseDates: Decodable {
        struct Country: Decodable {
            struct Release: Decodable { let certification: String; let type: Int?; let release_date: String? }
            let iso_3166_1: String
            let release_dates: [Release]
        }
        let results: [Country]
        var earliestHomeRelease: Date? {
            results.flatMap(\.release_dates)
                .filter { [4, 5, 6].contains($0.type ?? 0) }
                .compactMap { $0.release_date.flatMap { TMDBRecord.day.date(from: String($0.prefix(10))) } }
                .min()
        }
    }
    struct ContentRatings: Decodable {
        struct Country: Decodable { let iso_3166_1: String; let rating: String }
        let results: [Country]
    }

    let id: Int
    let media_type: String?
    let title: String?
    let name: String?
    let original_title: String?
    let original_name: String?
    let overview: String?
    let release_date: String?
    let first_air_date: String?
    let backdrop_path: String?
    let poster_path: String?
    let vote_average: Double?
    let genres: [Genre]?
    let runtime: Int?
    let number_of_seasons: Int?
    let images: Images?
    let external_ids: ExternalIDs?
    let imdb_id: String?
    let release_dates: ReleaseDates?
    let content_ratings: ContentRatings?
    let production_countries: [TMDBFullRecord.Named]?

    func certification(country: String) -> String? {
        for region in [country, "US"] {
            if let entries = release_dates?.results.first(where: { $0.iso_3166_1 == region })?.release_dates,
               let rating = entries.sorted(by: { ($0.type == 3 ? 0 : 1) < ($1.type == 3 ? 0 : 1) })
                .map(\.certification).first(where: { !$0.isEmpty }) { return rating }
            if let rating = content_ratings?.results.first(where: { $0.iso_3166_1 == region && !$0.rating.isEmpty })?.rating { return rating }
        }
        return nil
    }

    func asTitle(kind explicit: TitleKind? = nil, language: AppLanguage) -> Title? {
        guard let kind = explicit ?? media_type.flatMap(TitleKind.init(rawValue:)),
              let titleName = title ?? name, !titleName.isEmpty else { return nil }
        let country = language.tmdbCode.split(separator: "-").last.map(String.init) ?? "US"
        var result = Title(tmdbID: id, kind: kind, name: titleName, originalName: original_title ?? original_name ?? titleName, overview: overview ?? "",
                     year: (release_date ?? first_air_date).flatMap { Int($0.prefix(4)) },
                     genres: genres?.map(\.name) ?? [], runtime: runtime, seasons: number_of_seasons,
                     certification: certification(country: country),
                     backdropURL: Self.image(backdrop_path, size: "original"),
                     posterURL: Self.image(poster_path, size: "w500"),
                     logoURL: Self.image(TitleLogo.choose(images?.logos ?? [], language: language.rawValue)?.file_path, size: "w500"),
                     imdbID: external_ids?.imdb_id ?? imdb_id, voteAverage: vote_average ?? 0)
        result.logoMetadataResolved = images != nil
        result.logoAspect = TitleLogo.choose(images?.logos ?? [], language: language.rawValue)?.aspect_ratio
        result.releaseDate = (release_date ?? first_air_date).flatMap { Self.day.date(from: $0) }
        result.homeReleaseDate = release_dates?.earliestHomeRelease
        result.homeReleaseChecked = release_dates != nil
        result.countries = (production_countries ?? []).prefix(2).map { c in
            c.iso_3166_1.flatMap { language.locale.localizedString(forRegionCode: $0) } ?? c.name
        }
        return result
    }

    private static let day: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    static func image(_ path: String?, size: String) -> URL? {
        guard let path, !path.isEmpty else { return nil }
        return URL(string: "https://image.tmdb.org/t/p/" + size + path)
    }
}

struct TMDBFullRecord: Decodable {
    struct Named: Decodable { let name: String; let english_name: String?; var iso_3166_1: String? = nil }
    struct Person: Decodable {
        struct Role: Decodable { let character: String?; let job: String? }
        let id: Int
        let name: String
        let profile_path: String?
        let character: String?
        let job: String?
        let roles: [Role]?
        let jobs: [Role]?
    }
    struct Credits: Decodable { let cast: [Person]?; let crew: [Person]? }
    struct VideoList: Decodable {
        struct Video: Decodable { let key: String; let name: String; let site: String; let type: String }
        let results: [Video]
    }
    struct Season: Decodable {
        let season_number: Int
        let name: String
        let episode_count: Int
        let poster_path: String?
        let air_date: String?
    }
    let record: TMDBRecord
    let credits: Credits?
    let aggregate_credits: Credits?
    let created_by: [Person]?
    let videos: VideoList?
    let recommendations: TMDBPage?
    let similar: TMDBPage?
    let production_countries: [TMDBFullRecord.Named]?
    let production_companies: [Named]?
    let networks: [Named]?
    let original_language: String?
    let spoken_languages: [Named]?
    let status: String?
    let budget: Int?
    let revenue: Int?
    let seasons: [Season]?
    let number_of_episodes: Int?
    let last_air_date: String?
    let next_episode_to_air: TMDBEpisode?
    let vote_count: Int?
    enum CodingKeys: String, CodingKey {
        case credits, aggregate_credits, created_by, videos, recommendations, similar, production_countries,
             production_companies, networks, original_language, spoken_languages, status, budget, revenue,
             seasons, number_of_episodes, last_air_date, next_episode_to_air, vote_count
    }
    init(from decoder: Decoder) throws {
        record = try TMDBRecord(from: decoder)
        let c = try decoder.container(keyedBy: CodingKeys.self)
        credits = try c.decodeIfPresent(Credits.self, forKey: .credits)
        aggregate_credits = try c.decodeIfPresent(Credits.self, forKey: .aggregate_credits)
        created_by = try c.decodeIfPresent([Person].self, forKey: .created_by)
        videos = try c.decodeIfPresent(VideoList.self, forKey: .videos)
        recommendations = try c.decodeIfPresent(TMDBPage.self, forKey: .recommendations)
        similar = try c.decodeIfPresent(TMDBPage.self, forKey: .similar)
        production_countries = try c.decodeIfPresent([Named].self, forKey: .production_countries)
        production_companies = try c.decodeIfPresent([Named].self, forKey: .production_companies)
        networks = try c.decodeIfPresent([Named].self, forKey: .networks)
        original_language = try c.decodeIfPresent(String.self, forKey: .original_language)
        spoken_languages = try c.decodeIfPresent([Named].self, forKey: .spoken_languages)
        status = try c.decodeIfPresent(String.self, forKey: .status)
        budget = try c.decodeIfPresent(Int.self, forKey: .budget)
        revenue = try c.decodeIfPresent(Int.self, forKey: .revenue)
        seasons = try c.decodeIfPresent([Season].self, forKey: .seasons)
        number_of_episodes = try c.decodeIfPresent(Int.self, forKey: .number_of_episodes)
        last_air_date = try c.decodeIfPresent(String.self, forKey: .last_air_date)
        next_episode_to_air = try c.decodeIfPresent(TMDBEpisode.self, forKey: .next_episode_to_air)
        vote_count = try c.decodeIfPresent(Int.self, forKey: .vote_count)
    }
    func details(for original: Title, language: AppLanguage) -> TitleDetails {
        var title = record.asTitle(kind: original.kind, language: language) ?? original
        title.trailerURL = original.trailerURL
        title.ratings = original.ratings
        if !title.logoMetadataResolved {
            title.logoURL = original.logoURL
            title.logoAspect = original.logoAspect
            title.logoMetadataResolved = original.logoMetadataResolved
        }
        if !title.homeReleaseChecked {
            title.homeReleaseDate = original.homeReleaseDate
            title.homeReleaseChecked = original.homeReleaseChecked
        }
        if original.backdropURL?.isFileURL == true { title.backdropURL = original.backdropURL; title.posterURL = original.posterURL }
        var result = TitleDetails(title: title)
        let credit = credits ?? aggregate_credits
        func person(_ p: Person, role: String) -> TitleDetails.Person {
            .init(id: "\(p.id):\(role)", name: p.name, role: role, photo: TMDBRecord.image(p.profile_path, size: "w185"))
        }
        result.cast = (credit?.cast ?? []).prefix(20).map { person($0, role: $0.character ?? $0.roles?.compactMap(\.character).joined(separator: ", ") ?? "") }
        let jobs = ["Director", "Writer", "Screenplay", "Original Music Composer", "Creator"]
        result.crew = (created_by ?? []).map { person($0, role: "Creator") }
        for job in jobs {
            result.crew += (credit?.crew ?? []).filter { $0.job == job || ($0.jobs ?? []).contains { $0.job == job } }.map { person($0, role: job) }
        }
        var seen = Set<String>()
        result.crew = result.crew.filter { seen.insert($0.id).inserted }
        seen.removeAll()
        result.videos = (videos?.results ?? []).filter { $0.site == "YouTube" && ["Trailer", "Teaser"].contains($0.type) && seen.insert($0.key).inserted }.map {
            .init(id: $0.key, name: $0.name, thumbnail: URL(string: "https://i.ytimg.com/vi/\($0.key)/hq720.jpg"), url: nil)
        }
        seen = [original.id]
        result.related = (recommendations?.results ?? []).compactMap { $0.asTitle(kind: $0.media_type.flatMap(TitleKind.init(rawValue:)) ?? original.kind, language: language) }.filter { seen.insert($0.id).inserted }
        if result.related.count < 6 {
            result.related += (similar?.results ?? []).compactMap { $0.asTitle(kind: $0.media_type.flatMap(TitleKind.init(rawValue:)) ?? original.kind, language: language) }.filter { seen.insert($0.id).inserted }
        }
        // Country names in the profile language (TMDB gives English names only).
        result.countries = production_countries?.map { c in c.iso_3166_1.flatMap { language.locale.localizedString(forRegionCode: $0) } ?? c.name } ?? []
        result.studios = production_companies?.map(\.name) ?? []
        result.networks = networks?.map(\.name) ?? []
        result.originalLanguage = original_language
        result.spokenLanguages = spoken_languages?.map { $0.name.isEmpty ? ($0.english_name ?? "") : $0.name } ?? []
        result.status = status
        result.budget = budget
        result.revenue = revenue
        result.seasons = (seasons ?? []).filter { $0.season_number > 0 }.map { .init(number: $0.season_number, name: $0.name, count: $0.episode_count, poster: TMDBRecord.image($0.poster_path, size: "w500"), year: $0.air_date.flatMap { Int($0.prefix(4)) }) }
        result.episodesCount = number_of_episodes
        result.lastAirDate = last_air_date
        result.nextEpisode = next_episode_to_air?.domain
        result.voteCount = vote_count
        return result
    }
}
struct TMDBEpisode: Decodable {
    let episode_number: Int
    let name: String?
    let overview: String?
    let still_path: String?
    let runtime: Int?
    let air_date: String?
    var domain: TitleDetails.Episode {
        .init(number: episode_number, name: name ?? "", overview: overview ?? "", still: TMDBRecord.image(still_path, size: "w780"), runtime: runtime, airDate: air_date)
    }
}
struct TMDBSeasonRecord: Decodable { let episodes: [TMDBEpisode] }

struct TMDBSearchPage: Decodable {
    let results: [TMDBSearchRecord]
    let total_pages: Int
}

struct TMDBSearchRecord: Decodable {
    let record: TMDBRecord
    let voteCount: Int

    private enum CodingKeys: String, CodingKey { case vote_count }
    init(from decoder: Decoder) throws {
        record = try TMDBRecord(from: decoder)
        voteCount = try decoder.container(keyedBy: CodingKeys.self).decodeIfPresent(Int.self, forKey: .vote_count) ?? 0
    }
}
