import XCTest
@testable import CineShowcase

final class CatalogTests: XCTestCase {
    private func fixture<T: Decodable>(_ name: String, as type: T.Type) throws -> T {
        let bundle = Bundle(for: Self.self)
        let url = try XCTUnwrap(bundle.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"))
        return try JSONDecoder().decode(type, from: Data(contentsOf: url))
    }

    func testCatalogRefreshIntervalsAndFreshNetworkMix() {
        XCTAssertEqual(CatalogRefreshPolicy.interval("trending/all/day"), 3_600)
        XCTAssertEqual(CatalogRefreshPolicy.interval("tv/on_the_air"), 3_600)
        XCTAssertEqual(CatalogRefreshPolicy.interval("discover/tv?with_networks=213"), 10_800)
        XCTAssertEqual(CatalogRefreshPolicy.interval("movie/top_rated"), 86_400)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertFalse(CatalogRefreshPolicy.isDue(last: now - 3599, interval: 3600, now: now))
        XCTAssertTrue(CatalogRefreshPolicy.isDue(last: now - 3600, interval: 3600, now: now))
        XCTAssertTrue(CatalogRefreshPolicy.isDue(last: nil, interval: 3600, now: now))
        let new = Title(tmdbID: 1, kind: .tv, name: "New", originalName: nil, overview: "", year: 2026, voteAverage: 0)
        let popular = Title(tmdbID: 2, kind: .tv, name: "Popular", originalName: nil, overview: "", year: 2025, voteAverage: 8)
        XCTAssertEqual(CatalogRefreshPolicy.interleave([new], [popular, new]).map(\.id), [new.id, popular.id])
    }

    func testLogoFallbackAfterLookupOrImageFailure() {
        var title = Title(tmdbID: 1, kind: .movie, name: "Example", originalName: nil, overview: "", year: 2026, voteAverage: 0)
        XCTAssertEqual(title.logoDisplay(lookupFinished: false, imageFailed: false), .loading)
        XCTAssertEqual(title.logoDisplay(lookupFinished: true, imageFailed: false), .text)
        title.logoMetadataResolved = true
        XCTAssertEqual(title.logoDisplay(lookupFinished: false, imageFailed: false), .text)
        title.logoURL = URL(string: "https://example.com/logo.png")
        XCTAssertEqual(title.logoDisplay(lookupFinished: true, imageFailed: false), .image)
        XCTAssertEqual(title.logoDisplay(lookupFinished: true, imageFailed: true), .text)
    }

    func testLogoTextRequiresConfirmedAbsence() {
        var title = Title(tmdbID: 1, kind: .movie, name: "Example", originalName: nil, overview: "", year: 2026, voteAverage: 0)
        XCTAssertFalse(title.showsTextTitle)
        title.logoMetadataResolved = true
        XCTAssertTrue(title.showsTextTitle)
        title.logoURL = URL(string: "https://example.com/logo.png")
        XCTAssertFalse(title.showsTextTitle)
        title.logoMetadataResolved = false
        XCTAssertFalse(title.showsTextTitle)
    }

    func testHeroLaunchAvoidsPreviousSlideAndPreservesCatalogOrder() throws {
        let profile = UUID()
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "cine.hero.launch.tests"))
        defer { defaults.removeObject(forKey: HeroLaunchSelection.key(profile)) }
        var a = Title(tmdbID: 1, kind: .movie, name: "First", originalName: nil, overview: "", year: 2026, voteAverage: 0)
        var b = Title(tmdbID: 2, kind: .movie, name: "Second", originalName: nil, overview: "", year: 2026, voteAverage: 0)
        let c = Title(tmdbID: 3, kind: .tv, name: "Third", originalName: nil, overview: "", year: 2026, voteAverage: 0)
        a.trailerURL = URL(string: "https://example.com/a.mp4")
        b.trailerURL = URL(string: "https://example.com/b.mp4")
        let slides = [a, b, c]
        XCTAssertEqual(HeroLaunchSelection.candidates(slides, previous: a.id).map(\.id), [b.id])
        XCTAssertEqual(HeroLaunchSelection.candidates([a, c], previous: a.id).map(\.id), [c.id])
        XCTAssertNil(HeroLaunchSelection.choose([], profileID: profile, defaults: defaults))
        defaults.set(a.id, forKey: HeroLaunchSelection.key(profile))
        XCTAssertEqual(HeroLaunchSelection.choose(slides, profileID: profile, defaults: defaults), b.id)
        XCTAssertEqual(HeroLaunchSelection.choose(slides, profileID: profile, defaults: defaults), a.id)
        XCTAssertEqual(HeroLaunchSelection.choose([a], profileID: profile, defaults: defaults), a.id)
        XCTAssertEqual(slides.map(\.id), [a.id, b.id, c.id])
    }

    func testHomeBackReturnsToHeroBeforeOpeningNavigation() {
        XCTAssertTrue(HomeBackAction.shouldReturnToHero(offset: 18_000, shelfFocused: true))
        XCTAssertTrue(HomeBackAction.shouldReturnToHero(offset: 600, shelfFocused: false))
        XCTAssertTrue(HomeBackAction.shouldReturnToHero(offset: 0, shelfFocused: true))
        XCTAssertFalse(HomeBackAction.shouldReturnToHero(offset: 0, shelfFocused: false))
        XCTAssertFalse(HomeBackAction.shouldReturnToHero(offset: -20, shelfFocused: false))
    }

    func testTrendingExcludesPeopleAndPreservesKind() throws {
        let page = try fixture("trending", as: TMDBPage.self)
        let titles = page.results.compactMap { $0.asTitle(language: .en) }
        XCTAssertEqual(titles.count, 10)
        XCTAssertEqual(titles.first?.id, "movie:1")
        XCTAssertEqual(titles.dropFirst().first?.id, "tv:2")
        XCTAssertTrue(titles.allSatisfy { $0.backdropURL != nil })
        XCTAssertEqual(HeroSource.roundRobin([titles, Array(titles.reversed())]).count, 10)
        XCTAssertEqual(HeroSource.roundRobin([titles, Array(titles.reversed())]).prefix(2).map(\.id), ["movie:1", "tv:10"])
    }

    func testReleasePolicySeparatesFutureAndRecentTheatricalTitles() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let day: TimeInterval = 86_400
        var movie = Title(tmdbID: 1, kind: .movie, name: "Example", originalName: nil, overview: "", year: 2026, voteAverage: 0)
        XCTAssertFalse(CatalogReleasePolicy.canPromote(movie, now: now))
        movie.releaseDate = now.addingTimeInterval(day)
        XCTAssertTrue(CatalogReleasePolicy.isFuture(movie, now: now))
        XCTAssertTrue(CatalogReleasePolicy.blocksPlayback(movie, now: now))
        movie.releaseDate = now.addingTimeInterval(-day)
        XCTAssertFalse(CatalogReleasePolicy.canPromote(movie, now: now))
        XCTAssertTrue(CatalogReleasePolicy.blocksPlayback(movie, now: now))
        movie.homeReleaseDate = now.addingTimeInterval(day)
        XCTAssertFalse(CatalogReleasePolicy.canPromote(movie, now: now))
        movie.homeReleaseDate = now.addingTimeInterval(-day)
        XCTAssertTrue(CatalogReleasePolicy.canPromote(movie, now: now))
        XCTAssertFalse(CatalogReleasePolicy.blocksPlayback(movie, now: now))
        movie.homeReleaseDate = nil
        movie.releaseDate = now.addingTimeInterval(-100 * day)
        XCTAssertTrue(CatalogReleasePolicy.canPromote(movie, now: now))
        var show = Title(tmdbID: 2, kind: .tv, name: "Example", originalName: nil, overview: "", year: 2026, voteAverage: 0)
        show.releaseDate = now.addingTimeInterval(-day)
        XCTAssertTrue(CatalogReleasePolicy.canPromote(show, now: now))
    }

    func testTopShelfSelectionAndLink() throws {
        let profile = UUID()
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "cine.topshelf.tests"))
        defer { defaults.removeObject(forKey: TopShelfCatalog.key(profile)) }
        XCTAssertEqual(TopShelfCatalog.selected(profile, defaults: defaults), [.trendingWeek])
        defaults.set(["popularMovies", "nowPlaying", "popularSeries"], forKey: TopShelfCatalog.key(profile))
        XCTAssertEqual(TopShelfCatalog.selected(profile, defaults: defaults), [.popularMovies, .popularSeries])
        let record = TopShelfSnapshot.Item(kind: "movie", tmdbID: 42, name: "Example", posterURL: URL(string: "https://example.com/poster.jpg")!)
        let snapshot = TopShelfSnapshot(title: "Example", items: [record], configuration: "test")
        XCTAssertEqual(try JSONDecoder().decode(TopShelfSnapshot.self, from: JSONEncoder().encode(snapshot)), snapshot)
        let link = TopShelfLink(try XCTUnwrap(record.link))
        XCTAssertEqual(link?.kind, .movie)
        XCTAssertEqual(link?.tmdbID, 42)
        XCTAssertNil(TopShelfLink(URL(string: "cine-showcase://title/movie/0")!))
    }

    func testAllTenCatalogLocales() throws {
        let expected: [AppLanguage: String] = [
            .en: "en-US", .fr: "fr-FR", .ru: "ru-RU", .es: "es-ES",
            .de: "de-DE", .it: "it-IT", .pt: "pt-PT", .uk: "uk-UA",
            .pl: "pl-PL", .tr: "tr-TR"
        ]
        XCTAssertEqual(Set(AppLanguage.allCases), Set(expected.keys))
        var cacheKeys = Set<String>()
        for language in AppLanguage.allCases {
            let client = TMDBClient(language: language)
            for path in ["trending/all/week", "trending/movie/day", "trending/tv/day", "movie/101", "tv/102", "discover/tv"] {
                let components = client.localizedComponents(path: path)
                XCTAssertEqual(components.queryItems?.first(where: { $0.name == "language" })?.value, expected[language])
                XCTAssertTrue(cacheKeys.insert(try XCTUnwrap(components.string)).inserted)
            }
        }
        XCTAssertEqual(cacheKeys.count, 60)
    }

    func testLogoLanguagePriorityAndWidth() throws {
        let logos = try fixture("logos", as: [TMDBImage].self)
        XCTAssertEqual(TitleLogo.choose(logos, language: "ru")?.file_path, "/ru-wide.png")
        XCTAssertEqual(TitleLogo.choose(logos, language: "fr")?.file_path, "/en.png")
        XCTAssertEqual(TitleLogo.choose(logos.filter { $0.iso_639_1 != "en" }, language: "fr")?.file_path, "/neutral.png")
        XCTAssertNil(TitleLogo.choose([], language: "en"))
    }

    func testCertificationCountryAndFallback() throws {
        let movie = try fixture("movie-details", as: TMDBRecord.self)
        let tv = try fixture("tv-details", as: TMDBRecord.self)
        XCTAssertEqual(movie.certification(country: "FR"), "12")
        XCTAssertEqual(movie.certification(country: "PT"), "PG-13")
        XCTAssertEqual(tv.certification(country: "RU"), "16+")
        XCTAssertEqual(tv.certification(country: "DE"), "TV-14")
    }

    func testHomeShelfSchema() throws {
        let shelves = HomeShelf.all
        XCTAssertEqual(shelves.count, 29)
        XCTAssertEqual(Set(shelves.map(\.id)).count, 29)
        XCTAssertEqual(shelves.first?.source, "trending/all/day")
        XCTAssertEqual(shelves.first?.style, .landscape)
        XCTAssertEqual(shelves.last?.source, "discover/movie?with_original_language=ru")
        for shelf in shelves {
            for language in AppLanguage.allCases {
                Localizer.setLanguage(language)
                XCTAssertFalse(L(shelf.titleKey).isEmpty)
            }
        }
        Localizer.setLanguage(.en)
    }

    func testMDBListEndpoints() {
        XCTAssertEqual(MDBListClient.components(imdbID: "tt1856101", kind: .movie).path, "/imdb/movie/tt1856101")
        XCTAssertEqual(MDBListClient.components(imdbID: "tt0903747", kind: .tv).path, "/imdb/show/tt0903747")
        XCTAssertThrowsError(try JSONDecoder().decode(MDBListResponse.self, from: Data("{}".utf8)))
    }

    func testMDBListRatings() throws {
        let response = try fixture("mdblist", as: MDBListResponse.self)
        XCTAssertEqual(response.titleRatings.imdb, 8.1)
        XCTAssertEqual(response.titleRatings.tomatoes, 94)
        XCTAssertEqual(response.titleRatings.metacritic, 78)
    }

    func testITunesSeriesAndMissingTrailer() throws {
        let seasons = try fixture("itunes-series", as: ITunesSearchResponse.self)
        let episodes = try fixture("itunes-episodes", as: ITunesSearchResponse.self)
        XCTAssertEqual(seasons.season(name: "example show"), 42)
        XCTAssertNil(seasons.season(name: "Unknown series"))
        XCTAssertEqual(episodes.firstEpisode?.absoluteString, "https://example.com/episode1.m4v")
        XCTAssertNil(try JSONDecoder().decode(ITunesSearchResponse.self, from: Data("{\"results\":[]}".utf8)).firstEpisode)
    }

    func testITunesPreviewMatchesYearAndDirectVideo() throws {
        let response = try fixture("itunes", as: ITunesSearchResponse.self)
        XCTAssertEqual(response.preview(year: 2025, name: "Fixture movie")?.absoluteString, "https://example.com/fixture.mp4")
        XCTAssertNil(response.preview(year: 2023, name: "Fixture movie"))
    }
}
