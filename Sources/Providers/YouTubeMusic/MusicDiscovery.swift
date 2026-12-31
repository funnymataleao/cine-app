import Foundation

/// Public music catalogue matching. Never changes the identity of a saved
/// recording or substitutes a similarly named song by a different artist.
enum MusicCatalogMatch {
    static let shelfPreviewLimit = 30
    static let gridBatchSize = 60

    static func normalize(_ value: String) -> String {
        value.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }.joined(separator: " ")
    }

    private static let metric = try! NSRegularExpression(
        pattern: #"^\s*\d[\d\s.,]*(?:k|m|b|тыс\.?|млн\.?|млрд\.?|mil|mi|million[s]?|milliard[s]?)?\s*(?:views?|plays?|listens?|streams?|subscribers?|followers?|vues?|écoutes?|abonnés?|visualizaç(?:ão|ões)|reproduç(?:ão|ões)|ouvintes?|inscritos?|просмотр\w*|прослушиван\w*|подписчик\w*|слушател\w*|(?:years?|months?|weeks?|days?|hours?)\s+ago|(?:г\.|лет|год\w*|мес\.|нед\.|дн\.)\s+назад)(?=\W|$)"#,
        options: .caseInsensitive
    )

    static func isArtistName(_ value: String) -> Bool {
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.contains(where: { $0.isLetter || $0.isNumber }),
              MusicParser.duration(text) == nil,
              metric.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) == nil else { return false }
        if text.count == 4, let year = Int(text), (1900...2099).contains(year) { return false }
        return !["song", "video", "album", "single", "artist", "playlist", "unknown artist",
                 "песня", "видео", "альбом", "сингл", "исполнитель", "плейлист"].contains(text.lowercased())
    }

    /// «Various Artists» and its translations: a compilation credit, never a
    /// person, so it never gets an artist circle.
    static func isCompilationArtist(_ value: String) -> Bool {
        ["various artists", "various", "va", "v.a.", "v/a", "разные артисты", "разные исполнители", "сборник",
         "artistes variés", "artistes divers", "varios artistas", "verschiedene interpreten", "artisti vari",
         "vários artistas", "різні виконавці", "różni wykonawcy", "çeşitli sanatçılar"]
            .contains(value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    static func artist(_ item: MusicItem) -> String {
        if let ref = item.artists.first(where: { isArtistName($0.name) }) { return ref.name }
        guard [.song, .video, .album, .single].contains(item.kind) else { return "" }
        return item.subtitle.split(whereSeparator: { "•·".contains($0) })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: isArtistName) ?? ""
    }

    static func cleanMetadata(_ item: MusicItem) -> MusicItem {
        let names = item.artists.filter { isArtistName($0.name) }
        guard [.song, .video].contains(item.kind) else { return item }
        let subtitle = names.isEmpty ? artist(item) : names.map(\.name).joined(separator: ", ")
        guard names != item.artists || subtitle != item.subtitle else { return item }
        return MusicItem(id: item.id, kind: item.kind, title: item.title, subtitle: subtitle, artists: names,
                         album: item.album, thumbnail: item.thumbnail, duration: item.duration, explicit: item.explicit,
                         playlistId: item.playlistId, musicVideoType: item.musicVideoType)
    }

    // Track evidence for older account snapshots whose source renderer is no
    // longer available. A channel link or a generic video thumbnail alone is insufficient.
    static func isMusicTrack(_ item: MusicItem) -> Bool {
        guard item.kind == .song || item.kind == .video else { return false }
        if MusicCatalog.isCatalog(item) || MusicServerLibrary.isDisk(item) { return true }
        if item.musicVideoType?.contains("UGC") == true { return false }
        if ["MUSIC_VIDEO_TYPE_ATV", "MUSIC_VIDEO_TYPE_OMV"].contains(item.musicVideoType ?? "") { return true }
        if item.kind == .song, item.album?.id != nil { return true }
        return isMusicCover(item) && !artist(item).isEmpty
    }

    static func sameArtist(_ candidate: MusicArtistRef, id: String?, name: String) -> Bool {
        if let id, let candidateID = candidate.id { return id == candidateID }
        return normalize(candidate.name) == normalize(name)
    }

    static func title(_ item: MusicItem) -> String {
        var value = item.title
        // Remove presentation labels only. Preserve version/remix/live labels.
        let labels = #"\s*[\(\[]\s*(official\s+(music\s+)?video|official\s+audio|music\s+video|lyrics?\s+video|official\s+lyric\s+video|hd|4k)\s*[\)\]]\s*$"#
        for _ in 0..<3 {
            value = value.replacingOccurrences(of: labels, with: "", options: [.regularExpression, .caseInsensitive])
        }
        let parts = value.components(separatedBy: " - ")
        if parts.count > 1, normalize(parts[0]) == normalize(artist(item)) {
            value = parts.dropFirst().joined(separator: " - ")
        }
        return value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func isMusicCover(_ item: MusicItem) -> Bool {
        guard let host = item.thumbnail?.host?.lowercased() else { return false }
        return host == "lh3.googleusercontent.com" || host == "yt3.googleusercontent.com" || host == "yt3.ggpht.com"
    }

    static func isRecommendation(_ item: MusicItem) -> Bool {
        guard item.kind == .song || item.kind == .video,
              isMusicTrack(item),
              item.artists.contains(where: { $0.id?.hasPrefix("UC") == true && isArtistName($0.name) }),
              (item.duration ?? 0) > 0 else { return false }
        let words = Set(normalize(item.title).split(separator: " "))
        return !["interview", "reaction", "documentary", "tutorial"].contains(where: { words.contains(Substring($0)) })
    }

    static func releaseTitle(_ title: String) -> String {
        normalize(title.replacingOccurrences(of: #"\s*[-–]\s*(Single|EP)$"#, with: "", options: [.regularExpression, .caseInsensitive]))
    }

    static func best(_ original: MusicItem, candidates: [MusicItem]) -> MusicItem? {
        let songs = candidates.filter { $0.kind == .song && isMusicCover($0) }
        if let exact = songs.first(where: { $0.id == original.id }) { return exact }
        let wantedArtist = normalize(artist(original))
        let wantedTitle = normalize(title(original))
        guard !wantedArtist.isEmpty, !wantedTitle.isEmpty else { return nil }
        let matches = songs.filter { candidate in
            let names = candidate.artists.map { normalize($0.name) } + [normalize(artist(candidate))]
            guard names.contains(wantedArtist), normalize(title(candidate)) == wantedTitle else { return false }
            if let originalDuration = original.duration, let duration = candidate.duration,
               abs(originalDuration - duration) > max(12, originalDuration * 0.08) { return false }
            return true
        }
        // Prefer a named release over anthology/seasonal compilation results.
        return matches.first { candidate in
            guard let album = candidate.album else { return false }
            let name = normalize(album.title)
            return !["greatest hits", "best of", "compilation", "halloween", "various artists", "dancefloor hits"].contains(where: name.contains)
        } ?? matches.first

    }

    static func metadata(_ original: MusicItem, cover: MusicItem) -> MusicItem {
        MusicItem(id: original.id, kind: original.kind, title: original.title,
                  subtitle: cover.artists.isEmpty ? artist(original) : cover.artists.map(\.name).joined(separator: ", "),
                  artists: cover.artists.isEmpty ? original.artists.filter { isArtistName($0.name) } : cover.artists,
                  album: cover.album ?? original.album, thumbnail: cover.thumbnail ?? original.thumbnail, duration: original.duration ?? cover.duration,
                  explicit: original.explicit || cover.explicit, playlistId: original.playlistId,
                  musicVideoType: original.musicVideoType ?? cover.musicVideoType)
    }

    static func deduplicatedLibrary(_ shelves: [MusicShelf], likes: [MusicItem]) -> [MusicShelf] {
        let likedIDs = Set(likes.map(\.id))
        return shelves.compactMap { shelf in
            guard shelf.id == "FEmusic_liked_videos" else { return shelf }
            let items = shelf.items.filter { !likedIDs.contains($0.id) }
            guard !items.isEmpty else { return nil }
            return MusicShelf(id: shelf.id, title: "Saved songs", subtitle: shelf.subtitle, style: shelf.style,
                              items: items, moods: shelf.moods, more: shelf.more)
        }
    }
}

enum MusicTrackLinks {
    enum Target { case album, artist }

    static func direct(_ track: MusicItem, target: Target) -> MusicItem? {
        switch target {
        case .album:
            guard track.kind == .song || track.kind == .video else { return nil }
            guard let album = track.album, let id = album.id, id.hasPrefix("MPRE"), !album.title.isEmpty else { return nil }
            return MusicItem(id: id, kind: .album, title: album.title,
                             subtitle: MusicCatalogMatch.artist(track), artists: track.artists,
                             album: nil, thumbnail: track.thumbnail, duration: nil, explicit: false, playlistId: nil)
        case .artist:
            guard let artist = track.artists.first(where: { $0.id?.hasPrefix("UC") == true && !$0.name.isEmpty }),
                  let id = artist.id else { return nil }
            return MusicItem(id: id, kind: .artist, title: artist.name, subtitle: "",
                             artists: [], album: nil, thumbnail: nil, duration: nil, explicit: false, playlistId: nil)
        }
    }

    static func resolve(_ track: MusicItem, target: Target, language: AppLanguage) async -> MusicItem? {
        if let item = direct(track, target: target) { return item }
        if track.kind == .album || track.kind == .single {
            guard target == .artist,
                  let page = try? await YTMusicClient(language: language).album(track.id) else { return nil }
            return direct(page.item, target: target)
        }
        if let cached = MusicCoverCache.shared.lookup(track), let item = direct(cached, target: target) { return item }
        // A missing relationship is not an invitation to guess an unrelated album.
        // Match the recording in the music catalogue, not the name of its compilation.
        let artist = MusicCatalogMatch.artist(track)
        let title = MusicCatalogMatch.title(track)
        guard !artist.isEmpty, !title.isEmpty else { return nil }
        let client = YTMusicClient(language: language)
        for filter in [MusicSearchFilter.songs, .all] {
            guard !Task.isCancelled else { return nil }
            let candidates = (try? await client.search(artist + " " + title, filter: filter)) ?? []
            let linked = candidates.filter { direct($0, target: target) != nil }
            if let match = MusicCatalogMatch.best(track, candidates: linked) {
                return direct(match, target: target)
            }
        }
        return nil
    }
}

/// The mapping is public catalogue metadata, not an account or library snapshot.
final class MusicCoverCache: @unchecked Sendable {
    static let shared = MusicCoverCache()
    private let lock = NSLock()
    private let file: URL
    private var entries: [String: MusicItem]

    init(file: URL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("music-cover-matches-v1.json")) {
        self.file = file
        entries = (try? Data(contentsOf: file)).flatMap {
            try? JSONDecoder().decode([String: MusicItem].self, from: $0)
        } ?? [:]
    }

    func lookup(_ item: MusicItem) -> MusicItem? {
        lock.lock()
        defer { lock.unlock() }
        return entries[item.id]
    }

    // Only the lookup actor writes; release the lock before disk IO.
    func store(_ item: MusicItem) {
        lock.lock()
        if entries[item.id] == item { lock.unlock(); return }
        if entries.count >= 4096, let oldest = entries.keys.first { entries.removeValue(forKey: oldest) }
        entries[item.id] = item
        let snapshot = entries
        lock.unlock()
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }
}

actor MusicCoverLookup {
    static let shared = MusicCoverLookup()
    private var misses: [String: Date] = [:]
    private var active: [String: Task<MusicItem?, Never>] = [:]

    func resolve(_ item: MusicItem) async -> MusicItem? {
        guard item.kind == .song || item.kind == .video else { return nil }
        if MusicCatalogMatch.isMusicCover(item), item.album != nil, !item.artists.isEmpty { return item }
        if let hit = MusicCoverCache.shared.lookup(item), hit.album != nil, !hit.artists.isEmpty { return hit }
        if let date = misses[item.id], Date().timeIntervalSince(date) < 1800 { return nil }
        if let task = active[item.id] { return await task.value }
        // A fast swipe can expose dozens of tiles. Bound catalogue requests
        // and abandon work whose view disappeared before a slot was available.
        while active.count >= 4 {
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return nil }
            if let hit = MusicCoverCache.shared.lookup(item) { return hit }
            if let date = misses[item.id], Date().timeIntervalSince(date) < 1800 { return nil }
            if let task = active[item.id] { return await task.value }
        }
        guard !Task.isCancelled else { return nil }
        let task = Task<MusicItem?, Never> {
            let client = YTMusicClient(language: .en)
            if let exact = try? await client.trackMetadata(item.id), exact.id == item.id {
                return MusicCatalogMatch.metadata(item, cover: exact)
            }
            let artist = MusicCatalogMatch.artist(item)
            let title = MusicCatalogMatch.title(item)
            guard !title.isEmpty else { return nil }
            let query = [artist, title].filter { !$0.isEmpty }.joined(separator: " ")
            let found = (try? await client.search(query, filter: .songs)) ?? []
            if let match = MusicCatalogMatch.best(item, candidates: found) {
                return MusicCatalogMatch.metadata(item, cover: match)
            }
            let alternate = (try? await client.search(query, filter: .all)) ?? []
            guard let match = MusicCatalogMatch.best(item, candidates: alternate) else { return nil }
            return MusicCatalogMatch.metadata(item, cover: match)
        }
        active[item.id] = task
        let value = await task.value
        active.removeValue(forKey: item.id)
        if let value { MusicCoverCache.shared.store(value) }
        else { misses[item.id] = Date() }
        return value
    }

    func enrichPrefix(_ items: [MusicItem], limit: Int = 24) async -> [MusicItem] {
        var output = items
        let count = min(limit, items.count)
        for start in stride(from: 0, to: count, by: 6) {
            guard !Task.isCancelled else { break }
            let end = min(start + 6, count)
            let batch = await withTaskGroup(of: (Int, MusicItem?).self) { group in
                for index in start..<end {
                    let item = items[index]
                    group.addTask { (index, await self.resolve(item)) }
                }
                var values: [(Int, MusicItem?)] = []
                for await value in group { values.append(value) }
                return values
            }
            for (index, item) in batch { if let item { output[index] = item } }
        }
        return output
    }
}

/// Explore distinct radio seeds and their continuation pages on demand.
struct MusicRecommendationPager {
    enum Source: Hashable { case seed(String), continuation(String) }
    private var sources: [Source]
    private var scheduled: Set<Source>
    private var seen: Set<String>
    private var recordings: Set<String>
    var hasMore: Bool { !sources.isEmpty }

    init(likes: [MusicItem], existing: [MusicItem]) {
        let seeds = MusicDiscovery.seeds(likes, limit: likes.count)
        var unique = Set<Source>()
        sources = (existing + seeds).filter {
            $0.kind == .song || $0.kind == .video
        }.map { Source.seed($0.id) }.filter { unique.insert($0).inserted }
        scheduled = unique
        seen = Set((likes + existing).map(\.id))
        recordings = Set((likes + existing).map(Self.recordingKey))
    }

    private static func recordingKey(_ item: MusicItem) -> String {
        MusicCatalogMatch.normalize(MusicCatalogMatch.artist(item)) + "|" + MusicCatalogMatch.normalize(MusicCatalogMatch.title(item))
    }

    mutating func takeSources(limit: Int = 4) -> [Source] {
        let batch = Array(sources.prefix(limit))
        sources.removeFirst(batch.count)
        return batch
    }

    mutating func append(_ tracks: [MusicItem], continuation: String?) -> [MusicItem] {
        if let continuation, !continuation.isEmpty {
            let source = Source.continuation(continuation)
            if scheduled.insert(source).inserted { sources.append(source) }
        }
        return tracks.filter {
            MusicCatalogMatch.isRecommendation($0) && seen.insert($0.id).inserted &&
            recordings.insert(Self.recordingKey($0)).inserted
        }
    }

    mutating func retry(_ source: Source) {
        if !sources.contains(source) { sources.append(source) }
    }
}

struct MusicDiscoveryResult: Codable {
    let shelves: [MusicShelf]
    let releases: [MusicItem]
    let moods: [MusicMood]
    var algorithmVersion: Int? = nil
    var refreshedAt: Date? = nil
}

/// Recommendations are generated by CINÉ from actual favorite tracks and
/// public artist pages. They are not represented as Google's personal Home.
enum MusicDiscovery {
    static let version = 5
    static func seeds(_ likes: [MusicItem], limit: Int = 24) -> [MusicItem] {
        var groups: [String: (first: Int, tracks: [MusicItem])] = [:]
        for (index, item) in likes.enumerated() {
            let name = MusicCatalogMatch.normalize(MusicCatalogMatch.artist(item))
            let title = MusicCatalogMatch.normalize(item.title)
            guard !name.isEmpty, !item.id.isEmpty,
                  !["interview", "reaction", "documentary", "tutorial"].contains(where: { title.split(separator: " ").contains(Substring($0)) })
            else { continue }
            if groups[name] == nil { groups[name] = (index, []) }
            groups[name]?.tracks.append(item)
        }
        let ranked = groups.values.sorted {
            $0.tracks.count == $1.tracks.count ? $0.first < $1.first : $0.tracks.count > $1.tracks.count
        }
        return ranked.prefix(limit).compactMap { group in
            group.tracks.first(where: MusicCatalogMatch.isMusicCover) ?? group.tracks.first
        }
    }

    static func rotatingSeeds(_ tracks: [MusicItem], limit: Int, rotation: Int) -> [MusicItem] {
        let all = seeds(tracks, limit: 256)
        guard all.count > limit, limit > 0 else { return Array(all.prefix(max(0, limit))) }
        let offset = (max(0, rotation) * limit) % all.count
        return (0..<limit).map { all[(offset + $0) % all.count] }
    }

    static func balancedSeeds(liked: [MusicItem], recent: [MusicItem], all: [MusicItem],
                              apple: [MusicItem], spotify: [MusicItem], youtube: [MusicItem], rotation: Int) -> [MusicItem] {
        let pools = [rotatingSeeds(recent, limit: 4, rotation: rotation),
                     rotatingSeeds(liked, limit: 8, rotation: rotation),
                     rotatingSeeds(apple, limit: 6, rotation: rotation),
                     rotatingSeeds(spotify, limit: 6, rotation: rotation),
                     rotatingSeeds(youtube, limit: 6, rotation: rotation),
                     rotatingSeeds(all, limit: 8, rotation: rotation)]
        var seen = Set<String>(), artists = Set<String>(), output: [MusicItem] = []
        for i in 0..<(pools.map(\.count).max() ?? 0) {
            for pool in pools where pool.indices.contains(i) {
                let item = pool[i]
                let artist = MusicCatalogMatch.normalize(MusicCatalogMatch.artist(item))
                if !artist.isEmpty, seen.insert(MusicUnifiedIndex.key(item)).inserted, artists.insert(artist).inserted {
                    output.append(item)
                }
                if output.count == 16 { return output }
            }
        }
        return output
    }

    // Build radio recommendations from actual saved recordings, including imported
    // Apple/Spotify metadata. Only use resolved recording IDs as network seeds.
    static func personalRecommendations(seeds: [MusicItem], library: [MusicItem], language: AppLanguage) async -> [MusicItem] {
        let client = YTMusicClient(language: language)
        var groups: [[MusicItem]] = []
        let candidates = Array(seeds.prefix(16))
        for start in stride(from: 0, to: candidates.count, by: 4) {
            guard !Task.isCancelled else { return [] }
            let batch = Array(candidates.dropFirst(start).prefix(4))
            let results = await withTaskGroup(of: (Int, [MusicItem]).self) { group in
                for (offset, seed) in batch.enumerated() {
                    group.addTask {
                        let resolved: MusicItem?
                        if MusicCatalog.isCatalog(seed) { resolved = try? await MusicCatalogMatches.shared.match(seed, language: language) }
                        else if MusicServerLibrary.isDisk(seed) { resolved = MusicImportMatcher.best(.init(title: seed.title, artist: MusicCatalogMatch.artist(seed), album: seed.album?.title, duration: seed.duration), results: (try? await client.search(MusicCatalogMatch.artist(seed) + " " + seed.title, filter: .songs)) ?? []) }
                        else { resolved = seed }
                        guard let resolved, !Task.isCancelled else { return (offset, []) }
                        let radio = try? await client.radio(for: resolved.id, recommendationsOnly: true)
                        return (offset, radio?.tracks ?? [])
                    }
                }
                var values: [(Int, [MusicItem])] = []
                for await result in group { values.append(result) }
                return values.sorted { $0.0 < $1.0 }.map(\.1)
            }
            groups += results
        }
        func recording(_ item: MusicItem) -> String {
            MusicCatalogMatch.normalize(MusicCatalogMatch.artist(item)) + "|" + MusicCatalogMatch.normalize(MusicCatalogMatch.title(item))
        }
        var seen = Set(library.map(recording))
        // Require independent evidence for unfamiliar artists, to avoid a random
        // radio result dominating recommendations. Saved artists are always eligible.
        let known = Set(library.map { MusicCatalogMatch.normalize(MusicCatalogMatch.artist($0)) })
        var evidence: [String: Int] = [:]
        for group in groups {
            for name in Set(group.map { MusicCatalogMatch.normalize(MusicCatalogMatch.artist($0)) }) where !name.isEmpty {
                evidence[name, default: 0] += 1
            }
        }
        var output: [MusicItem] = []
        var perArtist: [String: Int] = [:]
        for offset in 0..<(groups.map(\.count).max() ?? 0) {
            for group in groups where group.indices.contains(offset) {
                let item = group[offset]
                let artist = MusicCatalogMatch.normalize(MusicCatalogMatch.artist(item))
                if perArtist[artist, default: 0] < 4, MusicCatalogMatch.isRecommendation(item),
                   (known.contains(artist) || (evidence[artist] ?? 0) >= 2), seen.insert(recording(item)).inserted {
                    perArtist[artist, default: 0] += 1
                    output.append(item)
                }
                if output.count >= 120 { return output }
            }
        }
        return output
    }

    private struct ReleaseSearch: Decodable {
        let results: [ReleaseRecord]
    }
    private struct ReleaseRecord: Decodable {
        let artistName: String?
        let collectionName: String?
        let releaseDate: String?
    }

    static func isWithinWeek(_ date: Date, now: Date = Date()) -> Bool {
        date <= now && date >= now.addingTimeInterval(-7 * 86400)
    }
    /// «New releases» on the Music home: the last month of your artists'
    /// releases, so the banner and the shelf under it are never near empty.
    static let releaseWindowDays = 30
    static func isRecentRelease(_ date: Date, now: Date = Date()) -> Bool {
        date <= now && date >= now.addingTimeInterval(-Double(releaseWindowDays) * 86400)
    }

    private static func artistWeeklyReleases(_ artist: String, preferred: [MusicItem],
                                              catalog: YTMusicClient, now: Date) async -> [(MusicItem, Date)] {
        let name = MusicCatalogMatch.normalize(artist)
        guard !name.isEmpty else { return [] }
        var url = URLComponents(string: "https://itunes.apple.com/search")!
        url.queryItems = [URLQueryItem(name: "term", value: artist),
                          URLQueryItem(name: "attribute", value: "artistTerm"),
                          URLQueryItem(name: "entity", value: "album"),
                          URLQueryItem(name: "country", value: "US"),
                          URLQueryItem(name: "limit", value: "200")]
        guard let endpoint = url.url,
              let (data, response) = try? await URLSession.shared.data(for: URLRequest(url: endpoint, timeoutInterval: 8)),
              let http = response as? HTTPURLResponse, http.statusCode == 200,
              let decoded = try? JSONDecoder().decode(ReleaseSearch.self, from: data) else { return [] }
        let parser = ISO8601DateFormatter()
        var dates: [String: (String, Date)] = [:]
        for record in decoded.results {
            guard let foundArtist = record.artistName, MusicCatalogMatch.normalize(foundArtist) == name,
                  let title = record.collectionName, let raw = record.releaseDate,
                  let date = parser.date(from: raw) else { continue }
            let key = MusicCatalogMatch.releaseTitle(title)
            guard !key.isEmpty else { continue }
            // Do not mistake a new edition of a known old record for an original new release.
            if let previous = dates[key], previous.1 <= date { continue }
            dates[key] = (title, date)
        }
        var output: [(MusicItem, Date)] = []
        for (key, entry) in dates.sorted(by: { $0.value.1 > $1.value.1 }) where isRecentRelease(entry.1, now: now) {
            guard !Task.isCancelled else { break }
            let matches: (MusicItem) -> Bool = { item in
                (item.kind == .album || item.kind == .single) &&
                    MusicCatalogMatch.releaseTitle(item.title) == key &&
                    item.artists.contains { MusicCatalogMatch.normalize($0.name) == name }
            }
            if let exact = preferred.first(where: matches) {
                output.append((exact, entry.1))
            } else {
                let found = (try? await catalog.search(artist + " " + entry.0, filter: .albums)) ?? []
                if let exact = found.first(where: { matches($0) && $0.thumbnail != nil }) { output.append((exact, entry.1)) }
            }
        }
        return output
    }

    private static func datedWeeklyReleases(artists: [String], preferred: [MusicItem],
                                            catalog: YTMusicClient, now: Date = Date()) async -> [MusicItem] {
        var seenNames = Set<String>(), seenItems = Set<String>()
        let candidates = artists.filter { !$0.isEmpty && seenNames.insert(MusicCatalogMatch.normalize($0)).inserted }.prefix(48)
        let names = Array(candidates)
        var output: [(MusicItem, Date)] = []
        for start in stride(from: 0, to: names.count, by: 4) {
            guard !Task.isCancelled else { break }
            let end = min(start + 4, names.count)
            let batch = await withTaskGroup(of: (Int, [(MusicItem, Date)]).self) { group in
                for index in start..<end {
                    group.addTask { (index, await artistWeeklyReleases(names[index], preferred: preferred, catalog: catalog, now: now)) }
                }
                var entries: [(Int, [(MusicItem, Date)])] = []
                for await value in group { entries.append(value) }
                return entries.sorted { $0.0 < $1.0 }.flatMap(\.1)
            }
            output += batch.filter { seenItems.insert($0.0.id).inserted }
            if end < names.count { try? await Task.sleep(for: .seconds(12)) }
        }
        // Newest first across all artists.
        return output.sorted { $0.1 > $1.1 }.map(\.0)
    }

    static func relatedShelves(tracks: [MusicItem], library: MusicUnifiedIndex) -> [MusicShelf] {
        var albums: [MusicItem] = []
        var artists: [MusicItem] = []
        var albumIDs = Set<String>()
        var artistIDs = Set<String>()
        for track in tracks {
            guard let primary = track.artists.first, MusicCatalogMatch.isArtistName(primary.name) else { continue }
            if let album = track.album, let id = album.id, id.hasPrefix("MPRE"), albumIDs.insert(id).inserted {
                let item = MusicItem(id: id, kind: .album, title: album.title, subtitle: primary.name, artists: [primary],
                                     album: nil, thumbnail: nil, duration: nil, explicit: false, playlistId: nil)
                if !library.albumKeys.contains(MusicUnifiedIndex.key(item)) { albums.append(item) }
            }
            if let id = primary.id, id.hasPrefix("UC"), artistIDs.insert(id).inserted,
               !library.artistNames.contains(MusicCatalog.key(primary.name)) {
                artists.append(MusicItem(id: id, kind: .artist, title: primary.name, subtitle: "", artists: [],
                                         album: nil, thumbnail: nil, duration: nil, explicit: false, playlistId: nil))
            }
        }
        return [
            MusicShelf(id: "cine-discovery-albums", title: "Albums by your favorite artists", subtitle: nil,
                       style: .cards, items: albums, moods: [], more: nil),
            MusicShelf(id: "cine-discovery-artists", title: "Discover artists", subtitle: nil,
                       style: .artists, items: artists, moods: [], more: nil)
        ].filter { !$0.items.isEmpty }
    }

    static func weeklyReleases(seeds: [MusicItem], artists: [String] = [], language: AppLanguage) async -> [MusicItem] {
        await datedWeeklyReleases(artists: seeds.map(MusicCatalogMatch.artist) + artists, preferred: [],
                                  catalog: YTMusicClient(language: language))
    }

    static func build(likes: [MusicItem], language: AppLanguage) async -> MusicDiscoveryResult {
        let catalog = YTMusicClient(language: language)
        async let moods = try? catalog.moods()
        async let releaseFeed = try? catalog.newReleases()
        let enriched = await MusicCoverLookup.shared.enrichPrefix(seeds(likes), limit: 24)
        // Do not infer artist identity from a raw video title or ambiguous channel.
        let candidates = enriched.filter { MusicCatalogMatch.isMusicCover($0) && !$0.artists.isEmpty }
        let favoriteNames = Set(likes.map { MusicCatalogMatch.normalize(MusicCatalogMatch.artist($0)) }.filter { !$0.isEmpty })
        let likedIDs = Set(likes.map(\.id))
        let radioSeeds = Array(enriched.filter(MusicCatalogMatch.isRecommendation).prefix(12))
        let tracks = await withTaskGroup(of: (Int, [MusicItem]).self) { group in
            for (index, seed) in radioSeeds.enumerated() {
                group.addTask {
                    let radio = try? await catalog.radio(for: seed.id, recommendationsOnly: true)
                    return (index, radio?.tracks ?? [])
                }
            }
            var result: [(Int, [MusicItem])] = []
            for await entry in group { result.append(entry) }
            return result.sorted { $0.0 < $1.0 }.map(\.1)
        }
        var seenTracks = likedIDs
        var suggestions: [MusicItem] = []
        // Round-robin across radios rather than one artist dominating the row.
        for index in 0..<(tracks.map(\.count).max() ?? 0) {
            for group in tracks where group.indices.contains(index) {
                let item = group[index]
                if seenTracks.insert(item.id).inserted { suggestions.append(item) }
            }
        }

        let artists = await withTaskGroup(of: (Int, MusicItem?, [MusicItem]).self) { group in
            for (index, seed) in candidates.prefix(18).enumerated() {
                group.addTask {
                    let name = MusicCatalogMatch.artist(seed)
                    let normalized = MusicCatalogMatch.normalize(name)
                    guard !normalized.isEmpty else { return (index, nil, []) }
                    guard let id = seed.artists.first?.id, id.hasPrefix("UC"),
                          let page = try? await catalog.artist(id),
                          MusicCatalogMatch.normalize(page.artist.title) == normalized else { return (index, nil, []) }
                    let matched = page.artist
                    // The artist page lists its albums with only the year as
                    // subtitle and no artist: give each the page's artist, or
                    // every later filter («needs an artist») drops them.
                    let owner = MusicArtistRef(id: matched.id, name: matched.title)
                    let albums = page.shelves.flatMap(\.items).filter {
                        ($0.kind == .album || $0.kind == .single) && MusicCatalogMatch.isMusicCover($0)
                    }.map { item -> MusicItem in
                        guard !item.artists.contains(where: { MusicCatalogMatch.isArtistName($0.name) }) else { return item }
                        let subtitle = item.subtitle.isEmpty ? owner.name : owner.name + " • " + item.subtitle
                        var copy = MusicItem(id: item.id, kind: item.kind, title: item.title, subtitle: subtitle,
                                             artists: [owner], album: item.album, thumbnail: item.thumbnail,
                                             duration: item.duration, explicit: item.explicit, playlistId: item.playlistId)
                        copy.musicVideoType = item.musicVideoType
                        return copy
                    }
                    return (index, matched, Array(albums.prefix(16)))
                }
            }
            var entries: [(Int, MusicItem?, [MusicItem])] = []
            for await entry in group { entries.append(entry) }
            return entries.sorted { $0.0 < $1.0 }
        }
        var seenAlbums = Set<String>(), seenArtists = Set<String>()
        let artistItems = artists.compactMap(\.1).filter { seenArtists.insert($0.id).inserted }
        var albums: [MusicItem] = []
        for index in 0..<16 {
            for entry in artists where entry.2.indices.contains(index) {
                let album = entry.2[index]
                if seenAlbums.insert(album.id).inserted { albums.append(album) }
            }
        }
        // A genuine new-release feed, filtered by known artists and artists
        // discovered in music radios. Do not treat arbitrary current-year albums
        // or regional charts as new releases for this user.
        let relatedNames = Set(suggestions.flatMap { $0.artists.map { MusicCatalogMatch.normalize($0.name) } })
        let allowedNames = favoriteNames.union(relatedNames)
        let newItems = (await releaseFeed)?.shelves.flatMap(\.items) ?? []
        var seenNew = Set<String>()
        let freshCandidates = newItems.filter { item in
            guard item.kind == .album || item.kind == .single, MusicCatalogMatch.isMusicCover(item) else { return false }
            let names = item.artists.map { MusicCatalogMatch.normalize($0.name) }
            return names.contains(where: allowedNames.contains) && seenNew.insert(item.id).inserted
        }
        let year = Calendar(identifier: .gregorian).component(.year, from: Date())
        let yearAlbums = albums.filter {
            $0.subtitle.range(of: "\\b" + String(year) + "\\b", options: .regularExpression) != nil
        }
        var favoriteArtists = candidates.flatMap(\.artists).map(\.name)
        favoriteArtists += enriched.filter(MusicCatalogMatch.isRecommendation).flatMap(\.artists).map(\.name)
        var favoriteSet = Set<String>()
        let rankedFavorites = favoriteArtists.filter { favoriteSet.insert(MusicCatalogMatch.normalize($0)).inserted }
        var relatedSet = favoriteSet
        let rankedRelated = suggestions.flatMap(\.artists).map(\.name).filter {
            relatedSet.insert(MusicCatalogMatch.normalize($0)).inserted
        }
        let weeklyArtists = Array(rankedFavorites.prefix(16)) + Array(rankedRelated.prefix(10))
        let releases = await datedWeeklyReleases(artists: weeklyArtists, preferred: freshCandidates + yearAlbums, catalog: catalog)
        let releaseIDs = Set(releases.map(\.id))
        let thisYear = yearAlbums.filter { !releaseIDs.contains($0.id) }
        let yearIDs = Set(thisYear.map(\.id))
        let older = albums.filter { !releaseIDs.contains($0.id) && !yearIDs.contains($0.id) }
        var shelves: [MusicShelf] = []
        func add(_ id: String, _ key: String, _ items: [MusicItem]) {
            guard !items.isEmpty else { return }
            shelves.append(MusicShelf(id: id, title: key, subtitle: nil, style: .cards,
                                      items: items, moods: [], more: nil))
        }
        add("cine-discovery-radio", "Based on your favorite tracks", suggestions)
        add("cine-discovery-year", "Recent catalog releases", thisYear)
        add("cine-discovery-albums", "Albums by your favorite artists", older)
        add("cine-discovery-artists", "Artists from your library", artistItems)
        musicSyncDiagnostic("discovery-verified-seeds", count: candidates.count)
        musicSyncDiagnostic("discovery-albums", count: albums.count)
        musicSyncDiagnostic("discovery-radio-tracks", count: suggestions.count)
        musicSyncDiagnostic("discovery-new-releases", count: releases.count)
        return MusicDiscoveryResult(shelves: shelves, releases: releases, moods: await moods ?? [],
                                    algorithmVersion: version, refreshedAt: Date())
    }
}

struct MusicArtistInfo: Codable {
    struct Member: Codable, Identifiable {
        let id: String
        let name: String
        let role: String
        var photo: URL? = nil
        var credit: String? = nil
    }
    let name: String
    let origin: String?
    let year: String?
    let genres: [String]
    var members: [Member]
    let sourceID: String
}

actor MusicArtistInfoService {
    static let shared = MusicArtistInfoService()
    private var lastMusicBrainzRequest = Date.distantPast
    private var memory: [String: MusicArtistInfo] = [:]
    private let directory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("music-artist-info-v1", isDirectory: true)

    private var resolvedGroups: [[String]: UUID] = [:]

    nonisolated static func matchingGroup(_ rows: [MusicObject], title: String, artist: String,
                                          kind: MusicItemKind) -> UUID? {
        let normalize = MusicCatalogMatch.normalize
        var ids = Set<UUID>()
        for row in rows {
            // Release search returns editions nested under the same group ID.
            let group = row["release-group"] as? MusicObject ?? row
            guard normalize(group["title"] as? String ?? "") == normalize(title),
                  MusicParser.array(row["artist-credit"]).contains(where: {
                      normalize($0["name"] as? String ?? "") == normalize(artist)
                  }),
                  MusicLibraryManager.accepts(group["primary-type"] as? String, for: kind),
                  let raw = group["id"] as? String, let id = UUID(uuidString: raw) else { continue }
            ids.insert(id)
        }
        return ids.count == 1 ? ids.first : nil
    }

    func releaseGroupID(title: String, artist: String, kind: MusicItemKind) async throws -> UUID? {
        func phrase(_ value: String) -> String {
            value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        }
        let key = [title, artist, kind.rawValue]
        if let cached = resolvedGroups[key] { return cached }
        // MusicBrainz can return 503 for group search while edition search works.
        for (resource, field) in [("release-group", "releasegroup"), ("release", "release")] {
            try Task.checkCancellation()
            let query = "\(field):\"\(phrase(title))\" AND artist:\"\(phrase(artist))\""
            guard let result = try? await json("https://musicbrainz.org/ws/2/\(resource)/",
                                               ["query": query, "fmt": "json", "limit": "25"], musicBrainz: true)
            else { continue }
            let rows = MusicParser.array(result[resource + "s"])
            let id = Self.matchingGroup(rows, title: title, artist: artist, kind: kind)
            if let id { resolvedGroups[key] = id }
            return id
        }
        try Task.checkCancellation()
        throw LibraryFailure.metadataUnavailable
    }

    private func json(_ base: String, _ query: [String: String], musicBrainz: Bool = false) async throws -> MusicObject {
        guard var url = URLComponents(string: base) else { throw MusicError.network }
        url.queryItems = query.sorted(by: { $0.key < $1.key }).map { URLQueryItem(name: $0.key, value: $0.value) }
        guard let endpoint = url.url else { throw MusicError.network }
        if musicBrainz {
            let delay = 1.15 - Date().timeIntervalSince(lastMusicBrainzRequest)
            if delay > 0 { try await Task.sleep(for: .seconds(delay)) }
            lastMusicBrainzRequest = Date()
        }
        var request = URLRequest(url: endpoint, timeoutInterval: 10)
        request.setValue(AppIdentity.userAgent, forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              let value = try JSONSerialization.jsonObject(with: data) as? MusicObject else { throw MusicError.parse }
        return value
    }

    func info(for artist: MusicItem, language: AppLanguage) async -> MusicArtistInfo? {
        guard artist.kind == .artist, artist.id.hasPrefix("UC"),
              artist.id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else { return nil }
        let key = artist.id + "-" + language.rawValue
        if let saved = memory[key] { return saved }
        let file = directory.appendingPathComponent(key + ".json")
        if let data = try? Data(contentsOf: file),
           let saved = try? JSONDecoder().decode(MusicArtistInfo.self, from: data),
           let date = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
           Date().timeIntervalSince(date) < 14 * 86400 {
            memory[key] = saved
            return saved
        }
        do {
            let name = artist.title.replacingOccurrences(of: String(UnicodeScalar(34)), with: "")
            let search = try await json("https://musicbrainz.org/ws/2/artist/", ["query": "artist:" + String(UnicodeScalar(34)) + name + String(UnicodeScalar(34)), "fmt": "json", "limit": "10"], musicBrainz: true)
            let exact = MusicParser.array(search["artists"]).filter {
                MusicCatalogMatch.normalize(MusicParser.string($0["name"]) ?? "") == MusicCatalogMatch.normalize(artist.title)
            }
            // Ambiguous names must not attach another artist's biography.
            guard exact.count == 1, let candidate = exact.first,
                  let id = MusicParser.string(candidate["id"]), UUID(uuidString: id) != nil else { return nil }
            let record = try await json("https://musicbrainz.org/ws/2/artist/" + id,
                ["inc": "url-rels+artist-rels+area-rels+tags", "fmt": "json"], musicBrainz: true)
            let relations = MusicParser.array(record["relations"])
            let location = MusicParser.string(MusicParser.path(record, "begin-area", "name"))
            let country = MusicParser.string(record["country"]).flatMap { language.locale.localizedString(forRegionCode: $0) }
            let origin = [location, country].compactMap { $0 }.joined(separator: ", ")
            let year = MusicParser.string(MusicParser.path(record, "life-span", "begin")).map { String($0.prefix(4)) }
            let genres = MusicParser.array(record["tags"])
                .sorted { ($0["count"] as? Int ?? 0) > ($1["count"] as? Int ?? 0) }
                .compactMap { MusicParser.string($0["name"]) }.prefix(3)
            var seen = Set<String>()
            var members = relations.compactMap { relation -> MusicArtistInfo.Member? in
                guard MusicParser.string(relation["type"]) == "member of band",
                      relation["ended"] as? Bool != true,
                      MusicParser.string(relation["direction"]) == "backward",
                      let memberID = MusicParser.string(MusicParser.path(relation, "artist", "id")),
                      let memberName = MusicParser.string(MusicParser.path(relation, "artist", "name")),
                      seen.insert(memberID).inserted else { return nil }
                let roles = (relation["attributes"] as? [String] ?? []).joined(separator: ", ")
                return .init(id: memberID, name: memberName, role: roles)
            }
            members = Array(members.prefix(20))
            // The MB-to-Wikidata relation provides the identity, not a fuzzy image search.
            if let link = relations.first(where: { MusicParser.string($0["type"]) == "wikidata" }),
               let url = MusicParser.string(MusicParser.path(link, "url", "resource")),
               let qid = URL(string: url)?.lastPathComponent,
               qid.hasPrefix("Q"), qid.dropFirst().allSatisfy(\.isNumber), !members.isEmpty {
                await enrich(&members, band: qid, language: language)
            }
            let info = MusicArtistInfo(name: artist.title, origin: origin.isEmpty ? nil : origin, year: year,
                                      genres: Array(genres), members: members, sourceID: id)
            memory[key] = info
            if let data = try? JSONEncoder().encode(info) {
                try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try? data.write(to: file, options: .atomic)
            }
            return info
        } catch { return nil }
    }

    private func claims(_ entity: MusicObject, _ property: String) -> [Any] {
        MusicParser.array(MusicParser.path(entity, "claims", property)).compactMap {
            MusicParser.path($0, "mainsnak", "datavalue", "value")
        }
    }
    private func enrich(_ members: inout [MusicArtistInfo.Member], band: String, language: AppLanguage) async {
        let api = "https://www.wikidata.org/w/api.php"
        guard let result = try? await json(api, ["action":"wbgetentities", "ids":band, "props":"claims", "format":"json"]),
              let entity = MusicParser.path(result, "entities", band) as? MusicObject else { return }
        let ids = (claims(entity, "P527") + claims(entity, "P463")).compactMap {
            MusicParser.string(MusicParser.object($0)["id"])
        }.filter { $0.hasPrefix("Q") && $0.dropFirst().allSatisfy(\.isNumber) }
        guard !ids.isEmpty,
              let result = try? await json(api, ["action":"wbgetentities", "ids":Array(Set(ids)).prefix(30).joined(separator:"|"),
                  "props":"claims|labels", "languages":"en|" + language.rawValue, "format":"json"]) else { return }
        let entities = MusicParser.object(result["entities"])
        var filenames: [String: String] = [:]
        for (index, member) in members.enumerated() {
            let matches = entities.values.compactMap { $0 as? MusicObject }.filter {
                let names = [MusicParser.string(MusicParser.path($0, "labels", "en", "value")),
                             MusicParser.string(MusicParser.path($0, "labels", language.rawValue, "value"))].compactMap { $0 }
                return names.contains { MusicCatalogMatch.normalize($0) == MusicCatalogMatch.normalize(member.name) }
            }
            guard matches.count == 1, let match = matches.first,
                  let image = claims(match, "P18").first as? String else { continue }
            filenames[String(index)] = "File:" + image
        }
        guard !filenames.isEmpty,
              let result = try? await json("https://commons.wikimedia.org/w/api.php", ["action":"query",
                  "titles":filenames.values.joined(separator:"|"), "prop":"imageinfo", "iiprop":"url|extmetadata",
                  "iiurlwidth":"400", "format":"json"]) else { return }
        let pages = MusicParser.object(MusicParser.path(result,"query","pages"))
        for (key, title) in filenames {
            guard let index = Int(key), members.indices.contains(index),
                  let page = pages.values.compactMap({$0 as? MusicObject}).first(where: {
                      MusicCatalogMatch.normalize(MusicParser.string($0["title"]) ?? "") == MusicCatalogMatch.normalize(title)
                  }), let image = MusicParser.array(page["imageinfo"]).first,
                  let raw = MusicParser.string(image["thumburl"]), let url = URL(string:raw),
                  url.scheme == "https", url.host == "upload.wikimedia.org",
                  let license = MusicParser.string(MusicParser.path(image,"extmetadata","LicenseShortName","value")),
                  let author = MusicParser.string(MusicParser.path(image,"extmetadata","Artist","value")) else { continue }
            let plainAuthor = author.replacingOccurrences(of: "<[^>]*>", with: "", options: .regularExpression)
            members[index].photo = url
            members[index].credit = String(plainAuthor.prefix(100)) + " · " + license + " · Wikimedia Commons"
        }
    }
}

// Profile-local, disposable recommendation snapshot. The Mac is not involved.
enum MusicPersonalShelfCache {
    struct Snapshot: Codable {
        let key: String
        let date: Date
        let items: [MusicItem]
    }
    static let interval: TimeInterval = 6 * 3600
    static func key(sources: [MusicCatalog.Source], accountRevision: Int, browserRevision: Int, language: AppLanguage, excluded: Set<String> = []) -> String {
        let revisions = sources.map { $0.id + ":" + String($0.importedAt.timeIntervalSince1970) }.sorted()
        return MusicCatalog.identifier("taste-v3", (revisions + [String(accountRevision), String(browserRevision), language.rawValue] + excluded.sorted()).joined(separator: "|"))
    }
    private static func file(_ profileID: UUID, directory: URL?) -> URL {
        (directory ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0])
            .appendingPathComponent("music-personal-shelves", isDirectory: true)
            .appendingPathComponent(profileID.uuidString + ".json")
    }
    static func read(_ profileID: UUID, key: String, directory: URL? = nil) -> Snapshot? {
        guard let value = latest(profileID, directory: directory), value.key == key else { return nil }
        return value
    }
    static func latest(_ profileID: UUID, directory: URL? = nil) -> Snapshot? {
        guard let data = try? Data(contentsOf: file(profileID, directory: directory)) else { return nil }
        return try? JSONDecoder().decode(Snapshot.self, from: data)
    }
    static func related(_ profileID: UUID) -> [MusicShelf] {
        let url = file(profileID, directory: nil).appendingPathExtension("related")
        guard let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([MusicShelf].self, from: data)) ?? []
    }
    static func saveRelated(_ shelves: [MusicShelf], profileID: UUID) {
        guard !shelves.isEmpty else { return }
        let url = file(profileID, directory: nil).appendingPathExtension("related")
        let current = related(profileID).filter { old in !shelves.contains { $0.id == old.id } }
        guard let data = try? JSONEncoder().encode(current + shelves) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
    static func save(_ items: [MusicItem], profileID: UUID, key: String, date: Date = Date(), directory: URL? = nil) {
        guard !items.isEmpty else { return }
        let url = file(profileID, directory: directory)
        guard let data = try? JSONEncoder().encode(Snapshot(key: key, date: date, items: items)) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
}
