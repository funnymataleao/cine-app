import Foundation

/// A track from another service, before it is matched on YouTube Music.
struct MusicImportTrack: Equatable, Sendable {
    let title: String
    let artist: String
    var album: String? = nil
    var duration: TimeInterval? = nil
}

/// One imported collection. A nil name means «liked songs» (goes to favourites).
struct MusicImportCollection: Equatable, Sendable {
    var name: String?
    var tracks: [MusicImportTrack]
}

enum MusicImportSource: String, Codable, Sendable {
    case appleMusic, spotify, csv
    var title: String {
        switch self {
        case .appleMusic: return "Apple Music"
        case .spotify: return "Spotify"
        case .csv: return L("CSV file")
        }
    }
}

struct MusicImportRecord: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    let source: MusicImportSource
    let name: String
    let found: Int
    let total: Int
    let date: Date
}

enum MusicImportHistory {
    static func key(_ profileID: UUID) -> String { "music.import.history.v1." + profileID.uuidString }
    static func read(_ profileID: UUID, defaults: UserDefaults = .standard) -> [MusicImportRecord] {
        guard let data = defaults.data(forKey: key(profileID)) else { return [] }
        return (try? JSONDecoder().decode([MusicImportRecord].self, from: data)) ?? []
    }
    static func add(_ record: MusicImportRecord, profileID: UUID, defaults: UserDefaults = .standard) {
        var items = read(profileID, defaults: defaults)
        items.removeAll { $0.source == record.source && $0.name == record.name }
        items.insert(record, at: 0)
        if items.count > 8 { items.removeLast(items.count - 8) }
        if let data = try? JSONEncoder().encode(items) { defaults.set(data, forKey: key(profileID)) }
    }
}

// MARK: - CSV (Exportify, TuneMyMusic, Soundiiz…)

enum MusicImportCSV {
    /// RFC 4180 rows: quoted fields may contain commas, quotes ("") and newlines.
    static func rows(_ text: String) -> [[String]] {
        let delimiter = detectDelimiter(text)
        let scalars = Array(text.unicodeScalars)
        var rows: [[String]] = []
        var row: [String] = []
        var field = String.UnicodeScalarView()
        var quoted = false
        var index = 0
        func endRow() {
            row.append(String(field)); field = String.UnicodeScalarView()
            if row.contains(where: { !$0.isEmpty }) { rows.append(row) }
            row = []
        }
        while index < scalars.count {
            let c = scalars[index]
            if quoted {
                if c == "\"" {
                    if index + 1 < scalars.count && scalars[index + 1] == "\"" { field.append("\""); index += 1 }
                    else { quoted = false }
                } else { field.append(c) }
            } else if c == "\"" && field.isEmpty {
                quoted = true
            } else if c == delimiter {
                row.append(String(field)); field = String.UnicodeScalarView()
            } else if c == "\r" {
                if index + 1 < scalars.count && scalars[index + 1] == "\n" { index += 1 }
                endRow()
            } else if c == "\n" {
                endRow()
            } else {
                field.append(c)
            }
            index += 1
        }
        endRow()
        return rows
    }

    private static func detectDelimiter(_ text: String) -> Unicode.Scalar {
        let header = text.prefix { $0 != "\n" && $0 != "\r" }
        let semicolons = header.filter { $0 == ";" }.count
        let commas = header.filter { $0 == "," }.count
        return semicolons > commas ? ";" : ","
    }

    private static func column(_ header: [String], _ names: [String]) -> Int? {
        let normalized = header.map {
            $0.replacingOccurrences(of: "\u{feff}", with: "").trimmingCharacters(in: .whitespaces).lowercased()
        }
        for name in names { if let index = normalized.firstIndex(of: name) { return index } }
        return nil
    }

    /// Collections by playlist column when present, otherwise one collection.
    static func parse(_ text: String, fallbackName: String? = nil) -> [MusicImportCollection] {
        let table = rows(text)
        guard let header = table.first, table.count > 1 else { return [] }
        guard let titleIndex = column(header, ["track name", "title", "song", "song name", "track", "name"]),
              let artistIndex = column(header, ["artist name(s)", "artist name", "artist", "artists", "artist(s)"]) else { return [] }
        let albumIndex = column(header, ["album name", "album", "album title"])
        let msIndex = column(header, ["duration (ms)", "duration_ms", "track duration (ms)"])
        let durationIndex = column(header, ["duration", "length", "time"])
        let playlistIndex = column(header, ["playlist name", "playlist"])
        var order: [String] = []
        var groups: [String: [MusicImportTrack]] = [:]
        for row in table.dropFirst() {
            func value(_ index: Int?) -> String? {
                guard let index, row.indices.contains(index) else { return nil }
                let text = row[index].trimmingCharacters(in: .whitespacesAndNewlines)
                return text.isEmpty ? nil : text
            }
            guard let title = value(titleIndex), let artists = value(artistIndex) else { continue }
            var duration: TimeInterval?
            if let ms = value(msIndex).flatMap(Double.init) { duration = ms / 1000 }
            else if let raw = value(durationIndex) { duration = parseDuration(raw) }
            let track = MusicImportTrack(title: title, artist: primaryArtist(artists), album: value(albumIndex), duration: duration)
            let group = value(playlistIndex) ?? (fallbackName ?? "")
            if groups[group] == nil { order.append(group) }
            groups[group, default: []].append(track)
        }
        return order.map { name in
            MusicImportCollection(name: isLiked(name) ? nil : name, tracks: groups[name] ?? [])
        }
    }

    static func isLiked(_ name: String) -> Bool {
        let value = name.lowercased().trimmingCharacters(in: .whitespaces)
        return value.isEmpty || ["liked songs", "liked_songs", "your music", "любимые треки", "titres likés",
                                 "favorite songs", "favourite songs", "liked"].contains(value)
    }

    static func primaryArtist(_ value: String) -> String {
        var result = value
        for separator in [";", ", ", ",", " & ", " feat. ", " ft. ", " x "] {
            if let range = result.range(of: separator, options: .caseInsensitive), range.lowerBound > result.startIndex {
                result = String(result[..<range.lowerBound])
            }
        }
        return result.trimmingCharacters(in: .whitespaces)
    }

    static func parseDuration(_ raw: String) -> TimeInterval? {
        let parts = raw.split(separator: ":").compactMap { Double($0) }
        if parts.count == 2 { return parts[0] * 60 + parts[1] }
        if parts.count == 3 { return parts[0] * 3600 + parts[1] * 60 + parts[2] }
        guard let number = Double(raw) else { return nil }
        return number > 10_000 ? number / 1000 : number
    }
}

// MARK: - Spotify public playlist (embed page, no API key)

enum SpotifyEmbed {
    static func playlistID(_ link: String) -> String? {
        let text = link.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("spotify:playlist:") { return String(text.dropFirst("spotify:playlist:".count)) }
        guard let url = URL(string: text), let host = url.host?.lowercased(), host.hasSuffix("spotify.com") else { return nil }
        let parts = url.pathComponents.filter { $0 != "/" }
        guard let index = parts.firstIndex(of: "playlist"), parts.indices.contains(index + 1) else { return nil }
        let id = parts[index + 1]
        return !id.isEmpty && id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) ? id : nil
    }

    static func parse(html: String) -> MusicImportCollection? {
        guard let start = html.range(of: "<script id=\"__NEXT_DATA__\" type=\"application/json\">"),
              let end = html.range(of: "</script>", range: start.upperBound..<html.endIndex),
              let data = String(html[start.upperBound..<end.lowerBound]).data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let props = root["props"] as? [String: Any], let page = props["pageProps"] as? [String: Any],
              let state = page["state"] as? [String: Any], let info = state["data"] as? [String: Any],
              let entity = info["entity"] as? [String: Any],
              let list = entity["trackList"] as? [[String: Any]] else { return nil }
        let tracks = list.compactMap { row -> MusicImportTrack? in
            guard let title = row["title"] as? String, let artists = row["subtitle"] as? String, !title.isEmpty else { return nil }
            let ms = (row["duration"] as? NSNumber)?.doubleValue
            return MusicImportTrack(title: title, artist: MusicImportCSV.primaryArtist(artists), duration: ms.map { $0 / 1000 })
        }
        guard !tracks.isEmpty else { return nil }
        let name = (entity["name"] as? String) ?? (entity["title"] as? String) ?? "Spotify"
        return MusicImportCollection(name: name, tracks: tracks)
    }

    static func fetch(_ link: String) async throws -> MusicImportCollection {
        guard let id = playlistID(link), let url = URL(string: "https://open.spotify.com/embed/playlist/" + id) else {
            throw URLError(.badURL)
        }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15",
                         forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200, let html = String(data: data, encoding: .utf8),
              let collection = parse(html: html) else { throw URLError(.cannotParseResponse) }
        return collection
    }
}

// MARK: - Matching on YouTube Music

enum MusicImportMatcher {
    static func candidate(_ track: MusicImportTrack) -> MusicItem {
        MusicItem(id: "import:" + track.artist + ":" + track.title, kind: .song, title: track.title, subtitle: track.artist,
                  artists: [MusicArtistRef(id: nil, name: track.artist)],
                  album: track.album.map { MusicAlbumRef(id: nil, title: $0) }, thumbnail: nil,
                  duration: track.duration, explicit: false, playlistId: nil)
    }

    /// Strict catalogue match first, then same artist + same bare title.
    static func best(_ track: MusicImportTrack, results: [MusicItem]) -> MusicItem? {
        let original = candidate(track)
        if let match = MusicCatalogMatch.best(original, candidates: results) { return match }
        let wantedArtist = MusicCatalogMatch.normalize(track.artist)
        let wantedTitle = MusicCatalogMatch.normalize(LyricsMatch.bareTitle(track.title))
        guard !wantedArtist.isEmpty, !wantedTitle.isEmpty else { return nil }
        return results.first { item in
            guard item.kind == .song || item.kind == .video else { return false }
            let names = item.artists.map { MusicCatalogMatch.normalize($0.name) } + [MusicCatalogMatch.normalize(MusicCatalogMatch.artist(item))]
            guard names.contains(where: { $0 == wantedArtist || $0.hasPrefix(wantedArtist + " ") }) else { return false }
            guard MusicCatalogMatch.normalize(LyricsMatch.bareTitle(MusicCatalogMatch.title(item))) == wantedTitle else { return false }
            if let a = track.duration, let b = item.duration, abs(a - b) > max(12, a * 0.08) { return false }
            return true
        }
    }

    /// Up to four searches at a time, results in the original order.
    static func match(_ tracks: [MusicImportTrack], language: AppLanguage,
                      progress: @escaping @MainActor (Int, Int) -> Void) async -> [MusicItem?] {
        let client = YTMusicClient(language: language)
        var results = [MusicItem?](repeating: nil, count: tracks.count)
        var done = 0, found = 0
        await withTaskGroup(of: (Int, MusicItem?).self) { group in
            var next = 0
            func enqueue() {
                guard next < tracks.count else { return }
                let index = next, track = tracks[index]
                next += 1
                group.addTask {
                    let query = track.artist + " " + track.title
                    let items = (try? await client.search(query, filter: .songs)) ?? []
                    return (index, best(track, results: items))
                }
            }
            for _ in 0..<min(4, tracks.count) { enqueue() }
            while let (index, item) = await group.next() {
                results[index] = item
                done += 1
                if item != nil { found += 1 }
                let (d, f) = (done, found)
                await progress(d, f)
                if Task.isCancelled { group.cancelAll(); break }
                enqueue()
            }
        }
        return results
    }
}
