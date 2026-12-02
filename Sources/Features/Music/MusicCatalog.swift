import Foundation
import CryptoKit
import Observation

/// An imported file is metadata only. All references are local to its source.
struct MusicCatalog: Codable, Equatable, Sendable {
    struct Album: Codable, Equatable, Identifiable, Sendable {
        var id: String
        var title: String
        var artist: String
        var year: Int?
        var tracks: [String]
    }
    struct Track: Codable, Equatable, Identifiable, Sendable {
        var id: String
        var title: String
        var artist: String
        var album: String?
        var duration: Double?
        var number: Int?
        var loved: Bool
    }
    struct Playlist: Codable, Equatable, Identifiable, Sendable {
        var id: String
        var name: String
        var tracks: [String]
    }
    struct Payload: Codable, Equatable, Sendable {
        var albums: [Album]
        var tracks: [Track]
        var playlists: [Playlist]
        func validate() throws {
            let trackIDs = Set(tracks.map(\.id))
            let albumIDs = Set(albums.map(\.id))
            guard trackIDs.count == tracks.count, albumIDs.count == albums.count,
                  Set(playlists.map(\.id)).count == playlists.count,
                  !trackIDs.contains(""), !albumIDs.contains(""),
                  tracks.allSatisfy({ !$0.title.isEmpty && ($0.album == nil || albumIDs.contains($0.album!)) }),
                  albums.allSatisfy({ $0.tracks.allSatisfy(trackIDs.contains) }),
                  playlists.allSatisfy({ $0.tracks.allSatisfy(trackIDs.contains) }) else {
                throw CatalogError.invalidReferences
            }
        }
    }
    struct Source: Codable, Equatable, Identifiable, Sendable {
        var id: String
        var name: String
        var importedAt: Date
        var service: MusicImportSource?
        var importService: MusicImportSource { service ?? .appleMusic }
        var albums: [Album]
        var tracks: [Track]
        var playlists: [Playlist]
        init(id: String, name: String, payload: Payload, importedAt: Date = Date(), service: MusicImportSource? = nil) {
            self.id = id; self.name = name; self.importedAt = importedAt; self.service = service
            albums = payload.albums; tracks = payload.tracks; playlists = payload.playlists
        }
        var payload: Payload { .init(albums: albums, tracks: tracks, playlists: playlists) }
    }
    enum ImportTarget: Equatable { case add, replace(String) }
    enum CatalogError: LocalizedError {
        case invalidReferences, missingSource
        var errorDescription: String? { self == .missingSource ? L("Collection no longer exists") : L("Invalid music library file") }
    }
    var sources: [Source] = []
    mutating func replace(_ source: Source) {
        sources.removeAll { $0.id == source.id }
        sources.append(source)
    }
    mutating func importPayload(_ payload: Payload, name: String, service: MusicImportSource, target: ImportTarget) throws {
        try payload.validate()
        let id: String
        switch target {
        case .add: id = "collection:" + UUID().uuidString
        case .replace(let existing):
            guard sources.contains(where: { $0.id == existing && $0.importService == service }) else { throw CatalogError.missingSource }
            id = existing
        }
        replace(.init(id: id, name: name, payload: payload, service: service))
    }
    static func canonical(_ s: String) -> String {
        s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
    static func key(_ parts: String...) -> String {
        parts.map(canonical).joined(separator: "\u{1F}")
    }
    static func identifier(_ kind: String, _ key: String) -> String {
        let digits = Array("0123456789abcdef".utf8)
        let bytes = SHA256.hash(data: Data(key.utf8)).flatMap { [digits[Int($0 >> 4)], digits[Int($0 & 15)]] }
        return "catalog:" + kind + ":" + String(decoding: bytes, as: UTF8.self)
    }
    static func isCatalog(_ item: MusicItem) -> Bool { item.id.hasPrefix("catalog:") }
}

/// Precompute a single index when a source changes, not while scrolling.
struct MusicCatalogIndex {
    var albums: [MusicItem] = []
    var tracks: [MusicItem] = []
    var playlists: [MusicItem] = []
    var artists: [MusicItem] = []
    var liked: [MusicItem] = []
    var collectionTracks: [String: [MusicItem]] = [:]
    var years: [String: Int] = [:]
    var artistAlbums: [String: [MusicItem]] = [:]
    init(_ catalog: MusicCatalog = .init()) {
        var albumByID: [String: MusicItem] = [:], trackByID: [String: MusicItem] = [:]
        var playlistByID: [String: MusicItem] = [:]
        var trackRefs: [String: [String]] = [:], likedIDs = Set<String>()
        var albumOrder: [String] = [], playlistOrder: [String] = [], trackOrder: [String] = []
        for source in catalog.sources.reversed() {
            var aIDs: [String: String] = [:], tIDs: [String: String] = [:]
            for a in source.albums {
                let key = a.title.isEmpty ? source.id + a.id : MusicCatalog.key(a.title, a.artist)
                let id = MusicCatalog.identifier("album", key)
                aIDs[a.id] = id
                if albumByID[id] == nil {
                    albumOrder.append(id)
                    albumByID[id] = Self.item(id: id, kind: .album, title: a.title, artist: a.artist)
                    years[id] = a.year
                }
            }
            for t in source.tracks {
                let album = t.album.flatMap { aIDs[$0] }.flatMap { albumByID[$0] }
                let id = MusicCatalog.identifier("track", MusicCatalog.key(t.title, t.artist, album?.title ?? ""))
                tIDs[t.id] = id
                if trackByID[id] == nil {
                    trackOrder.append(id)
                    trackByID[id] = Self.item(id: id, kind: .song, title: t.title, artist: t.artist,
                                              album: album.map { .init(id: $0.id, title: $0.title) }, duration: t.duration)
                }
                if t.loved { likedIDs.insert(id) }
            }
            for a in source.albums {
                if let id = aIDs[a.id] { trackRefs[id, default: []] += a.tracks.compactMap { tIDs[$0] } }
            }
            for p in source.playlists {
                let id = MusicCatalog.identifier("playlist", MusicCatalog.key(p.name))
                if playlistByID[id] == nil {
                    playlistOrder.append(id)
                    playlistByID[id] = Self.item(id: id, kind: .playlist, title: p.name, artist: source.name)
                }
                trackRefs[id, default: []] += p.tracks.compactMap { tIDs[$0] }
            }
        }
        albums = albumOrder.compactMap { albumByID[$0] }
        tracks = trackOrder.compactMap { trackByID[$0] }
        playlists = playlistOrder.compactMap { playlistByID[$0] }
        liked = tracks.filter { likedIDs.contains($0.id) }
        for (id, refs) in trackRefs {
            var seen = Set<String>()
            collectionTracks[id] = refs.filter { seen.insert($0).inserted }.compactMap { trackByID[$0] }
        }
        // Playlist cards show their size, never the import source identifier.
        playlists = playlists.map { p in
            MusicItem(id: p.id, kind: .playlist, title: p.title, subtitle: L("%d tracks", collectionTracks[p.id]?.count ?? 0),
                      artists: [], album: nil, thumbnail: nil, duration: nil, explicit: false, playlistId: nil)
        }
        var artistByID: [String: MusicItem] = [:]
        for a in albums {
            let artist = a.artists.first?.name ?? a.subtitle
            guard !artist.isEmpty else { continue }
            let id = MusicCatalog.identifier("artist", MusicCatalog.key(artist))
            artistAlbums[id, default: []].append(a)
            if artistByID[id] == nil { artistByID[id] = Self.item(id: id, kind: .artist, title: artist, artist: "") }
        }
        for t in tracks {
            let artist = t.artists.first?.name ?? t.subtitle
            guard !artist.isEmpty else { continue }
            let id = MusicCatalog.identifier("artist", MusicCatalog.key(artist))
            if artistByID[id] == nil { artistByID[id] = Self.item(id: id, kind: .artist, title: artist, artist: "") }
            collectionTracks[id, default: []].append(t)
        }
        artists = artistByID.values.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }
    static func item(id: String, kind: MusicItemKind, title: String, artist: String,
                     album: MusicAlbumRef? = nil, duration: Double? = nil) -> MusicItem {
        .init(id: id, kind: kind, title: title, subtitle: artist,
              artists: artist.isEmpty ? [] : [.init(id: nil, name: artist)],
              album: album, thumbnail: nil, duration: duration, explicit: false, playlistId: nil)
    }
    func page(_ item: MusicItem) -> MusicCollectionPage? {
        guard MusicCatalog.isCatalog(item), let songs = collectionTracks[item.id] else { return nil }
        return .init(item: item, description: nil, year: years[item.id].map(String.init), trackCount: songs.count,
                     totalDuration: nil, tracks: songs, continuation: nil)
    }
}

/// Profile-scoped storage. Atomic writes; never put the collection in defaults.
@MainActor @Observable final class MusicCatalogStore {
    private static var instances: [UUID: MusicCatalogStore] = [:]
    static func shared(_ profileID: UUID) -> MusicCatalogStore {
        if let instance = instances[profileID] { return instance }
        let instance = MusicCatalogStore(profileID: profileID)
        instances[profileID] = instance
        return instance
    }
    private(set) var catalog = MusicCatalog()
    private(set) var index = MusicCatalogIndex()
    private(set) var revision = UUID()
    @ObservationIgnored private let paths: [URL]
    @ObservationIgnored private var artworkTask: Task<Void, Never>?
    @ObservationIgnored private var indexingTask: Task<Void, Never>?
    @ObservationIgnored private var initialLoad: Task<Void, Never>?
    @ObservationIgnored private let warmEnabled: Bool
    init(profileID: UUID, directory: URL? = nil) {
        warmEnabled = directory == nil
        let fm = FileManager.default
        let dirs = directory.map { [$0] } ?? [.applicationSupportDirectory, .cachesDirectory].compactMap {
            fm.urls(for: $0, in: .userDomainMask).first
        }
        paths = dirs.map { $0.appendingPathComponent("music-catalog", isDirectory: true).appendingPathComponent(profileID.uuidString + ".json") }
        if directory != nil {
            load()
        } else {
            let paths = self.paths
            initialLoad = Task { [weak self] in
                let (catalog, index) = await Task.detached(priority: .userInitiated) {
                    let catalog = Self.read(paths)
                    return (catalog, MusicCatalogIndex(catalog))
                }.value
                guard let self, !Task.isCancelled else { return }
                self.initialLoad = nil
                self.publish(catalog, index: index)
            }
        }
    }

    private nonisolated static func read(_ paths: [URL]) -> MusicCatalog {
        for url in paths {
            guard let data = try? Data(contentsOf: url), let value = try? JSONDecoder().decode(MusicCatalog.self, from: data) else { continue }
            return value
        }
        return .init()
    }

    func load() {
        initialLoad?.cancel()
        initialLoad = nil
        indexingTask?.cancel()
        let value = Self.read(paths)
        publish(value, index: MusicCatalogIndex(value))
    }

    private func publish(_ value: MusicCatalog, index: MusicCatalogIndex) {
        catalog = value
        self.index = index
        revision = UUID()
        registerArtworkMetadata()
    }

    func waitForInitialLoad() async {
        await initialLoad?.value
        await indexingTask?.value
    }
    private func registerArtworkMetadata() {
        artworkTask?.cancel()
        guard warmEnabled else { return }
        let current = index
        artworkTask = Task(priority: .utility) {
            await MusicCatalogArtwork.shared.register(current)
        }
    }
    func save(_ value: MusicCatalog) throws {
        for source in value.sources { try source.payload.validate() }
        let data = try JSONEncoder().encode(value)
        var last: Error = CocoaError(.fileWriteUnknown)
        for url in paths {
            do {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: url, options: .atomic)
                // Do not allow a stale primary to shadow a newer fallback.
                for other in paths where other != url {
                    if FileManager.default.fileExists(atPath: other.path) { try? FileManager.default.removeItem(at: other) }
                }
                initialLoad?.cancel()
                initialLoad = nil
                indexingTask?.cancel()
                if warmEnabled {
                    catalog = value
                    indexingTask = Task { [weak self] in
                        let index = await Task.detached(priority: .userInitiated) { MusicCatalogIndex(value) }.value
                        guard let self, !Task.isCancelled else { return }
                        self.publish(value, index: index)
                    }
                } else {
                    publish(value, index: MusicCatalogIndex(value))
                }
                return
            } catch { last = error }
        }
        throw last
    }
    func replace(_ source: MusicCatalog.Source) throws {
        if initialLoad != nil { load() }
        var next = catalog; next.replace(source); try save(next)
    }
    func importPayload(_ payload: MusicCatalog.Payload, name: String, service: MusicImportSource, target: MusicCatalog.ImportTarget) throws {
        if initialLoad != nil { load() }
        var next = catalog
        try next.importPayload(payload, name: name, service: service, target: target)
        try save(next)
    }
    func clear(sourceID: String) throws {
        if initialLoad != nil { load() }
        var next = catalog; next.sources.removeAll { $0.id == sourceID }; try save(next)
    }
    func clear() throws { try save(.init()) }
}
