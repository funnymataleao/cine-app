import Foundation
import Compression

/// Spotify's own data export (spotify.com/account/privacy › Account data):
/// one zip with every playlist (Playlist1.json, Playlist2.json, …) and the
/// liked songs (YourLibrary.json). No login and no user limit.
enum SpotifyExport {
    enum Failure: Error { case notAnExport }

    /// Accepts the zip as Spotify sends it, or one of its JSON files.
    static func collections(from data: Data) throws -> [MusicImportCollection] {
        var files: [(String, Data)] = []
        if data.starts(with: [0x50, 0x4B]) {
            files = try ZipReader.entries(data) { isExportFile($0) }
        } else {
            files = [("upload.json", data)]
        }
        var liked: [MusicImportTrack] = []
        var playlists: [MusicImportCollection] = []
        // Playlist2.json continues Playlist1.json: keep the numeric order.
        for (_, json) in files.sorted(by: { $0.0.localizedStandardCompare($1.0) == .orderedAscending }) {
            guard let root = try? JSONSerialization.jsonObject(with: json) as? [String: Any] else { continue }
            if let list = root["playlists"] as? [[String: Any]] {
                playlists += list.compactMap(playlist)
            }
            if let tracks = root["tracks"] as? [[String: Any]] {
                liked += tracks.compactMap { row in
                    track(title: row["track"], artist: row["artist"], album: row["album"])
                }
            }
        }
        var result: [MusicImportCollection] = []
        if !liked.isEmpty { result.append(MusicImportCollection(name: nil, tracks: liked)) }
        result += playlists.filter { !$0.tracks.isEmpty }
        guard !result.isEmpty else { throw Failure.notAnExport }
        return result
    }

    static func isExportFile(_ path: String) -> Bool {
        let name = (path as NSString).lastPathComponent
        guard name.hasSuffix(".json"), !name.hasPrefix("._") else { return false }
        return name == "YourLibrary.json" || name.hasPrefix("Playlist")
    }

    private static func playlist(_ row: [String: Any]) -> MusicImportCollection? {
        guard let name = (row["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return nil }
        let items = (row["items"] as? [[String: Any]]) ?? []
        let tracks = items.compactMap { item -> MusicImportTrack? in
            guard let track = item["track"] as? [String: Any] else { return nil }
            return self.track(title: track["trackName"], artist: track["artistName"], album: track["albumName"])
        }
        return MusicImportCollection(name: name, tracks: tracks)
    }

    private static func track(title: Any?, artist: Any?, album: Any?) -> MusicImportTrack? {
        guard let title = (title as? String)?.trimmingCharacters(in: .whitespaces), !title.isEmpty,
              let artist = (artist as? String)?.trimmingCharacters(in: .whitespaces), !artist.isEmpty else { return nil }
        let albumName = (album as? String).flatMap { $0.isEmpty ? nil : $0 }
        return MusicImportTrack(title: title, artist: MusicImportCSV.primaryArtist(artist), album: albumName)
    }
}

/// Minimal zip reader (central directory, stored or deflated entries).
enum ZipReader {
    enum Failure: Error { case malformed, unsupported }

    static func entries(_ data: Data, matching include: (String) -> Bool) throws -> [(String, Data)] {
        let bytes = [UInt8](data)
        func u16(_ at: Int) -> Int { Int(bytes[at]) | Int(bytes[at + 1]) << 8 }
        func u32(_ at: Int) -> Int { u16(at) | u16(at + 2) << 16 }
        // End of central directory: last 22…65 557 bytes.
        guard bytes.count >= 22 else { throw Failure.malformed }
        var end = -1
        var cursor = bytes.count - 22
        let floor = max(0, bytes.count - 65_557)
        while cursor >= floor {
            if bytes[cursor] == 0x50, bytes[cursor + 1] == 0x4B, bytes[cursor + 2] == 5, bytes[cursor + 3] == 6 { end = cursor; break }
            cursor -= 1
        }
        guard end >= 0 else { throw Failure.malformed }
        let count = u16(end + 10)
        var position = u32(end + 16)
        var result: [(String, Data)] = []
        for _ in 0..<count {
            guard position + 46 <= bytes.count, u32(position) == 0x02014B50 else { throw Failure.malformed }
            let method = u16(position + 10)
            let compressed = u32(position + 20)
            let size = u32(position + 24)
            let nameLength = u16(position + 28)
            let extraLength = u16(position + 30)
            let commentLength = u16(position + 32)
            let local = u32(position + 42)
            guard position + 46 + nameLength <= bytes.count else { throw Failure.malformed }
            let name = String(decoding: bytes[(position + 46)..<(position + 46 + nameLength)], as: UTF8.self)
            position += 46 + nameLength + extraLength + commentLength
            guard !name.hasSuffix("/"), include(name) else { continue }
            guard local + 30 <= bytes.count, u32(local) == 0x04034B50 else { throw Failure.malformed }
            let start = local + 30 + u16(local + 26) + u16(local + 28)
            guard start + compressed <= bytes.count else { throw Failure.malformed }
            let payload = Array(bytes[start..<(start + compressed)])
            switch method {
            case 0: result.append((name, Data(payload)))
            case 8: result.append((name, try inflate(payload, size: size)))
            default: throw Failure.unsupported
            }
        }
        return result
    }

    /// Raw deflate (COMPRESSION_ZLIB is raw deflate without a zlib header).
    static func inflate(_ input: [UInt8], size: Int) throws -> Data {
        guard size > 0 else { return Data() }
        var output = [UInt8](repeating: 0, count: size)
        let written = input.withUnsafeBufferPointer { source in
            output.withUnsafeMutableBufferPointer { target in
                compression_decode_buffer(target.baseAddress!, size, source.baseAddress!, input.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard written == size else { throw Failure.malformed }
        return Data(output)
    }
}
