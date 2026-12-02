import Foundation
import CryptoKit

/// Only music metadata is accepted. Browser credentials never leave the browser.
struct BrowserMusicShelf: Codable {
    let title: String
    let items: [MusicItem]
}

struct BrowserMusicPayload: Codable {
    let version: Int
    let home: [BrowserMusicShelf]
    let likes: [MusicItem]
    let albums: [MusicItem]
    let playlists: [MusicItem]
    let history: [MusicItem]
    let playlistTracks: [String: [MusicItem]]
    let completedPages: [String]

    static let maxBytes = 8 * 1024 * 1024

    var hasPersonalItems: Bool {
        !likes.isEmpty || !albums.isEmpty || !playlists.isEmpty || !history.isEmpty
    }

    var isValid: Bool {
        guard version == 1, hasPersonalItems, home.count <= 100,
              likes.count <= 5000, albums.count <= 5000, playlists.count <= 500,
              history.count <= 5000, playlistTracks.count <= 500,
              completedPages.allSatisfy({ ["home", "likes", "albums", "playlists", "history"].contains($0) }),
              !completedPages.filter({ $0 != "home" }).isEmpty else { return false }
        let playable: Set<MusicItemKind> = [.song, .video]
        guard likes.allSatisfy({ playable.contains($0.kind) }),
              history.allSatisfy({ playable.contains($0.kind) }),
              albums.allSatisfy({ $0.kind == .album || $0.kind == .single }),
              playlists.allSatisfy({ $0.kind == .playlist }),
              playlistTracks.values.allSatisfy({ $0.count <= 5000 && $0.allSatisfy { playable.contains($0.kind) } }),
              playlistTracks.keys.allSatisfy({ Self.validID($0) }),
              home.allSatisfy({ $0.title.count <= 500 && $0.items.count <= 500 }) else { return false }
        let groups = [likes, albums, playlists, history] + home.map(\.items) + Array(playlistTracks.values)
        return groups.allSatisfy { $0.allSatisfy(Self.validItem) }
    }

    private static func validID(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 300 && value.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
        }
    }

    private static func validItem(_ item: MusicItem) -> Bool {
        guard validID(item.id), !item.title.isEmpty, item.title.count <= 500,
              item.subtitle.count <= 1000, item.artists.count <= 30,
              item.artists.allSatisfy({ $0.name.count <= 500 && ($0.id.map(validID) ?? true) }),
              item.album.map({ $0.title.count <= 500 && ($0.id.map(validID) ?? true) }) ?? true,
              item.playlistId.map(validID) ?? true,
              item.duration.map({ $0.isFinite && $0 >= 0 && $0 <= 86400 }) ?? true else { return false }
        if let url = item.thumbnail {
            guard url.scheme == "https", url.user == nil, url.password == nil, let host = url.host?.lowercased(),
                  url.absoluteString.count <= 2000,
                  host == "i.ytimg.com" || host == "i9.ytimg.com" || host == "yt3.ggpht.com" ||
                  host == "yt3.googleusercontent.com" || host == "lh3.googleusercontent.com" else { return false }
        }
        return true
    }

    static func decrypt(_ encrypted: Data, key: SymmetricKey) throws -> Self {
        guard encrypted.count <= maxBytes + 28 else { throw MusicError.parse }
        let box = try AES.GCM.SealedBox(combined: encrypted)
        let data = try AES.GCM.open(box, using: key, authenticating: Data("CINE-MUSIC-IMPORT-v1".utf8))
        guard data.count <= maxBytes else { throw MusicError.parse }
        let result = try JSONDecoder().decode(Self.self, from: data)
        guard result.isValid else { throw MusicError.parse }
        return result
    }
}

struct BrowserMusicSnapshot: Codable {
    let importedAt: Date
    let payload: BrowserMusicPayload

    static func revisionKey(_ profileID: UUID) -> String {
        "music.browser.revision." + profileID.uuidString
    }
    private static func file(_ profileID: UUID) throws -> URL {
        let directory = try FileManager.default.url(for: .cachesDirectory, in: .userDomainMask,
                                                     appropriateFor: nil, create: true)
            .appendingPathComponent("CineMusicBrowser", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appendingPathComponent(profileID.uuidString + ".json")
    }
    static func read(_ profileID: UUID) -> Self? {
        guard let url = try? file(profileID), let data = try? Data(contentsOf: url),
              data.count <= BrowserMusicPayload.maxBytes + 4096,
              let snapshot = try? JSONDecoder().decode(Self.self, from: data), snapshot.payload.isValid else { return nil }
        return snapshot
    }
    func save(_ profileID: UUID) throws {
        guard payload.isValid else { throw MusicError.parse }
        let data = try JSONEncoder().encode(self)
        guard data.count <= BrowserMusicPayload.maxBytes + 4096 else { throw MusicError.parse }
        try data.write(to: Self.file(profileID), options: [.atomic])
        Self.changed(profileID)
    }
    static func clear(_ profileID: UUID) {
        if let url = try? file(profileID) { try? FileManager.default.removeItem(at: url) }
        changed(profileID)
    }
    private static func changed(_ profileID: UUID) {
        let key = revisionKey(profileID)
        UserDefaults.standard.set(UserDefaults.standard.integer(forKey: key) + 1, forKey: key)
    }
}
