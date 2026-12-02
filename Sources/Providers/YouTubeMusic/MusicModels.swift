import Foundation

enum MusicItemKind: String, Codable, Hashable { case song, video, album, single, playlist, artist, station }
struct MusicArtistRef: Codable, Hashable { let id: String?; let name: String }
struct MusicAlbumRef: Codable, Hashable { let id: String?; let title: String }
struct MusicItem: Identifiable, Codable, Hashable {
    let id: String
    let kind: MusicItemKind
    let title: String
    let subtitle: String
    let artists: [MusicArtistRef]
    let album: MusicAlbumRef?
    let thumbnail: URL?
    let duration: TimeInterval?
    let explicit: Bool
    let playlistId: String?
    var musicVideoType: String? = nil

    /// A track without its own picture borrows the album cover (never a placeholder).
    func withArtwork(from album: MusicItem) -> MusicItem {
        guard thumbnail == nil, let cover = album.thumbnail else { return self }
        var copy = MusicItem(id: id, kind: kind, title: title, subtitle: subtitle, artists: artists,
                             album: self.album ?? MusicAlbumRef(id: album.id, title: album.title),
                             thumbnail: cover, duration: duration, explicit: explicit, playlistId: playlistId)
        copy.musicVideoType = musicVideoType
        return copy
    }

    var destination: MusicDestination? {
        switch kind {
        case .album, .single: return .album(id)
        case .playlist: return .playlist(id)
        case .artist: return .artist(id)
        default: return nil
        }
    }

    func artwork(size: Int) -> URL? {
        guard let thumbnail, var parts = URLComponents(url: thumbnail, resolvingAgainstBaseURL: false) else { return nil }
        switch parts.host?.lowercased() {
        case "lh3.googleusercontent.com", "yt3.ggpht.com", "yt3.googleusercontent.com":
            // Remove an existing Google image size suffix, not an arbitrary part
            // of the image identifier. Leave unknown formats untouched.
            let dimension = max(1, size)
            let pattern = #"=(?:w\d+-h\d+|s\d+)(?:-[^/]+)?$"#
            if parts.path.range(of: pattern, options: .regularExpression) != nil {
                parts.path = parts.path.replacingOccurrences(of: pattern, with: "=w\(dimension)-h\(dimension)-l90-rj", options: .regularExpression)
            } else if !parts.path.contains("=") {
                parts.path += "=w\(dimension)-h\(dimension)-l90-rj"
            } else { return thumbnail }
        case "i.ytimg.com":
            let segments = parts.path.split(separator: "/")
            guard segments.count >= 3, segments[0] == "vi" else { return thumbnail }
            parts.path = "/vi/\(segments[1])/\(size <= 480 ? "hqdefault.jpg" : "maxresdefault.jpg")"
        default: return thumbnail
        }
        return parts.url ?? thumbnail
    }
}
enum MusicDestination: Hashable, Codable { case album(String), playlist(String), artist(String), mood(title: String, params: String) }
enum MusicSearchFilter: String, CaseIterable { case all, songs, videos, albums, artists, playlists }
enum MusicShelfStyle: String, Codable { case cards, songsGrid, chart, moods, artists, videos }
struct MusicShelf: Identifiable, Codable, Equatable {
    let id: String
    let title: String
    let subtitle: String?
    let style: MusicShelfStyle
    var items: [MusicItem]
    let moods: [MusicMood]
    let more: MusicDestination?
    var sourceBrowseID: String? = nil
    var moreParams: String? = nil
    var isCountryPopularity = false
}
struct MusicMood: Identifiable, Hashable, Codable { let id: String; let title: String; let color: UInt32?; let params: String }
struct MusicFeed { let shelves: [MusicShelf]; let continuation: String? }
struct MusicCollectionPage {
    let item: MusicItem
    let description: String?
    let year: String?
    let trackCount: Int?
    let totalDuration: String?
    let tracks: [MusicItem]
    let continuation: String?
}
struct MusicArtistPage {
    let artist: MusicItem
    let banner: URL?
    let subscribers: String?
    let radioPlaylistId: String?
    let shuffleTarget: String?
    let shelves: [MusicShelf]
    var radioVideoId: String? = nil
    var description: String? = nil

    var topTracks: [MusicItem] {
        ownTracks(shelves.filter { $0.style == .songsGrid }.flatMap(\.items))
    }

    func ownTracks(_ items: [MusicItem]) -> [MusicItem] {
        var seen = Set<String>()
        return items.filter {
            ($0.kind == .song || $0.kind == .video) &&
            $0.artists.contains { $0.id == artist.id || MusicCatalogMatch.normalize($0.name) == MusicCatalogMatch.normalize(artist.title) } &&
            seen.insert($0.id).inserted
        }
    }
}
enum MusicError: Error { case network, parse, unplayable(String), notFound }

// Account-specific snapshot: no authorization tokens, cookies or public Home.
struct MusicAccountSnapshot: Codable {
    var revision: Int
    var fetchedAt: Date
    var likes: [MusicItem]
    var library: [MusicShelf]
    var home: [MusicShelf]
    var moods: [MusicMood]
    var partial: Bool
    var likesVerifiedByMusic: Bool
    var discovery: MusicDiscoveryResult? = nil

    static func key(_ profileID: UUID) -> String {
        "music.account.snapshot.v1." + profileID.uuidString
    }
    private final class MemoryCache: @unchecked Sendable {
        let lock = NSLock()
        var values: [UUID: MusicAccountSnapshot] = [:]
    }
    private static let memory = MemoryCache()

    static func read(profileID: UUID, revision: Int) -> Self? {
        memory.lock.lock()
        defer { memory.lock.unlock() }
        if let hit = memory.values[profileID], hit.revision == revision { return hit }
        guard let data = MusicProfileFiles.value(for: key(profileID)) as? Data,
              let value = try? JSONDecoder().decode(Self.self, from: data),
              value.revision == revision else { return nil }
        if memory.values.count >= 8 { memory.values.removeAll() }
        memory.values[profileID] = value
        return value
    }
    func save(profileID: UUID) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        Self.memory.lock.lock()
        defer { Self.memory.lock.unlock() }
        if Self.memory.values.count >= 8 { Self.memory.values.removeAll() }
        Self.memory.values[profileID] = self
        MusicProfileFiles.set(data, for: Self.key(profileID))
    }
    static func clear(profileID: UUID) {
        memory.lock.lock()
        defer { memory.lock.unlock() }
        memory.values.removeValue(forKey: profileID)
        MusicProfileFiles.remove(key(profileID))
    }
}
