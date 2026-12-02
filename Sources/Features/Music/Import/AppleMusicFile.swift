import Foundation
import CommonCrypto
import Compression

/// Metadata-only imports. The raw database layout is verified for Music 1.3.
enum AppleMusicFile {
    static let hint = "Mac: Music › File › Library › Export Library, then upload Library.xml."
    static func decode(_ data: Data) throws -> MusicCatalog.Payload {
        let payload: MusicCatalog.Payload
        if data.starts(with: Data("hfma".utf8)) { payload = try database(data) }
        else if let json = try? JSONDecoder().decode(MusicCatalog.Payload.self, from: data) { payload = json }
        else { payload = try xml(data) }
        try payload.validate()
        return payload
    }

    private static let systemNames = Set([
        "####!####", "Music", "Library", "Downloaded", "Recently Added", "Purchased", "Genius", "Recently Played",
        "Top 25 Most Played", "Top Rated", "Music Videos", "Movies", "TV Shows", "Hidden Cloud PlaylistOnly Tracks",
        "Музыка", "Медиатека", "Загружено", "Покупки", "Видеоклипы", "ТВ и фильмы", "25 популярнейших",
        "25 самых часто проигрываемых", "Высший рейтинг", "Недавно воспр.", "Недавно добавл.",
        "Недавно добавленные", "Последние исполненные", "Les 25 plus écoutés", "Meilleur classement", "Morceaux récents",
        "Песни из интернета", "Années 90", "Musique classique"
    ].map { normalizedName($0) })
    private static func normalizedName(_ value: String) -> String { value.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased() }
    private static func system(_ name: String) -> Bool { systemNames.contains(normalizedName(name)) }

    static func xml(_ data: Data) throws -> MusicCatalog.Payload {
        guard let root = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let rows = root["Tracks"] as? [String: [String: Any]] else { throw MusicCatalog.CatalogError.invalidReferences }
        var albums: [String: MusicCatalog.Album] = [:]
        var tracks: [MusicCatalog.Track] = []
        for (key, row) in rows.sorted(by: { $0.key.localizedStandardCompare($1.key) == .orderedAscending }) {
            guard let title = row["Name"] as? String, !title.isEmpty else { continue }
            let artist = row["Artist"] as? String ?? ""
            let albumArtist = row["Album Artist"] as? String ?? artist
            let id = (row["Track ID"] as? NSNumber)?.stringValue ?? key
            var albumID: String?
            if let album = row["Album"] as? String, !album.isEmpty {
                let aid = MusicCatalog.identifier("xml-album", MusicCatalog.key(album, albumArtist))
                if albums[aid] == nil { albums[aid] = .init(id: aid, title: album, artist: albumArtist, year: row["Year"] as? Int, tracks: []) }
                albums[aid]?.tracks.append(id)
                albumID = aid
            }
            tracks.append(.init(id: id, title: title, artist: artist, album: albumID,
                                duration: (row["Total Time"] as? NSNumber).map { $0.doubleValue / 1000 },
                                number: row["Track Number"] as? Int,
                                loved: row["Loved"] as? Bool == true || row["Favorited"] as? Bool == true))
        }
        let ids = Set(tracks.map(\.id))
        let rowsP = root["Playlists"] as? [[String: Any]] ?? []
        let names = Dictionary(rowsP.compactMap { row -> (String,String)? in
            guard let id = row["Playlist Persistent ID"] as? String, let name = row["Name"] as? String else { return nil }
            return (id, name)
        }, uniquingKeysWith: { first, _ in first })
        let parents = Dictionary(rowsP.compactMap { row -> (String,String)? in
            guard let id = row["Playlist Persistent ID"] as? String, let parent = row["Parent Persistent ID"] as? String else { return nil }
            return (id, parent)
        }, uniquingKeysWith: { first, _ in first })
        let playlists = rowsP.enumerated().compactMap { offset, row -> MusicCatalog.Playlist? in
            guard let name = row["Name"] as? String, !name.isEmpty, !system(name),
                  row["Master"] as? Bool != true, row["Distinguished Kind"] == nil, row["Folder"] as? Bool != true else { return nil }
            let id = row["Playlist Persistent ID"] as? String ?? "xml-playlist-\(offset)"
            let refs = (row["Playlist Items"] as? [[String: Any]] ?? []).compactMap { ($0["Track ID"] as? NSNumber)?.stringValue }.filter(ids.contains)
            var path = [name], visited = Set([id]), parent = parents[id]
            while let p = parent, visited.insert(p).inserted, let n = names[p] {
                path.insert(n, at: 0); parent = parents[p]
            }
            return .init(id: id, name: path.joined(separator: " / "), tracks: refs)
        }
        let numbers = Dictionary(tracks.map { ($0.id, $0.number ?? Int.max) }, uniquingKeysWith: { first, _ in first })
        let sorted = albums.values.map { album -> MusicCatalog.Album in
            var a = album; a.tracks.sort { numbers[$0, default: Int.max] < numbers[$1, default: Int.max] }; return a
        }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        return .init(albums: sorted, tracks: tracks, playlists: playlists)
    }

    private static func u32(_ b: [UInt8], _ p: Int) -> Int {
        guard p >= 0, p <= b.count - 4 else { return -1 }
        return Int(b[p]) | Int(b[p+1]) << 8 | Int(b[p+2]) << 16 | Int(b[p+3]) << 24
    }
    private static func id(_ b: [UInt8], _ p: Int) -> String {
        guard p >= 0, p <= b.count - 8 else { return "" }
        return b[p..<p+8].map { String(format: "%02x", $0) }.joined()
    }
    private static func tag(_ b: [UInt8], _ p: Int) -> String {
        guard p >= 0, p <= b.count - 4 else { return "" }
        return String(decoding: b[p..<p+4], as: UTF8.self)
    }
    private static func string(_ r: [UInt8]) throws -> String {
        let n = u32(r, 24)
        guard n >= 0, n % 2 == 0, n <= r.count - 36,
              let value = String(data: Data(r[36..<36+n]), encoding: .utf16LittleEndian) else { throw MusicCatalog.CatalogError.invalidReferences }
        return value.trimmingCharacters(in: CharacterSet(charactersIn: "\0"))
    }
    static func database(_ data: Data) throws -> MusicCatalog.Payload {
        let b = [UInt8](data), h = u32(b, 4)
        guard b.count >= 88, tag(b, 0) == "hfma", u32(b, 8) == b.count,
              h >= 88, h < b.count, String(decoding: b[16..<48], as: UTF8.self).hasPrefix("1.3.") else { throw MusicCatalog.CatalogError.invalidReferences }
        var payload = Array(b[h...])
        let n = min(u32(b, 84), payload.count) / 16 * 16
        if n > 0 {
            let input = Array(payload.prefix(n)), key = Array("BHUILuilfghuila3".utf8)
            var out = [UInt8](repeating: 0, count: n + 16), written = 0
            let capacity = out.count
            let status = key.withUnsafeBytes { k in input.withUnsafeBytes { src in out.withUnsafeMutableBytes { dst in
                CCCrypt(CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionECBMode),
                        k.baseAddress, key.count, nil, src.baseAddress, input.count, dst.baseAddress, capacity, &written)
            } } }
            guard status == kCCSuccess, written == n else { throw MusicCatalog.CatalogError.invalidReferences }
            payload.replaceSubrange(0..<n, with: out.prefix(n))
        }
        // Compression's ZLIB codec expects raw deflate; skip the zlib header.
        guard payload.count > 6, payload[0] & 15 == 8, (Int(payload[0]) * 256 + Int(payload[1])) % 31 == 0,
              payload[1] & 32 == 0 else { throw MusicCatalog.CatalogError.invalidReferences }
        let raw = Array(payload.dropFirst(2))
        return try blocks(inflate(raw))
    }
    private static func inflate(_ input: [UInt8]) throws -> [UInt8] {
        let maxOutput = 256 * 1024 * 1024
        return try input.withUnsafeBufferPointer { source in
            guard let base = source.baseAddress else { throw MusicCatalog.CatalogError.invalidReferences }
            let scratch = UnsafeMutablePointer<UInt8>.allocate(capacity: 65536)
            defer { scratch.deallocate() }
            var stream = compression_stream(dst_ptr: scratch, dst_size: 0, src_ptr: base, src_size: 0, state: nil)
            guard compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else { throw MusicCatalog.CatalogError.invalidReferences }
            defer { compression_stream_destroy(&stream) }
            stream.src_ptr = base; stream.src_size = input.count
            var result: [UInt8] = []
            while true {
                stream.dst_ptr = scratch; stream.dst_size = 65536
                let status = compression_stream_process(&stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                let count = 65536 - stream.dst_size
                guard result.count + count <= maxOutput else { throw MusicCatalog.CatalogError.invalidReferences }
                result.append(contentsOf: UnsafeBufferPointer(start: scratch, count: count))
                if status == COMPRESSION_STATUS_END { return result }
                guard status == COMPRESSION_STATUS_OK, count > 0 else { throw MusicCatalog.CatalogError.invalidReferences }
            }
        }
    }

    static func blocks(_ b: [UInt8]) throws -> MusicCatalog.Payload {
        struct Row {
            var id: String; var fields: [Int: String] = [:]; var album: String?; var year: Int?
            var number: Int?; var duration: Double?; var loved = false; var refs: [String] = []; var parent = ""; var count = 0
        }
        var tracks: [Row] = [], albums: [Row] = [], playlists: [Row] = [], expected: [String: Int] = [:]
        var p = 0, current = ""
        while p < b.count {
            let t = tag(b, p), size = u32(b, p + (t == "boma" ? 8 : 4))
            guard size >= 8, size <= b.count - p else { throw MusicCatalog.CatalogError.invalidReferences }
            let r = Array(b[p..<p+size]); p += size
            switch t {
            case "ltma", "lama", "lPma": expected[t] = u32(r, 8); current = ""
            case "itma":
                guard r.count >= 180 else { throw MusicCatalog.CatalogError.invalidReferences }
                tracks.append(Row(id: id(r, 16), album: id(r, 172), year: u32(r, 168),
                                  number: Int(r[160]) | Int(r[161]) << 8, loved: r[62] == 2 && r[63] == 0))
                current = t
            case "iama":
                guard r.count >= 24 else { throw MusicCatalog.CatalogError.invalidReferences }
                albums.append(Row(id: id(r, 16))); current = t
            case "lpma":
                guard r.count >= 58 else { throw MusicCatalog.CatalogError.invalidReferences }
                playlists.append(Row(id: id(r, 30), parent: id(r, 50), count: u32(r, 16))); current = t
            case "boma":
                let subtype = u32(r, 12)
                if current == "itma", let i = tracks.indices.last {
                    if [2,3,4,27].contains(subtype) { tracks[i].fields[subtype] = try string(r) }
                    if subtype == 1, r.count >= 180, tracks[i].duration == nil {
                        let ms = u32(r, 176); if ms > 0 && ms <= 86400000 { tracks[i].duration = Double(ms) / 1000 }
                    }
                } else if current == "iama", let i = albums.indices.last, [300,301,302].contains(subtype) {
                    albums[i].fields[subtype] = try string(r)
                } else if current == "lpma", let i = playlists.indices.last {
                    if subtype == 200 { playlists[i].fields[subtype] = try string(r) }
                    if subtype == 206 {
                        guard tag(r, 20) == "ipfa", r.count >= 48 else { throw MusicCatalog.CatalogError.invalidReferences }
                        playlists[i].refs.append(id(r, 40))
                    }
                }
            default: current = ""
            }
        }
        guard expected["ltma"] == tracks.count, expected["lama"] == albums.count,
              expected["lPma"] == playlists.count, playlists.allSatisfy({ $0.count == $0.refs.count }) else { throw MusicCatalog.CatalogError.invalidReferences }
        let albumIDs = Set(albums.map(\.id)), trackIDs = Set(tracks.map(\.id))
        var byAlbum: [String: [Row]] = [:]
        for t in tracks { if let a = t.album { byAlbum[a, default: []].append(t) } }
        let a = albums.map { row -> MusicCatalog.Album in
            let members = byAlbum[row.id] ?? []
            let ordered = members.sorted { ($0.number == 0 ? Int.max : $0.number ?? Int.max) < ($1.number == 0 ? Int.max : $1.number ?? Int.max) }
            let fallback = members.first?.fields ?? [:]
            return .init(id: row.id, title: row.fields[300].flatMap { $0.isEmpty ? nil : $0 } ?? fallback[3] ?? "",
                         artist: row.fields[301].flatMap { $0.isEmpty ? nil : $0 } ?? row.fields[302] ?? fallback[27] ?? fallback[4] ?? "",
                         year: members.compactMap(\.year).first { (1000...2100).contains($0) }, tracks: ordered.map(\.id))
        }
        let t = tracks.map { row in
            MusicCatalog.Track(id: row.id, title: row.fields[2] ?? "", artist: row.fields[4] ?? row.fields[27] ?? "",
                album: row.album.flatMap { albumIDs.contains($0) ? $0 : nil }, duration: row.duration, number: row.number, loved: row.loved)
        }
        let lookup = Dictionary(playlists.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var grouped: [String: MusicCatalog.Playlist] = [:], order: [String] = []
        for row in playlists {
            let name = row.fields[200] ?? ""
            guard !name.isEmpty, !system(name), !row.refs.isEmpty else { continue }
            var path = [name], parent = row.parent, visited = Set([row.id])
            while let ancestor = lookup[parent], visited.insert(parent).inserted {
                if let title = ancestor.fields[200], !title.isEmpty, !system(title) { path.insert(title, at: 0) }
                parent = ancestor.parent
            }
            let full = path.joined(separator: " / ")
            var key = full
            if name == "Playlist sans titre" {
                var i = 2
                while let existing = grouped[key], existing.tracks != row.refs { key = full + " (\(i))"; i += 1 }
            }
            if let old = grouped[key] {
                var seen = Set(row.refs)
                grouped[key] = .init(id: row.id, name: key, tracks: row.refs + old.tracks.filter { seen.insert($0).inserted })
            } else {
                order.append(key); grouped[key] = .init(id: row.id, name: key, tracks: row.refs)
            }
        }
        guard playlists.allSatisfy({ $0.refs.allSatisfy(trackIDs.contains) }) else { throw MusicCatalog.CatalogError.invalidReferences }
        return .init(albums: a, tracks: t, playlists: order.compactMap { grouped[$0] })
    }
}
