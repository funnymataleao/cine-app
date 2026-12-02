import Foundation

/// Read music already available on configured media servers. No tokens persisted
/// in catalogue IDs or written to cache files.
struct MusicServerLibrary {
    var albums: [MusicItem] = []
    var tracks: [MusicItem] = []
    var albumTracks: [String: [MusicItem]] = [:]
    static func isDisk(_ item: MusicItem) -> Bool { item.id.hasPrefix("disk:") }

    static func load() async -> Self {
        var result = Self()
        async let jelly = try? jellyfin()
        async let plex = try? plexMusic()
        for value in [await jelly, await plex].compactMap({ $0 }) {
            result.albums += value.albums
            result.tracks += value.tracks
            result.albumTracks.merge(value.albumTracks) { first, _ in first }
        }
        return result
    }
    private static func json(_ credentials: ServerCredentials, path: String, query: [URLQueryItem] = []) async throws -> [String: Any] {
        var req = URLRequest(url: try LocalHTTP.url(credentials.address, path: path, query: query), timeoutInterval: 12)
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if credentials.kind == .plex { req.setValue(credentials.token, forHTTPHeaderField: "X-Plex-Token") }
        else { req.setValue(JellyfinAuthorization.token(credentials.token), forHTTPHeaderField: "Authorization") }
        let (data, response) = try await LocalHTTP.shared.send(req)
        guard (200..<300).contains(response.statusCode), let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw MusicError.parse }
        return root
    }
    private static func jellyfin() async throws -> Self {
        let c = ServerCredentials(kind: .jellyfin)
        guard c.status == .connected, !c.token.isEmpty, !c.userID.isEmpty else { return .init() }
        var start = 0
        var collector = AlbumCollector()
        while true {
            try Task.checkCancellation()
            let data = try await json(c, path: "Users/" + c.userID + "/Items", query: [
                .init(name: "Recursive", value: "true"), .init(name: "IncludeItemTypes", value: "Audio"),
                .init(name: "Fields", value: "Album,AlbumArtist,Artists,Path,ParentId"), .init(name: "StartIndex", value: String(start)), .init(name: "Limit", value: "500")
            ])
            let rows = data["Items"] as? [[String: Any]] ?? []
            for row in rows {
                guard let id = row["Id"] as? String, let title = row["Name"] as? String else { continue }
                let artist = (row["Artists"] as? [String])?.joined(separator: ", ") ?? row["AlbumArtist"] as? String ?? ""
                let albumName = row["Album"] as? String ?? ""
                let albumArtist = row["AlbumArtist"] as? String ?? artist
                let ownID = "disk:jellyfin:album:" + (row["AlbumId"] as? String ?? MusicCatalog.identifier("album", MusicCatalog.key(albumName, albumArtist)))
                collector.add(.init(ownID: ownID, album: albumName, albumArtist: albumArtist, path: row["Path"] as? String,
                                    trackID: "disk:jellyfin:track:" + id, title: title, artist: artist,
                                    duration: (row["RunTimeTicks"] as? NSNumber).map { $0.doubleValue / 10_000_000 },
                                    parent: (row["ParentId"] as? String).map { "jellyfin-parent:" + $0 },
                                    cover: (row["AlbumPrimaryImageTag"] as? String).map { "jellyfin-cover:" + $0 }))
            }
            start += rows.count
            let total = data["TotalRecordCount"] as? Int ?? start
            if rows.isEmpty || start >= total { break }
        }
        collector.dump("jellyfin")
        return collector.build()
    }
    private static func plexMusic() async throws -> Self {
        let c = ServerCredentials(kind: .plex)
        guard c.status == .connected, !c.token.isEmpty else { return .init() }
        let sections = try await json(c, path: "library/sections")
        let dirs = (sections["MediaContainer"] as? [String: Any])?["Directory"] as? [[String: Any]] ?? []
        var collector = AlbumCollector()
        for dir in dirs where dir["type"] as? String == "artist" {
            guard let section = dir["key"] as? String else { continue }
            var start = 0
            while true {
                try Task.checkCancellation()
                let root = try await json(c, path: "library/sections/" + section + "/all", query: [
                    .init(name: "type", value: "10"), .init(name: "X-Plex-Container-Start", value: String(start)),
                    .init(name: "X-Plex-Container-Size", value: "500")
                ])
                let container = root["MediaContainer"] as? [String: Any] ?? [:]
                let rows = container["Metadata"] as? [[String: Any]] ?? []
                for row in rows {
                    guard let id = row["ratingKey"] as? String, let title = row["title"] as? String else { continue }
                    let album = row["parentTitle"] as? String ?? ""
                    let albumArtist = row["grandparentTitle"] as? String ?? ""
                    let artist = row["originalTitle"] as? String ?? albumArtist
                    let ownID = "disk:plex:album:" + (row["parentRatingKey"] as? String ?? MusicCatalog.identifier("album", MusicCatalog.key(album, albumArtist)))
                    let file = ((row["Media"] as? [[String: Any]])?.first?["Part"] as? [[String: Any]])?.first?["file"] as? String
                    collector.add(.init(ownID: ownID, album: album, albumArtist: albumArtist, path: file,
                                        trackID: "disk:plex:track:" + id, title: title, artist: artist,
                                        duration: (row["duration"] as? NSNumber).map { $0.doubleValue / 1000 },
                                        parent: nil, cover: nil))
                }
                start += rows.count
                if rows.isEmpty || start >= (container["totalSize"] as? Int ?? start) { break }
            }
        }
        collector.dump("plex")
        return collector.build()
    }
    static func audioURL(_ item: MusicItem) async throws -> URL {
        let parts = item.id.split(separator: ":", maxSplits: 3).map(String.init)
        guard parts.count == 4, parts[0] == "disk", parts[2] == "track" else { throw MusicError.notFound }
        if parts[1] == "jellyfin" {
            let c = ServerCredentials(kind: .jellyfin)
            guard !c.token.isEmpty else { throw MusicError.notFound }
            return try LocalHTTP.url(c.address, path: "Audio/" + parts[3] + "/stream",
                                     query: [.init(name: "static", value: "true"), .init(name: "api_key", value: c.token)])
        }
        if parts[1] == "plex" {
            let c = ServerCredentials(kind: .plex)
            guard !c.token.isEmpty else { throw MusicError.notFound }
            let root = try await json(c, path: "library/metadata/" + parts[3])
            let rows = (root["MediaContainer"] as? [String: Any])?["Metadata"] as? [[String: Any]] ?? []
            let media = rows.first?["Media"] as? [[String: Any]]
            let part = (media?.first?["Part"] as? [[String: Any]])?.first
            guard let key = part?["key"] as? String, key.hasPrefix("/library/parts/") else { throw MusicError.notFound }
            return try LocalHTTP.url(c.address, path: String(key.dropFirst()), query: [.init(name: "X-Plex-Token", value: c.token)])
        }
        throw MusicError.notFound
    }
    func page(_ item: MusicItem) -> MusicCollectionPage? {
        guard let tracks = albumTracks[item.id] else { return nil }
        return .init(item: item, description: nil, year: nil, trackCount: tracks.count, totalDuration: nil, tracks: tracks, continuation: nil)
    }
}


/// Servers split a compilation into many one-track «albums» whenever its tracks
/// carry different album artists, different album titles or no album id. Tracks
/// are collected first and grouped afterwards: one folder (a «CD 1»/«Disc 2»
/// folder counts as its parent) is one album when it looks like a compilation,
/// otherwise one album per title inside the folder. The first id (and its cover)
/// stays, and several artists become «Various Artists».
struct AlbumCollector {
    struct Row {
        var ownID, album, albumArtist: String
        var path: String?
        var trackID, title, artist: String
        var duration: Double?
        /// The server's own folder item, when it does not tell the file path.
        var parent: String?
        /// The server's tag of the album picture: the same file has the same tag.
        var cover: String?
    }
    private(set) var rows: [Row] = []

    mutating func add(_ row: Row) { rows.append(row) }

    static func folder(_ row: Row) -> String? {
        folder(row.path) ?? row.parent
    }

    static func folder(_ path: String?) -> String? {
        guard let path, !path.isEmpty else { return nil }
        let normalized = path.replacingOccurrences(of: "\\", with: "/")
        var folder = (normalized as NSString).deletingLastPathComponent
        let last = (folder as NSString).lastPathComponent
        if last.range(of: #"^(cd|disc|disk|диск)\s*\d+$"#, options: [.regularExpression, .caseInsensitive]) != nil {
            folder = (folder as NSString).deletingLastPathComponent
        }
        return folder.isEmpty ? nil : folder
    }

    static func folderTitle(_ folder: String) -> String {
        var name = (folder as NSString).lastPathComponent
        for pattern in [#"^\d{4}\s*[-–.]\s*"#, #"\s*[\(\[]\d{4}[\)\]]\s*$"#, #"\s*\[[^\]]*\]\s*$"#] {
            name = name.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
        }
        return name.trimmingCharacters(in: .whitespaces)
    }

    /// Several titles in one folder, each with only a few tracks: a compilation
    /// whose tracks kept their original album tags.
    private static func isCompilation(_ rows: [Row]) -> Bool {
        let byAlbum = Dictionary(grouping: rows) { MusicCatalog.key($0.album) }
        let artists = Set(rows.map { MusicCatalog.key($0.albumArtist.isEmpty ? $0.artist : $0.albumArtist) })
        if byAlbum.count == 1 { return artists.count > 1 }
        guard artists.count > 1, rows.count >= 3, byAlbum.count >= 3 else { return false }
        // Most titles hold one to three tracks (a few longer ones are allowed).
        let small = byAlbum.values.filter { $0.count <= 3 }.count
        return small * 4 >= byAlbum.count * 3
    }

    /// The same file stored twice (a sorted copy of the library) is one track.
    static func unique(_ rows: [Row]) -> [Row] {
        var index: [String: Int] = [:], result: [Row] = []
        for row in rows {
            let key = MusicCatalog.key(row.title, row.artist, row.album)
            if let at = index[key] {
                // Keep the copy outside a «_Sorted»-style duplicate folder.
                if (result[at].path ?? "").contains("/_"), !(row.path ?? "").contains("/_") { result[at] = row }
                continue
            }
            index[key] = result.count
            result.append(row)
        }
        return result
    }

    /// A compilation stored one folder per artist («Artist/Compilation/») is
    /// one album: the same title by three or more artists with a track or
    /// three each. A title shared by full albums of several artists stays apart.
    private static func joiningSplitCompilations(_ groups: [[Row]], titles: [String: String]) -> [[Row]] {
        var byTitle: [String: [Int]] = [:], order: [String] = []
        for (index, rows) in groups.enumerated() {
            guard let first = rows.first else { continue }
            let title = titles[first.ownID] ?? first.album
            let key = MusicCatalog.key(title)
            guard !key.isEmpty else { order.append("#" + String(index)); byTitle["#" + String(index)] = [index]; continue }
            if byTitle[key] == nil { order.append(key) }
            byTitle[key, default: []].append(index)
        }
        return order.flatMap { key -> [[Row]] in
            guard let indices = byTitle[key] else { return [] }
            let parts = indices.map { groups[$0] }
            guard parts.count >= 3 else { return parts }
            let perArtist = Dictionary(grouping: parts.flatMap { $0 }) { MusicCatalog.key($0.albumArtist.isEmpty ? $0.artist : $0.albumArtist) }
            let sizes = perArtist.values.map(\.count).sorted()
            guard perArtist.count >= 3, sizes[sizes.count / 2] <= 3 else { return parts }
            return [parts.flatMap { $0 }]
        }
    }

    /// Albums the server shows with the very same picture file are one album
    /// split by its tags (a compilation with an album artist per track).
    private static func joiningSameCover(_ groups: [[Row]], titles: inout [String: String]) -> [[Row]] {
        var owner: [String: Int] = [:]
        var parent = Array(groups.indices)
        func root(_ i: Int) -> Int { var i = i; while parent[i] != i { parent[i] = parent[parent[i]]; i = parent[i] }; return i }
        for (index, rows) in groups.enumerated() {
            for cover in Set(rows.compactMap(\.cover)) {
                if let other = owner[cover] { parent[root(index)] = root(other) } else { owner[cover] = index }
            }
        }
        var merged: [Int: [Row]] = [:], order: [Int] = []
        for index in groups.indices {
            let r = root(index)
            if merged[r] == nil { order.append(r) }
            merged[r, default: []] += groups[index]
        }
        return order.compactMap { r in
            guard let rows = merged[r] else { return nil }
            if groups[r].count != rows.count, titles[rows[0].ownID] == nil {
                // Several titles under one picture: the most common title names it.
                let counts = Dictionary(grouping: rows.filter { !$0.album.isEmpty }) { $0.album }.mapValues(\.count)
                if let top = counts.max(by: { $0.value < $1.value }) { titles[rows[0].ownID] = top.key }
            }
            return rows
        }
    }

    /// Debug builds keep what the server sent (titles and folders only, no
    /// addresses or tokens) in Caches, to check album grouping on a device.
    func dump(_ source: String) {
        #if DEBUG
        guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return }
        let lines = rows.map { row -> [String: String] in
            ["id": row.ownID, "album": row.album, "albumArtist": row.albumArtist, "artist": row.artist,
             "title": row.title, "folder": Self.folder(row.path) ?? "", "parent": row.parent ?? "", "cover": row.cover ?? ""]
        }
        if let data = try? JSONSerialization.data(withJSONObject: lines) {
            try? data.write(to: caches.appendingPathComponent("music-disk-rows-" + source + ".json"), options: .atomic)
        }
        #endif
    }

    func build() -> MusicServerLibrary {
        var groups: [[Row]] = []
        var loose: [Row] = []
        var folders: [String: [Row]] = [:], order: [String] = []
        for row in Self.unique(rows) {
            guard let folder = Self.folder(row) else { loose.append(row); continue }
            if folders[folder] == nil { order.append(folder) }
            folders[folder, default: []].append(row)
        }
        var titles: [String: String] = [:]
        for folder in order {
            let rows = folders[folder] ?? []
            if Self.isCompilation(rows) {
                groups.append(rows)
                let counts = Dictionary(grouping: rows.filter { !$0.album.isEmpty }) { $0.album }.mapValues(\.count)
                if let top = counts.max(by: { $0.value < $1.value }), top.value * 2 >= rows.count { titles[rows[0].ownID] = top.key }
                else { titles[rows[0].ownID] = Self.folderTitle(folder) }
            } else {
                var byAlbum: [String: [Row]] = [:], albumOrder: [String] = []
                for row in rows {
                    let key = MusicCatalog.key(row.album)
                    if byAlbum[key] == nil { albumOrder.append(key) }
                    byAlbum[key, default: []].append(row)
                }
                groups += albumOrder.compactMap { byAlbum[$0] }
            }
        }
        // Without a path, a title shared by many artists with a track or two each
        // is still one compilation; anything else keeps the server's own album.
        var byTitle: [String: [Row]] = [:], titleOrder: [String] = []
        for row in loose {
            let key = row.album.isEmpty ? "id|" + row.ownID : "title|" + MusicCatalog.key(row.album)
            if byTitle[key] == nil { titleOrder.append(key) }
            byTitle[key, default: []].append(row)
        }
        for key in titleOrder {
            let rows = byTitle[key] ?? []
            let perArtist = Dictionary(grouping: rows) { MusicCatalog.key($0.albumArtist.isEmpty ? $0.artist : $0.albumArtist) }
            if key.hasPrefix("title|"), perArtist.count >= 4, perArtist.values.allSatisfy({ $0.count <= 2 }) { groups.append(rows); continue }
            var byID: [String: [Row]] = [:], idOrder: [String] = []
            for row in rows {
                if byID[row.ownID] == nil { idOrder.append(row.ownID) }
                byID[row.ownID, default: []].append(row)
            }
            groups += idOrder.compactMap { byID[$0] }
        }

        groups = Self.joiningSameCover(groups, titles: &titles)
        groups = Self.joiningSplitCompilations(groups, titles: titles)
        var result = MusicServerLibrary()
        var albums: [String: MusicItem] = [:]
        for rows in groups {
            guard let first = rows.first else { continue }
            let albumID = first.ownID
            let title = titles[albumID] ?? rows.first(where: { !$0.album.isEmpty })?.album ?? ""
            let artists = Set(rows.map { MusicCatalog.key($0.albumArtist.isEmpty ? $0.artist : $0.albumArtist) })
            let artist = artists.count > 1 ? L("Various Artists") : (first.albumArtist.isEmpty ? first.artist : first.albumArtist)
            if !title.isEmpty, albums[albumID] == nil {
                albums[albumID] = MusicCatalogIndex.item(id: albumID, kind: .album, title: title, artist: artist)
            }
            for row in rows {
                let track = MusicCatalogIndex.item(id: row.trackID, kind: .song, title: row.title, artist: row.artist,
                    album: .init(id: albumID, title: title.isEmpty ? row.album : title), duration: row.duration)
                result.tracks.append(track)
                result.albumTracks[albumID, default: []].append(track)
            }
        }
        result.albums = Array(albums.values)
        return result
    }
}
