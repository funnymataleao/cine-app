import Foundation

struct SearchQuery: Hashable {
    let text: String
    let year: Int?

    static func parse(_ raw: String, now: Date = .now) -> Self {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let words = trimmed.split(whereSeparator: \.isWhitespace)
        let maxYear = Calendar.current.component(.year, from: now) + 2
        if words.count > 1, let last = words.last, last.count == 4,
           let year = Int(last), (1900...maxYear).contains(year) {
            return .init(text: words.dropLast().joined(separator: " "), year: year)
        }
        return .init(text: trimmed, year: nil)
    }
}

struct RecentSearches {
    let profileID: UUID
    var defaults: UserDefaults = .standard
    private var key: String { "cine.search.recent." + profileID.uuidString }
    var items: [String] { defaults.stringArray(forKey: key) ?? [] }

    private func normalized(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }
    func save(_ query: String) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let unique = items.filter { normalized($0) != normalized(trimmed) }
        defaults.set(Array(([trimmed] + unique).prefix(12)), forKey: key)
    }
    func remove(_ query: String) {
        defaults.set(items.filter { normalized($0) != normalized(query) }, forKey: key)
    }
    func clear() { defaults.removeObject(forKey: key) }
}

struct SearchResults {
    var best: Title?
    var movies: [Title] = []
    var shows: [Title] = []
    var music: [MusicItem] = []
    var musicUnavailable = false
    var page = 1
    var hasMore = false
    var isEmpty: Bool { best == nil && movies.isEmpty && shows.isEmpty && music.isEmpty }

    static func titles(_ records: [TMDBSearchRecord], kind: TitleKind?, language: AppLanguage) -> [Title] {
        let candidates = records.compactMap { row -> (Title, Bool)? in
            guard row.record.media_type != "person",
                  let title = row.record.asTitle(kind: kind, language: language) else { return nil }
            return (title, title.posterURL == nil || row.voteCount < 5)
        }
        var seen = Set<String>()
        return (candidates.filter { !$0.1 } + candidates.filter { $0.1 })
            .map(\.0).filter { seen.insert($0.id).inserted }
    }

    static func bestMatch(_ records: [TMDBSearchRecord], language: AppLanguage, year: Int?) -> Title? {
        records.compactMap { $0.record.asTitle(language: language) }
            .filter { year == nil || $0.year == year }
            .prefix(3).first { $0.posterURL != nil && $0.backdropURL != nil }
    }
}


// Music search must preserve recording titles that end with a year, and use
// the same profile filters as the audio library.
enum GlobalMusicSearch {
    struct Entry {
        let item: MusicItem
        let title: String
        let artist: String
        let text: String

        init(_ item: MusicItem) {
            self.item = item
            title = GlobalMusicSearch.key(item.title)
            artist = GlobalMusicSearch.key(MusicCatalogMatch.artist(item))
            text = [title, artist, GlobalMusicSearch.key(item.album?.title ?? "")].joined(separator: " ")
        }
    }

    private static func key(_ value: String) -> String {
        MusicCatalogMatch.normalize(value.applyingTransform(.toLatin, reverse: false) ?? value)
    }
    static func localMatches(_ items: [MusicItem], query: String, limit: Int = 30) -> [MusicItem] {
        localMatches(items.map(Entry.init), query: query, limit: limit)
    }
    static func localMatches(_ entries: [Entry], query: String, limit: Int = 30) -> [MusicItem] {
        let q = key(query)
        guard !q.isEmpty else { return [] }
        let words = q.split(separator: " ").map(String.init)
        var groups: [MusicItemKind: [(Int, Int, MusicItem)]] = [:]
        for (index, entry) in entries.enumerated() {
            guard words.allSatisfy({ entry.text.contains($0) }) else { continue }
            let score = entry.title == q ? 0 : entry.artist == q ? 1 : entry.title.hasPrefix(q) ? 2 : 3
            groups[entry.item.kind, default: []].append((score, index, entry.item))
        }
        let kinds: [MusicItemKind] = [.artist, .album, .single, .song, .playlist, .video]
        return kinds.flatMap { kind in
            (groups[kind] ?? []).sorted { $0.0 == $1.0 ? $0.1 < $1.1 : $0.0 < $1.0 }.prefix(limit).map(\.2)
        }
    }

    static func merge(local: [MusicItem], remote: [MusicItem], library: MusicLocalLibrary, query: String = "") -> [MusicItem] {
        let remoteArtist = remote.first { $0.kind == .artist && key($0.title) == key(query) }
        let exact = remoteArtist ?? local.first { $0.kind == .artist && key($0.title) == key(query) }
        if let exact {
            let rest = remote + local
            var seen = Set<String>()
            return library.visible([exact] + rest.filter { item in
                guard [.song, .video, .album, .single].contains(item.kind) else { return false }
                if !item.artists.isEmpty {
                    return item.artists.contains {
                        MusicCatalogMatch.sameArtist($0, id: remoteArtist?.id, name: exact.title)
                    }
                }
                return (MusicCatalog.isCatalog(item) || MusicServerLibrary.isDisk(item)) &&
                    key(MusicCatalogMatch.artist(item)) == key(exact.title)
            }).filter { seen.insert(MusicUnifiedIndex.key($0)).inserted }
        }
        // Prefer the online artist page (full discography) for equal names,
        // but retain saved album/track versions and distinct recordings.
        let order = remote.filter { $0.kind == .artist } + local + remote.filter { $0.kind != .artist }
        var seen = Set<String>()
        return library.visible(order).filter {
            let kind = $0.kind == .single ? MusicItemKind.album : ($0.kind == .video ? .song : $0.kind)
            return seen.insert(kind.rawValue + "|" + MusicUnifiedIndex.key($0)).inserted
        }
    }

    static func online(_ text: String, language: AppLanguage) async -> ([MusicItem], Bool) {
        let client = YTMusicClient(language: language)
        let filters: [MusicSearchFilter] = [.artists, .albums, .songs, .playlists]
        let results = await withTaskGroup(of: (Int, [MusicItem]?).self) { group in
            for (index, filter) in filters.enumerated() {
                group.addTask { (index, try? await client.search(text, filter: filter)) }
            }
            var values: [(Int, [MusicItem]?)] = []
            for await result in group { values.append(result) }
            return values.sorted { $0.0 < $1.0 }
        }
        let parsed = results.compactMap(\.1).flatMap { $0 }
        if let artist = parsed.first(where: { $0.kind == .artist && key($0.title) == key(text) && $0.id.hasPrefix("UC") }),
           let page = try? await client.artist(artist.id), key(page.artist.title) == key(artist.title) {
            let releases = page.shelves.flatMap(\.items).filter { $0.kind == .album || $0.kind == .single }
            let ownedReleases = releases.filter { item in
                item.artists.contains { MusicCatalogMatch.sameArtist($0, id: page.artist.id, name: page.artist.title) }
            }
            let ownedIDs = Set(ownedReleases.map(\.id))
            let verified = parsed.filter { item in
                ownedIDs.contains(item.id) || item.artists.contains {
                    MusicCatalogMatch.sameArtist($0, id: page.artist.id, name: page.artist.title)
                }
            }
            return ([page.artist] + ownedReleases + page.topTracks + verified, false)
        }
        let verified = await client.verifiedPlaylists(Array(parsed.filter { $0.kind == .playlist }.prefix(12)))
        let ids = Set(verified.keys)
        let visible = parsed.filter {
            switch $0.kind {
            case .song, .video: return MusicCatalogMatch.isMusicTrack($0)
            case .playlist: return ids.contains($0.id)
            case .artist: return MusicCatalogMatch.isArtistName($0.title)
            default: return true
            }
        }
        return (visible, results.allSatisfy { $0.1 == nil })
    }
}
