import Foundation
import Observation
import SwiftUI

enum SearchScope: String, Hashable, CaseIterable {
    case all, movies, shows, music
    static var visible: [Self] { [.all, .movies, .shows, .music] }
    var title: String {
        switch self {
        case .all: L("All")
        case .movies: L("Movies")
        case .shows: L("TV Shows")
        case .music: L("Music")
        }
    }
}

@Observable @MainActor final class SearchModel {
    /// A title page is open over search (hides the navigation capsule, like Home).
    var detailOpen = false
    struct Key: Hashable {
        let query: SearchQuery
        let scope: SearchScope
        let language: AppLanguage
        let musicText: String
    }

    var query = ""
    var scope: SearchScope = .all
    var results = SearchResults()
    var trends: [Title] = []
    var recent: [String] = []
    var loading = false
    var paging = false
    var failed = false
    var trendFailed = false
    var retry = 0
    var position = ScrollPosition()
    var rowPositions: [String: ScrollPosition] = [:]
    var lastFocus: String?
    var displayed: Key?
    @ObservationIgnored private var cache: [Key: SearchResults] = [:]
    @ObservationIgnored private var order: [Key] = []
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var cacheProfile: UUID?
    @ObservationIgnored private var catalogueRevision: UUID?
    @ObservationIgnored private var musicSourceRevision = ""
    @ObservationIgnored private var musicIndex: MusicUnifiedIndex?
    @ObservationIgnored private var musicEntries: [GlobalMusicSearch.Entry] = []
    @ObservationIgnored let availability = AvailabilityService()

    var trimmed: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    func key(_ language: AppLanguage) -> Key {
        .init(query: .parse(query), scope: scope, language: language, musicText: trimmed)
    }

    func remember(_ profileID: UUID) {
        let recents = RecentSearches(profileID: profileID)
        recents.save(trimmed)
        recent = recents.items
    }
    func refreshRecents(_ profileID: UUID) {
        recent = RecentSearches(profileID: profileID).items
    }

    private func store(_ result: SearchResults, for key: Key) {
        order.removeAll { $0 == key }
        order.append(key)
        cache[key] = result
        if order.count > 20 { cache.removeValue(forKey: order.removeFirst()) }
    }
    private func show(_ result: SearchResults, for key: Key) {
        if displayed != key {
            position = ScrollPosition()
            rowPositions = [:]
            lastFocus = nil
        }
        results = result
        displayed = key
    }

    func search(_ key: Key, fixtures: Bool, profileID: UUID) async {
        let catalog = MusicCatalogStore.shared(profileID)
        if key.scope == .music || key.scope == .all { await catalog.waitForInitialLoad() }
        guard !Task.isCancelled else { return }
        if cacheProfile != profileID || catalogueRevision != catalog.revision {
            cache.removeAll(); order.removeAll()
            cacheProfile = profileID; catalogueRevision = catalog.revision
        }
        let sources = "\(profileID):\(catalog.revision):\(UserDefaults.standard.integer(forKey: ServerCredentials.revisionKey)):\(UserDefaults.standard.integer(forKey: YouTubeAccount.revisionKey(profileID))):\(UserDefaults.standard.integer(forKey: BrowserMusicSnapshot.revisionKey(profileID))):\(UserDefaults.standard.integer(forKey: MusicProfileFiles.revisionKey(MusicLocalLibrary.key(profileID))))"
        if musicSourceRevision != sources {
            musicIndex = nil
            musicEntries = []
            musicSourceRevision = sources
            cache.removeAll(); order.removeAll()
        }
        let request = UUID()
        generation = request
        loading = false
        paging = false
        failed = false
        guard !key.query.text.isEmpty else {
            if displayed != nil || !results.isEmpty {
                results = SearchResults()
                displayed = nil
                position = ScrollPosition()
                rowPositions = [:]
            }
            return
        }
        if let hit = cache[key], !hit.musicUnavailable {
            store(hit, for: key)
            show(hit, for: key)
        } else {
            loading = true
            defer { if generation == request { loading = false } }
            do {
                try await Task.sleep(for: .milliseconds(350))
                var value: SearchResults
                if !fixtures, key.scope == .all || key.scope == .music {
                    let library = MusicLocalLibrary.forProfile(profileID)
                    async let network = GlobalMusicSearch.online(key.musicText, language: key.language)
                    async let film = try? fetch(key, page: 1, fixtures: false)
                    if musicIndex == nil {
                        let imported = catalog.index
                        let disk = await MusicServerLibrary.load()
                        let preparation = Task.detached(priority: .userInitiated) {
                            let browser = BrowserMusicSnapshot.read(profileID)?.payload
                            let revision = UserDefaults.standard.integer(forKey: YouTubeAccount.revisionKey(profileID))
                            let account = MusicAccountSnapshot.read(profileID: profileID, revision: revision)
                            let saved = (browser?.albums ?? []) + (browser?.playlists ?? [])
                                + (account?.library.flatMap(\.items) ?? [])
                            let index = MusicUnifiedIndex(catalog: imported, local: library, account: saved,
                                accountLikes: (browser?.likes ?? []) + (account?.likes ?? []),
                                accountTracks: browser?.playlistTracks ?? [:], disk: disk,
                                verifiedPlaylists: MusicShelfStore.verifiedPlaylistIDs(profileID, revision: revision))
                            return (index, (index.albums + index.artists + index.songs + index.playlists).map(GlobalMusicSearch.Entry.init))
                        }
                        let (index, entries) = await preparation.value
                        try Task.checkCancellation()
                        guard generation == request else { return }
                        musicIndex = index
                        musicEntries = entries
                    }
                    let entries = musicEntries
                    let matches = await Task.detached(priority: .userInitiated) {
                        GlobalMusicSearch.localMatches(entries, query: key.musicText)
                    }.value
                    let movies = await film
                    try Task.checkCancellation()
                    guard generation == request, self.key(key.language) == key else { return }
                    var initial = movies ?? SearchResults()
                    initial.music = GlobalMusicSearch.merge(local: matches, remote: [], library: library, query: key.musicText)
                    if !initial.isEmpty { show(initial, for: key) }
                    let (remote, unavailable) = await network
                    value = movies ?? SearchResults()
                    value.music = GlobalMusicSearch.merge(local: matches, remote: remote, library: library, query: key.musicText)
                    value.musicUnavailable = unavailable
                    if unavailable && value.isEmpty && (key.scope == .music || movies == nil) { throw MusicError.network }
                } else {
                    value = try await fetch(key, page: 1, fixtures: fixtures)
                }
                try Task.checkCancellation()
                guard generation == request, self.key(key.language) == key else { return }
                store(value, for: key)
                show(value, for: key)
            } catch {
                guard !Task.isCancelled, generation == request else { return }
                failed = true
                return
            }
        }
        guard !results.isEmpty else { return }
        do {
            try await Task.sleep(for: .seconds(2))
            try Task.checkCancellation()
            if generation == request, self.key(key.language) == key { remember(profileID) }
        } catch { }
    }

    func musicCollection(_ item: MusicItem) -> MusicCollectionPage? { musicIndex?.page(item) }
    func artistAlbums(_ item: MusicItem) -> [MusicItem] { musicIndex?.artistAlbums[item.id] ?? [] }
    func artistTracks(_ item: MusicItem) -> [MusicItem] { musicIndex?.collections[item.id] ?? [] }

    func loadTrends(language: AppLanguage, fixtures: Bool) async {
        trendFailed = false
        do {
            let client = TMDBClient(language: language)
            let titles = fixtures ? HomeFixtures.titles(language: language) : try await client.trending(.all, .day)
            try Task.checkCancellation()
            trends = Array(titles.filter { $0.posterURL != nil }.prefix(20))
        } catch { if !Task.isCancelled { trendFailed = true } }
    }

    func more(_ key: Key, fixtures: Bool) async {
        guard !loading, !paging, results.hasMore, displayed == key, key == self.key(key.language),
              key.scope == .movies || key.scope == .shows else { return }
        let request = generation
        paging = true
        defer { if generation == request { paging = false } }
        do {
            let next = try await fetch(key, page: results.page + 1, fixtures: fixtures)
            try Task.checkCancellation()
            guard generation == request, displayed == key, key == self.key(key.language) else { return }
            var ids = Set((results.movies + results.shows).map(\.id))
            results.movies += next.movies.filter { ids.insert($0.id).inserted }
            results.shows += next.shows.filter { ids.insert($0.id).inserted }
            results.page = next.page
            results.hasMore = next.hasMore
            store(results, for: key)
        } catch { }
    }

    private nonisolated func fetch(_ key: Key, page: Int, fixtures: Bool) async throws -> SearchResults {
        let client = TMDBClient(language: key.language)
        let query = key.query
        if fixtures {
            return try SearchFixtures.results(key)
        }
        switch key.scope {
        case .all:
            async let multi = client.searchMulti(query.text)
            async let movies = client.searchMovies(query.text, year: query.year)
            async let shows = client.searchShows(query.text, year: query.year)
            let (m, f, s) = try await (multi, movies, shows)
            return .init(best: SearchResults.bestMatch(m.results, language: key.language, year: query.year),
                         movies: SearchResults.titles(f.results, kind: .movie, language: key.language),
                         shows: SearchResults.titles(s.results, kind: .tv, language: key.language))
        case .movies:
            let value = try await client.searchMovies(query.text, year: query.year, page: page)
            return .init(movies: SearchResults.titles(value.results, kind: .movie, language: key.language),
                         page: page, hasMore: page < min(value.total_pages, 500))
        case .shows:
            let value = try await client.searchShows(query.text, year: query.year, page: page)
            return .init(shows: SearchResults.titles(value.results, kind: .tv, language: key.language),
                         page: page, hasMore: page < min(value.total_pages, 500))
        case .music: return .init()
        }
    }
}

enum SearchFixtures {
    static func results(_ key: SearchModel.Key) throws -> SearchResults {
        guard let url = Bundle.main.url(forResource: "c11-search", withExtension: "json", subdirectory: "Fixtures") else {
            throw HTTPFailure.invalidResponse
        }
        let value = try JSONDecoder().decode(TMDBSearchPage.self, from: Data(contentsOf: url))
        let rows = value.results.filter { record in
            let name = record.record.title ?? record.record.name ?? ""
            let year = (record.record.release_date ?? record.record.first_air_date).flatMap { Int($0.prefix(4)) }
            return name.localizedCaseInsensitiveContains(key.query.text) && (key.query.year == nil || key.query.year == year)
        }
        func artwork(_ title: Title) -> Title {
            var title = title
            title.posterURL = Bundle.main.url(forResource: "fixture-poster-1", withExtension: "png", subdirectory: "Fixtures")
            title.backdropURL = Bundle.main.url(forResource: "fixture-backdrop-1", withExtension: "png", subdirectory: "Fixtures")
            title.logoMetadataResolved = true
            return title
        }
        if key.scope == .music { return .init() }
        let titles = SearchResults.titles(rows, kind: nil, language: key.language).map(artwork)
        return .init(best: key.scope == .all ? SearchResults.bestMatch(rows, language: key.language, year: key.query.year).map(artwork) : nil,
                     movies: key.scope == .shows ? [] : titles.filter { $0.kind == .movie },
                     shows: key.scope == .movies ? [] : titles.filter { $0.kind == .tv })
    }
}
