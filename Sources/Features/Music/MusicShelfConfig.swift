import Foundation

/// One row of the Music feed. The profile's array order is the feed order;
/// disabled rows are not rendered and their data is not requested.
enum MusicShelfKind: Codable, Hashable, Sendable {
    case newThisWeek, likes, mixes, recent, playlists, artists, moods, myMusic, youtube, charts, appleLibrary, recentAlbums, frequentAlbums, forgotten
    case discoveryTracks, discoveryAlbums, discoveryArtists
    case custom(query: String, tracksOnly: Bool)
    /// A ready-made genre shelf (off by default), keyed by `MusicGenre.id`.
    case genre(String)
}

/// Ready-made genre shelves: the user only switches them on in Settings.
struct MusicGenre: Hashable, Sendable {
    let id: String
    let title: String
    let query: String

    static let all: [MusicGenre] = [
        .init(id: "electronic", title: "Electronic", query: "electronic music"),
        .init(id: "pop", title: "Pop", query: "pop hits"),
        .init(id: "rock", title: "Rock", query: "rock"),
        .init(id: "hiphop", title: "Hip-Hop", query: "hip hop"),
        .init(id: "rnb", title: "R&B & Soul", query: "r&b soul"),
        .init(id: "jazz", title: "Jazz", query: "jazz"),
        .init(id: "classical", title: "Classical", query: "classical music"),
        .init(id: "metal", title: "Metal", query: "metal"),
        .init(id: "indie", title: "Indie & Alternative", query: "indie alternative"),
        .init(id: "house", title: "House", query: "house music"),
        .init(id: "techno", title: "Techno", query: "techno"),
        .init(id: "ambient", title: "Ambient", query: "ambient"),
        .init(id: "lofi", title: "Lo-fi", query: "lofi"),
        .init(id: "latin", title: "Latin", query: "latin hits"),
        .init(id: "funk", title: "Funk & Disco", query: "funk disco"),
        .init(id: "blues", title: "Blues", query: "blues"),
        .init(id: "country", title: "Country music", query: "country"),
        .init(id: "reggae", title: "Reggae", query: "reggae"),
        .init(id: "kpop", title: "K-Pop", query: "k-pop"),
        .init(id: "soundtracks", title: "Soundtracks", query: "film soundtracks"),
        .init(id: "russian", title: "Russian music", query: "русская музыка")
    ]

    static func named(_ id: String) -> MusicGenre? { all.first { $0.id == id } }
}

enum MusicShelfContent: String, CaseIterable, Codable, Sendable {
    case mixed = "Playlists and albums", tracks = "Songs", albums = "Albums", artists = "Artists", playlists = "Playlists"
}

struct MusicShelfConfig: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var kind: MusicShelfKind
    var enabled: Bool
    var content: MusicShelfContent? = nil

    var category: String {
        switch kind {
        case .mixes, .discoveryTracks, .discoveryAlbums, .discoveryArtists, .youtube: return L("Mixes and discovery")
        case .newThisWeek: return L("New Releases")
        case .recent, .frequentAlbums, .forgotten: return L("Listening history")
        case .artists, .recentAlbums: return L("Artists and albums")
        case .moods: return L("Moods")
        case .genre: return L("Genre")
        case .charts: return L("Charts")
        case .custom: return L("Custom")
        default: return L("Music Library")
        }
    }

    var isCustom: Bool { if case .custom = kind { return true }; return false }
    var genreID: String? { if case .genre(let id) = kind { return id }; return nil }

    var title: String {
        switch kind {
        case .newThisWeek: return L("New this week")
        case .likes: return L("Liked music")
        case .mixes: return L("Mixes for you")
        case .discoveryTracks: return L("Discover new tracks")
        case .discoveryAlbums: return L("Albums for you")
        case .discoveryArtists: return L("Similar to your artists")
        case .recent: return L("Recently played")
        case .playlists: return L("Your playlists")
        case .artists: return L("Your artists")
        case .moods: return L("Moods & Genres")
        case .myMusic: return L("My music")
        case .appleLibrary: return L("Music Library")
        case .recentAlbums: return L("Recently added to the library")
        case .frequentAlbums: return L("Most played albums")
        case .forgotten: return L("Forgotten favorites")
        case .youtube: return L("From YouTube Music")
        case .charts: return L("Charts")
        case .custom(let query, _): return MusicShelfStore.displayTitle(query)
        case .genre(let id): return L(MusicGenre.named(id)?.title ?? id)
        }
    }

    static func builtIn(_ kind: MusicShelfKind, enabled: Bool = true) -> MusicShelfConfig {
        MusicShelfConfig(id: MusicShelfStore.builtInID(kind), kind: kind, enabled: enabled)
    }
}

enum MusicShelfStore {
    static func key(_ profileID: UUID) -> String { "music.shelves.v1." + profileID.uuidString }
    private static func verifiedPlaylistKey(_ profileID: UUID, revision: Int) -> String {
        "music.verified-playlists." + profileID.uuidString + "." + String(revision)
    }
    static func verifiedPlaylistIDs(_ profileID: UUID, revision: Int) -> Set<String> {
        Set(MusicProfileFiles.value(for: verifiedPlaylistKey(profileID, revision: revision)) as? [String] ?? [])
    }
    static func saveVerifiedPlaylists(_ ids: Set<String>, profileID: UUID, revision: Int) {
        MusicProfileFiles.set(ids.sorted(), for: verifiedPlaylistKey(profileID, revision: revision))
    }
    static func recentKey(_ profileID: UUID) -> String { "music.recent.v1." + profileID.uuidString }
    static func releaseLedgerKey(_ profileID: UUID) -> String { "music.releases.firstSeen.v1." + profileID.uuidString }

    /// The approved Music home: banner + more new releases, recently played,
    /// mixes, your artists, recently added, not played for a while, similar
    /// artists, moods. Everything else stays available in Settings, switched off.
    static let defaults: [MusicShelfConfig] = [
        // Board Main, with «Moods & Genres» raised under the mixes (29.11).
        .builtIn(.newThisWeek), .builtIn(.recent), .builtIn(.mixes), .builtIn(.moods), .builtIn(.artists),
        .builtIn(.recentAlbums), .builtIn(.forgotten), .builtIn(.discoveryArtists),
        .builtIn(.likes, enabled: false), .builtIn(.playlists, enabled: false), .builtIn(.discoveryAlbums, enabled: false),
        .builtIn(.discoveryTracks, enabled: false), .builtIn(.frequentAlbums, enabled: false),
        .builtIn(.appleLibrary, enabled: false), .builtIn(.youtube, enabled: false), .builtIn(.myMusic, enabled: false),
        .builtIn(.charts, enabled: false)
    ] + MusicGenre.all.map { .builtIn(.genre($0.id), enabled: false) }

    private static func layoutKey(_ profileID: UUID) -> String { "music.shelves.layout3." + profileID.uuidString }
    /// One-time move of a saved shelf list to the approved layout. Custom
    /// shelves and switched-on genres are kept, after the built-in rows.
    static func migrateToApprovedLayout(_ profileID: UUID, defaults store: UserDefaults = .standard) {
        guard !store.bool(forKey: layoutKey(profileID)) else { return }
        store.set(true, forKey: layoutKey(profileID))
        guard let data = store.data(forKey: key(profileID)), !data.isEmpty,
              let saved = try? JSONDecoder().decode([MusicShelfConfig].self, from: data) else { return }
        let extra = saved.filter { $0.isCustom || ($0.genreID != nil && $0.enabled) }
        let extraIDs = Set(extra.map(\.id))
        let builtIns = defaults.filter { !extraIDs.contains($0.id) }
        let custom = extra.filter(\.isCustom)
        let genres = extra.filter { $0.genreID != nil }
        let main = builtIns.prefix { $0.enabled }
        let rest = builtIns.dropFirst(main.count)
        store.set(encode(Array(main) + genres + custom + Array(rest)), forKey: key(profileID))
    }

    static func builtInID(_ kind: MusicShelfKind) -> String {
        switch kind {
        case .newThisWeek: return "newThisWeek"
        case .likes: return "likes"
        case .mixes: return "mixes"
        case .discoveryTracks: return "discoveryTracks"
        case .discoveryAlbums: return "discoveryAlbums"
        case .discoveryArtists: return "discoveryArtists"
        case .recent: return "recent"
        case .playlists: return "playlists"
        case .artists: return "artists"
        case .moods: return "moods"
        case .myMusic: return "myMusic"
        case .appleLibrary: return "appleLibrary"
        case .recentAlbums: return "recentAlbums"
        case .frequentAlbums: return "frequentAlbums"
        case .forgotten: return "forgotten"
        case .youtube: return "youtube"
        case .charts: return "charts"
        case .custom: return "custom." + UUID().uuidString
        case .genre(let id): return "genre." + id
        }
    }

    /// Saved order, or the defaults. Built-in rows added in later versions are
    /// appended so an old saved list never hides a new shelf.
    static func decode(_ data: Data) -> [MusicShelfConfig] {
        guard !data.isEmpty, let saved = try? JSONDecoder().decode([MusicShelfConfig].self, from: data), !saved.isEmpty else {
            return defaults
        }
        var seen = Set<String>()
        var result = saved.filter { seen.insert($0.id).inserted }
        let mixesDisabled = saved.first { $0.kind == .mixes }?.enabled == false
        for var shelf in defaults where !seen.contains(shelf.id) {
            if mixesDisabled, [.discoveryTracks, .discoveryAlbums, .discoveryArtists].contains(shelf.kind) {
                shelf.enabled = false
            }
            result.append(shelf)
        }
        return result
    }

    static func encode(_ shelves: [MusicShelfConfig]) -> Data {
        (try? JSONEncoder().encode(shelves)) ?? Data()
    }

    static func load(_ profileID: UUID) -> [MusicShelfConfig] {
        decode(UserDefaults.standard.data(forKey: key(profileID)) ?? Data())
    }

    static func save(_ shelves: [MusicShelfConfig], profileID: UUID) {
        UserDefaults.standard.set(encode(shelves), forKey: key(profileID))
    }

    static func custom(query: String, tracksOnly: Bool, content: MusicShelfContent? = nil) -> MusicShelfConfig? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return MusicShelfConfig(id: "custom." + UUID().uuidString, kind: .custom(query: trimmed, tracksOnly: tracksOnly), enabled: true, content: content)
    }

    static func displayTitle(_ query: String) -> String {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.first else { return trimmed }
        return first.uppercased() + trimmed.dropFirst()
    }

    static func move(_ shelves: inout [MusicShelfConfig], id: String, by offset: Int) {
        guard let index = shelves.firstIndex(where: { $0.id == id }) else { return }
        let target = index + offset
        guard shelves.indices.contains(target) else { return }
        shelves.swapAt(index, target)
    }

    /// Genre suggestions for the custom shelf editor.
    static let suggestions = ["Techno", "Modern classical", "Ambient", "Jazz", "Lo-fi", "Drum & bass", "Post-rock", "Experimental electronic"]
}

/// YouTube gives release years only. Remember when each release was first seen
/// so «New this week» really means the last seven days.
enum MusicReleaseLedger {
    static func filter(_ releases: [MusicItem], profileID: UUID, now: Date = Date(), defaults: UserDefaults = .standard) -> [MusicItem] {
        let key = MusicShelfStore.releaseLedgerKey(profileID)
        var ledger = (MusicProfileFiles.value(for: key, defaults: defaults) as? [String: Double]) ?? [:]
        let firstRun = ledger.isEmpty
        let stamp = now.timeIntervalSince1970
        var changed = false
        for item in releases where ledger[item.id] == nil {
            ledger[item.id] = stamp
            changed = true
        }
        // Forget entries older than 90 days to keep the store small.
        let cutoff = stamp - 90 * 86_400
        let current = Set(releases.map(\.id))
        let pruned = ledger.filter { entry in entry.value >= cutoff || current.contains(entry.key) }
        if pruned.count != ledger.count { ledger = pruned; changed = true }
        if changed { MusicProfileFiles.set(ledger, for: key, defaults: defaults) }
        if firstRun { return releases }
        let window = stamp - Double(MusicDiscovery.releaseWindowDays) * 86_400
        let fresh = releases.filter { (ledger[$0.id] ?? stamp) >= window }
        return fresh
    }
}

/// Recently played tracks per profile, written by the player.
enum MusicRecentHistory {
    static func read(_ key: String, defaults: UserDefaults = .standard) -> [MusicItem] {
        guard let data = MusicProfileFiles.value(for: key, defaults: defaults) as? Data else { return [] }
        return (try? JSONDecoder().decode([MusicItem].self, from: data)) ?? []
    }

    static func record(_ item: MusicItem, key: String, defaults: UserDefaults = .standard) {
        guard item.kind == .song || item.kind == .video else { return }
        var items = read(key, defaults: defaults)
        let previous = items.first(where: { $0.id == item.id })
        let clean = MusicCatalogMatch.cleanMetadata(item)
        let value = previous.map { MusicCatalogMatch.metadata($0, cover: clean) }
        items.removeAll { $0.id == item.id }
        items.insert(value ?? clean, at: 0)
        if items.count > 60 { items.removeLast(items.count - 60) }
        if let data = try? JSONEncoder().encode(items) { MusicProfileFiles.set(data, for: key, defaults: defaults) }
    }

    @MainActor static func repair(_ item: MusicItem, key: String) {
        var items = read(key)
        guard let index = items.firstIndex(where: { $0.id == item.id }) else { return }
        let updated = MusicCatalogMatch.metadata(items[index], cover: item)
        guard updated != items[index] else { return }
        items[index] = updated
        guard let data = try? JSONEncoder().encode(items) else { return }
        MusicProfileFiles.set(data, for: key)
    }

    static func needsRepair(_ item: MusicItem) -> Bool {
        guard !MusicCatalog.isCatalog(item), !MusicServerLibrary.isDisk(item) else { return false }
        return item.artists.allSatisfy { !MusicCatalogMatch.isArtistName($0.name) } || item.album == nil || item.thumbnail == nil
    }
}


// First observed in CINÉ, not the release date or an invented historical save date.
// Count successful playback starts, rather than counting a queued or failed track.
enum MusicAlbumActivity {
    static func albumKey(_ title: String, _ artist: String) -> String {
        MusicCatalog.key(title, artist)
    }
    static func recent(_ albums: [MusicItem], profileID: UUID, now: Date = Date(), defaults: UserDefaults = .standard) -> [MusicItem] {
        let key = "music.album.added." + profileID.uuidString
        guard !albums.isEmpty else { return [] }
        let previous = MusicProfileFiles.value(for: key, defaults: defaults) as? [String: Double] ?? [:]
        var dates = previous
        let stamp = now.timeIntervalSince1970
        for album in albums where dates[album.id] == nil { dates[album.id] = stamp }
        let current = Set(albums.map(\.id))
        dates = dates.filter { current.contains($0.key) }
        if dates != previous { MusicProfileFiles.set(dates, for: key, defaults: defaults) }
        return albums.sorted { (dates[$0.id] ?? 0) > (dates[$1.id] ?? 0) }
    }
    static func record(_ item: MusicItem, historyKey: String, defaults: UserDefaults = .standard) {
        guard let album = item.album, !album.title.isEmpty else { return }
        let key = historyKey + ".albumCounts"
        var counts = MusicProfileFiles.value(for: key, defaults: defaults) as? [String: Int] ?? [:]
        let id = album.id ?? albumKey(album.title, MusicCatalogMatch.artist(item))
        counts[id, default: 0] += 1
        let name = albumKey(album.title, MusicCatalogMatch.artist(item))
        if id != name { counts[name, default: 0] += 1 }
        MusicProfileFiles.set(counts, for: key, defaults: defaults)
    }
    static func frequent(_ albums: [MusicItem], profileID: UUID, defaults: UserDefaults = .standard) -> [MusicItem] {
        let counts = MusicProfileFiles.value(for: MusicShelfStore.recentKey(profileID) + ".albumCounts", defaults: defaults) as? [String: Int] ?? [:]
        func score(_ album: MusicItem) -> Int {
            max(counts[album.id] ?? 0, counts[albumKey(album.title, MusicCatalogMatch.artist(album))] ?? 0)
        }
        return albums.filter { score($0) > 0 }.sorted { score($0) > score($1) }
    }
}

/// What the large banner at the top of Music shows (Settings › Music › Music Banner).
/// Stored per profile in the music profile files, never in UserDefaults.
enum MusicBannerSource: String, CaseIterable, Hashable {
    case releases, added, recent, mixes

    static func key(_ profileID: UUID) -> String { "music.banner.v1." + profileID.uuidString }

    var title: String {
        switch self {
        case .releases: L("New releases from your artists")
        case .added: L("Recently added to library")
        case .recent: L("Recently played")
        case .mixes: L("Mixes for you")
        }
    }

    var symbol: String {
        switch self {
        case .releases: "sparkles"
        case .added: "plus.square.on.square"
        case .recent: "clock.arrow.circlepath"
        case .mixes: "dial.medium"
        }
    }
}
