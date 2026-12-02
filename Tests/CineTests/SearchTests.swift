import XCTest
@testable import CineShowcase

final class SearchTests: XCTestCase {
    func testQueryParsing() {
        XCTAssertEqual(SearchQuery.parse("  дюна 1984  "), .init(text: "дюна", year: 1984))
        XCTAssertEqual(SearchQuery.parse("dune 2021"), .init(text: "dune", year: 2021))
        XCTAssertEqual(SearchQuery.parse(" Dune   "), .init(text: "Dune", year: nil))
        XCTAssertEqual(SearchQuery.parse("dune 1899"), .init(text: "dune 1899", year: nil))
        XCTAssertEqual(SearchQuery.parse("dune 9999"), .init(text: "dune 9999", year: nil))
        XCTAssertEqual(SearchQuery.parse("2021"), .init(text: "2021", year: nil))
        XCTAssertEqual(SearchQuery.parse(" \n "), .init(text: "", year: nil))
    }

    func testRecentSearches() {
        let suite = "cine.c11.test." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = RecentSearches(profileID: UUID(), defaults: defaults)
        let second = RecentSearches(profileID: UUID(), defaults: defaults)
        first.save("Dúne")
        first.save("Alien")
        first.save(" DUNE ")
        XCTAssertEqual(first.items, ["DUNE", "Alien"])
        for i in 1...14 { first.save("Query \(i)") }
        XCTAssertEqual(first.items.count, 12)
        XCTAssertEqual(first.items.first, "Query 14")
        XCTAssertEqual(first.items.last, "Query 3")
        XCTAssertTrue(second.items.isEmpty)
        second.save("Dune")
        first.remove("query 14")
        XCTAssertEqual(first.items.first, "Query 13")
        first.clear()
        XCTAssertTrue(first.items.isEmpty)
        XCTAssertEqual(second.items, ["Dune"])
    }

    private func fixture(_ name: String) throws -> Data {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: name, withExtension: "json", subdirectory: "Fixtures"))
        return try Data(contentsOf: url)
    }

    func testGroupingAndBestMatch() throws {
        let page = try JSONDecoder().decode(TMDBSearchPage.self, from: fixture("c11-search"))
        let reordered = [page.results[4], page.results[3], page.results[0], page.results[1], page.results[2]]
        let titles = SearchResults.titles(reordered, kind: nil, language: .en)
        XCTAssertEqual(titles.map(\.tmdbID), [438631, 841, 202879, 99])
        XCTAssertEqual(SearchResults.bestMatch(reordered, language: .en, year: nil)?.tmdbID, 438631)
        XCTAssertEqual(SearchResults.bestMatch(reordered, language: .en, year: 1984)?.tmdbID, 841)
        XCTAssertNil(SearchResults.bestMatch(reordered, language: .en, year: 1900))
    }

    private var dune: Title {
        Title(tmdbID: 438631, kind: .movie, name: "Dune", overview: "", year: 2021, voteAverage: 8)
    }

    func testJellyfinMatching() throws {
        XCTAssertTrue(AvailabilityService.matchesJellyfin(try fixture("c11-jellyfin-id"), title: dune))
        XCTAssertTrue(AvailabilityService.matchesJellyfin(try fixture("c11-jellyfin-name"), title: dune))
        let wrong = Title(tmdbID: 1, kind: .movie, name: "Dune", overview: "", year: 1984, voteAverage: 0)
        XCTAssertFalse(AvailabilityService.matchesJellyfin(try fixture("c11-jellyfin-name"), title: wrong))
    }

    func testPlexMatching() throws {
        XCTAssertTrue(AvailabilityService.matchesPlex(try fixture("c11-plex-id"), title: dune))
        XCTAssertTrue(AvailabilityService.matchesPlex(try fixture("c11-plex-name"), title: dune))
        let wrong = Title(tmdbID: 1, kind: .movie, name: "Dune", overview: "", year: 1984, voteAverage: 0)
        XCTAssertFalse(AvailabilityService.matchesPlex(try fixture("c11-plex-name"), title: wrong))
    }
    func testGlobalMusicSearchScopeAndMerge() {
        XCTAssertEqual(SearchScope.visible, [.all, .movies, .shows, .music])
        let local = MusicCatalogIndex.item(id: "catalog:artist:one", kind: .artist, title: "Michael Giacchino", artist: "")
        let remote = MusicCatalogIndex.item(id: "UC-artist", kind: .artist, title: "Michael Giacchino", artist: "")
        let album = MusicCatalogIndex.item(id: "catalog:album:one", kind: .album, title: "Up", artist: "Michael Giacchino")
        let unrelated = MusicCatalogIndex.item(id: "other", kind: .album, title: "Other", artist: "Other Artist")
        let matches = GlobalMusicSearch.localMatches([unrelated, album, local], query: "michael giacchino")
        XCTAssertEqual(matches, [local, album])
        let merged = GlobalMusicSearch.merge(local: matches, remote: [remote], library: .init())
        XCTAssertEqual(merged, [remote, album])
        XCTAssertFalse(SearchResults(music: merged).isEmpty)
        var hidden = MusicLocalLibrary()
        hidden.excludedArtists = ["michael giacchino"]
        XCTAssertTrue(GlobalMusicSearch.merge(local: matches, remote: [remote], library: hidden).isEmpty)
    }

    @MainActor func testMusicQueryPreservesYear() {
        let model = SearchModel()
        model.query = "Album 2024"
        model.scope = .music
        XCTAssertEqual(model.key(.en).musicText, "Album 2024")
    }

    func testGlobalMusicGiacchinoOnline() async throws {
        let (items, unavailable) = await GlobalMusicSearch.online("Michael Giacchino", language: .en)
        XCTAssertFalse(unavailable, "YouTube Music search must respond")
        XCTAssertTrue(items.contains { $0.kind == .artist && MusicCatalogMatch.normalize($0.title) == "michael giacchino" })
        XCTAssertTrue(items.contains { $0.kind == .album || $0.kind == .song })
        print("GLOBAL_MUSIC_SEARCH_GIACCHINO artists=\(items.filter { $0.kind == .artist }.count) albums=\(items.filter { $0.kind == .album || $0.kind == .single }.count) songs=\(items.filter { $0.kind == .song }.count)")
    }

}
