import Foundation
import SwiftUI

/// Large profile values are stored independently of tvOS's preferences database.
enum MusicProfileFiles {
    private static let lock = NSLock()
    private static let memory: NSCache<NSString, AnyObject> = {
        let cache = NSCache<NSString, AnyObject>()
        cache.totalCostLimit = 16 * 1_024 * 1_024
        return cache
    }()
    private static let prefixes = [
        "music.library.v1.", "music.account.snapshot.v1.", "music.recent.v1.",
        "music.album.added.", "music.verified-playlists.", "music.releases.firstSeen.v1.", "music.localLikes."
    ]
    private static let directories = [FileManager.SearchPathDirectory.applicationSupportDirectory, .cachesDirectory]
        .compactMap { FileManager.default.urls(for: $0, in: .userDomainMask).first }
        .map { $0.appendingPathComponent("music-profile-data", isDirectory: true) }

    static func migrate() {
        lock.lock()
        defer { lock.unlock() }
        let defaults = UserDefaults.standard
        guard let domainName = Bundle.main.bundleIdentifier,
              let saved = defaults.persistentDomain(forName: domainName) else { return }
        var remaining = saved
        var removals: [String] = []
        for (key, previous) in saved where prefixes.contains(where: { key.hasPrefix($0) }) {
            if readFile(key) != nil || writeFile(previous, key: key) {
                remaining.removeValue(forKey: key)
                removals.append(key)
            }
        }
        // A failed write must not leave a rebuildable account snapshot preventing launch.
        // Collections, favorites and play history are never removed for this fallback.
        if let bytes = try? PropertyListSerialization.data(fromPropertyList: remaining, format: .binary, options: 0),
           bytes.count >= 768 * 1_024 {
            for key in remaining.keys.filter({ $0.hasPrefix("music.account.snapshot.v1.") }) {
                remaining.removeValue(forKey: key)
                removals.append(key)
            }
        }
        // Remove keys one by one. `setPersistentDomain` re-sends the whole domain in one
        // message, and tvOS aborts the app (CFPREFERENCES…STORE_TOO_MUCH_DATA) when that
        // message is over the limit — exactly the state this migration exists to repair.
        for key in removals { defaults.removeObject(forKey: key) }
    }

    static func value(for key: String, defaults: UserDefaults = .standard) -> Any? {
        guard defaults === UserDefaults.standard else { return defaults.object(forKey: key) }
        lock.lock()
        defer { lock.unlock() }
        return readFile(key) ?? defaults.object(forKey: key)
    }

    static func set(_ value: Any, for key: String, defaults: UserDefaults = .standard) {
        guard defaults === UserDefaults.standard else { defaults.set(value, forKey: key); return }
        lock.lock()
        defer { lock.unlock() }
        guard writeFile(value, key: key) else { return }
        if defaults.object(forKey: key) != nil { defaults.removeObject(forKey: key) }
        if key.hasPrefix("music.library.v1.") || key.hasPrefix("music.localLikes.") ||
            (key.hasPrefix("music.recent.v1.") && !key.hasSuffix(".albumCounts")) {
            let revision = revisionKey(key)
            defaults.set(defaults.integer(forKey: revision) &+ 1, forKey: revision)
        }
    }

    static func remove(_ key: String) {
        lock.lock()
        defer { lock.unlock() }
        for url in paths(key) where FileManager.default.fileExists(atPath: url.path) {
            guard (try? FileManager.default.removeItem(at: url)) != nil else { return }
        }
        memory.removeObject(forKey: key as NSString)
        UserDefaults.standard.removeObject(forKey: key)
    }

    static func revisionKey(_ key: String) -> String { "cine.fileRevision." + key }

    private static func paths(_ key: String) -> [URL] {
        directories.map { $0.appendingPathComponent(key + ".plist") }
    }

    private static func readFile(_ key: String) -> Any? {
        if let value = memory.object(forKey: key as NSString) { return value }
        let candidates = paths(key).compactMap { url -> (URL, Date)? in
            guard let date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate else { return nil }
            return (url, date)
        }.sorted { $0.1 > $1.1 }
        for (url, _) in candidates {
            guard let data = try? Data(contentsOf: url),
                  let document = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
                  let value = (document as? [String: Any])?["value"] else { continue }
            memory.setObject(value as AnyObject, forKey: key as NSString, cost: data.count)
            return value
        }
        return nil
    }

    private static func writeFile(_ value: Any, key: String) -> Bool {
        guard let bytes = try? PropertyListSerialization.data(fromPropertyList: ["value": value], format: .binary, options: 0) else { return false }
        for url in paths(key) {
            do {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try bytes.write(to: url, options: .atomic)
                memory.setObject(value as AnyObject, forKey: key as NSString, cost: bytes.count)
                return true
            } catch { continue }
        }
        return false
    }
}

@propertyWrapper
struct MusicProfileValue<Value>: DynamicProperty {
    private let key: String
    private let fallback: Value
    @AppStorage private var revision: Int

    init(_ key: String, fallback: Value) {
        self.key = key
        self.fallback = fallback
        _revision = AppStorage(wrappedValue: 0, MusicProfileFiles.revisionKey(key))
    }

    var wrappedValue: Value {
        get {
            _ = revision
            return MusicProfileFiles.value(for: key) as? Value ?? fallback
        }
        nonmutating set { MusicProfileFiles.set(newValue, for: key) }
    }
}

struct MusicLocalPlaylist: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var tracks: [MusicItem] = []
}

struct MusicLocalLibrary: Codable, Equatable {
    var favorites: [MusicItem] = []
    var albums: [MusicItem] = []
    var artists: [MusicItem] = []
    var playlists: [MusicLocalPlaylist] = []
    var hiddenIDs: Set<String> = []
    var excludedArtists: Set<String> = []

    static func key(_ profileID: UUID) -> String { "music.library.v1." + profileID.uuidString }
    init() {}
    private enum CodingKeys: String, CodingKey { case favorites, albums, artists, playlists, hiddenIDs, excludedArtists }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        favorites = try c.decodeIfPresent([MusicItem].self, forKey: .favorites) ?? []
        albums = try c.decodeIfPresent([MusicItem].self, forKey: .albums) ?? []
        artists = try c.decodeIfPresent([MusicItem].self, forKey: .artists) ?? []
        playlists = try c.decodeIfPresent([MusicLocalPlaylist].self, forKey: .playlists) ?? []
        hiddenIDs = try c.decodeIfPresent(Set<String>.self, forKey: .hiddenIDs) ?? []
        excludedArtists = try c.decodeIfPresent(Set<String>.self, forKey: .excludedArtists) ?? []
    }
    func isHidden(_ item: MusicItem) -> Bool {
        hiddenIDs.contains(item.id) || item.album?.id.map { hiddenIDs.contains($0) } == true || excludesArtist(item)
    }
    func excludesArtist(_ item: MusicItem) -> Bool {
        guard !excludedArtists.isEmpty, item.kind != .playlist, item.kind != .station else { return false }
        let names = item.kind == .artist ? [item.title] : item.artists.map(\.name) + [MusicCatalogMatch.artist(item)]
        return names.contains { excludedArtists.contains(MusicCatalogMatch.normalize($0)) }
    }
    static func forProfile(_ profileID: UUID, data: Data? = nil) -> Self {
        var value = Self(data: data ?? (MusicProfileFiles.value(for: key(profileID)) as? Data) ?? Data())
        let defaultsKey = "music.excluded-artists.v1." + profileID.uuidString
        var names = Set(UserDefaults.standard.stringArray(forKey: defaultsKey) ?? [])
        let file = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("music-exclusions", isDirectory: true)
            .appendingPathComponent(profileID.uuidString + ".json")
        if let bytes = try? Data(contentsOf: file), let list = try? JSONDecoder().decode([String].self, from: bytes) {
            let previous = names
            names.formUnion(list.map(MusicCatalogMatch.normalize).filter { !$0.isEmpty })
            if names != previous { UserDefaults.standard.set(names.sorted(), forKey: defaultsKey) }
            try? FileManager.default.removeItem(at: file)
        }
        value.excludedArtists.formUnion(names)
        return value
    }
    func visible(_ items: [MusicItem]) -> [MusicItem] {
        items.filter { !isHidden($0) }
    }
    mutating func hide(_ item: MusicItem) {
        hiddenIDs.insert(item.id)
    }
    func isSaved(_ item: MusicItem) -> Bool {
        if item.kind == .artist { return artists.contains { $0.id == item.id } }
        if item.kind == .album || item.kind == .single { return albums.contains { $0.id == item.id } }
        return favorites.contains { $0.id == item.id }
    }
    mutating func toggleSaved(_ item: MusicItem) {
        if item.kind == .artist {
            if artists.contains(where: { $0.id == item.id }) { artists.removeAll { $0.id == item.id } }
            else { artists.insert(item, at: 0) }
        } else if item.kind == .album || item.kind == .single { toggleAlbum(item) }
        else if item.kind == .song || item.kind == .video { toggleFavorite(item) }
    }
    mutating func toggleAlbum(_ item: MusicItem) {
        if albums.contains(where: { $0.id == item.id }) { albums.removeAll { $0.id == item.id } }
        else { albums.insert(item, at: 0) }
    }
    /// Reads both zlib-compressed collections and older plain JSON.
    init(data: Data) {
        if let cached = MusicLocalLibraryCodec.cached(data) { self = cached; return }
        let json = data.first == UInt8(ascii: "{") ? data : ((try? (data as NSData).decompressed(using: .zlib)) as Data?) ?? data
        let value = (try? JSONDecoder().decode(Self.self, from: json)) ?? Self()
        MusicLocalLibraryCodec.remember(data, value)
        self = value
    }
    var data: Data {
        guard let json = try? JSONEncoder().encode(self) else { return Data() }
        let packed = ((try? (json as NSData).compressed(using: .zlib)) as Data?) ?? json
        MusicLocalLibraryCodec.remember(packed, self)
        return packed
    }

    mutating func toggleFavorite(_ item: MusicItem) {
        if favorites.contains(where: { $0.id == item.id }) { favorites.removeAll { $0.id == item.id } }
        else { favorites.insert(item, at: 0) }
    }
    mutating func addFavorites(_ items: [MusicItem]) {
        var ids = Set(favorites.map(\.id))
        let new = items.filter { ($0.kind == .song || $0.kind == .video) && ids.insert($0.id).inserted }
        favorites.insert(contentsOf: new, at: 0)
    }
    @discardableResult mutating func createPlaylist(_ name: String, track: MusicItem? = nil) -> UUID? {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return nil }
        let playlist = MusicLocalPlaylist(name: title, tracks: track.map { [$0] } ?? [])
        playlists.append(playlist)
        return playlist.id
    }
    mutating func add(_ item: MusicItem, to id: UUID) {
        guard let index = playlists.firstIndex(where: { $0.id == id }),
              !playlists[index].tracks.contains(where: { $0.id == item.id }) else { return }
        playlists[index].tracks.append(item)
    }
}

/// Views rebuild the library from the same stored bytes many times per frame;
/// decode each distinct blob once.
enum MusicLocalLibraryCodec {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var last: (Data, MusicLocalLibrary)?

    static func cached(_ data: Data) -> MusicLocalLibrary? {
        lock.lock(); defer { lock.unlock() }
        guard let last, last.0 == data else { return nil }
        return last.1
    }

    static func remember(_ data: Data, _ value: MusicLocalLibrary) {
        lock.lock(); defer { lock.unlock() }
        last = (data, value)
    }
}
