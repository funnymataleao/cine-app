import Foundation

struct LyricLine: Codable, Equatable, Sendable {
    let time: TimeInterval
    let text: String
    /// Start of every word, only for word-synced (enhanced LRC) lyrics.
    var wordTimes: [TimeInterval]? = nil
    /// End of the sung line when the source gives it (YouTube Music cue ranges).
    var end: TimeInterval? = nil
}

enum TrackLyrics: Codable, Equatable, Sendable {
    case synced([LyricLine])
    case plain(String)
    case youtube(String, source: String)
    case unavailable
}

enum YouTubeLyricsParser {
    static func browseID(_ root: Any?) -> String? {
        for raw in MusicParser.values(root, named: "tabRenderer") {
            let tab = MusicParser.object(raw)
            for endpoint in [tab["endpoint"], tab["navigationEndpoint"]] {
                if let id = MusicParser.string(MusicParser.path(endpoint, "browseEndpoint", "browseId")),
                   id.hasPrefix("MPLYt") { return id }
            }
        }
        return nil
    }

    /// Timed lyrics of the Android YouTube Music app: one cue range per line,
    /// timed against the very audio YouTube streams. «♪» marks a pause.
    static func parseTimed(_ root: Any?) -> TrackLyrics {
        guard let raw = MusicParser.values(root, named: "timedLyricsData").first as? [Any], !raw.isEmpty else { return .unavailable }
        var lines: [LyricLine] = []
        var untimed: [String] = []
        for entry in raw {
            let object = MusicParser.object(entry)
            let text = (MusicParser.string(object["lyricLine"]) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            untimed.append(text)
            guard let start = milliseconds(MusicParser.path(object, "cueRange", "startTimeMilliseconds")) else { continue }
            let end = milliseconds(MusicParser.path(object, "cueRange", "endTimeMilliseconds"))
            let sung = text.allSatisfy { "♪♫♬ ".contains($0) } ? "" : text
            lines.append(LyricLine(time: start, text: sung, end: end))
        }
        if lines.count == raw.count, lines.contains(where: { !$0.text.isEmpty }) {
            return .synced(lines.sorted { $0.time < $1.time })
        }
        let text = untimed.filter { !$0.isEmpty }.joined(separator: "\n")
        return text.isEmpty ? .unavailable : .youtube(text, source: "YouTube Music")
    }

    private static func milliseconds(_ value: Any?) -> TimeInterval? {
        if let string = value as? String, let number = Double(string) { return number / 1000 }
        if let number = value as? NSNumber { return number.doubleValue / 1000 }
        return nil
    }

    static func parse(_ root: Any?) -> TrackLyrics {
        guard let shelf = MusicParser.firstObject(root, "musicDescriptionShelfRenderer") else { return .unavailable }
        let text = MusicParser.text(shelf["description"]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return .unavailable }
        let source = MusicParser.text(shelf["footer"]).trimmingCharacters(in: .whitespacesAndNewlines)
        let cleaned = source.replacingOccurrences(of: #"(?i)^source\s*:\s*"#, with: "", options: .regularExpression)
        return .youtube(text, source: cleaned.isEmpty ? "YouTube Music" : cleaned)
    }
}

enum LyricsSourcePriority {
    static func choose(lrc: TrackLyrics, youtube: TrackLyrics) -> TrackLyrics {
        if case .synced = lrc { return lrc }
        return youtube == .unavailable ? lrc : youtube
    }
}

enum LRCParser {
    static func parse(_ raw: String) -> [LyricLine] {
        let stamp = try! NSRegularExpression(pattern: #"\[(\d+):([0-5]?\d)(?:[.:](\d{1,3}))?\]"#)
        let offsetPattern = try! NSRegularExpression(pattern: #"(?i)\[offset\s*:\s*([+-]?\d+)\s*\]"#)
        let whole = raw as NSString
        let offset = offsetPattern.firstMatch(in: raw, range: NSRange(location: 0, length: whole.length))
            .flatMap { Double(whole.substring(with: $0.range(at: 1))) }.map { $0 / 1000 } ?? 0
        var entries: [(line: LyricLine, order: Int)] = []
        for source in raw.components(separatedBy: .newlines) {
            let ns = source as NSString
            let matches = stamp.matches(in: source, range: NSRange(location: 0, length: ns.length))
            guard let last = matches.last else { continue }
            let (text, wordTimes) = words(ns.substring(from: NSMaxRange(last.range)), offset: offset)
            for match in matches {
                guard let minutes = Double(ns.substring(with: match.range(at: 1))),
                      let seconds = Double(ns.substring(with: match.range(at: 2))) else { continue }
                let fraction = match.range(at: 3).location == NSNotFound ? 0 :
                    Double("0." + ns.substring(with: match.range(at: 3))) ?? 0
                let time = max(0, minutes * 60 + seconds + fraction + offset)
                // Word stamps belong to the first timestamp only (repeated lines are rare and line-level).
                entries.append((LyricLine(time: time, text: text, wordTimes: match == matches.first ? wordTimes : nil), entries.count))
            }
        }
        return entries.sorted { $0.line.time == $1.line.time ? $0.order < $1.order : $0.line.time < $1.line.time }
            .map(\.line)
    }

    /// Enhanced LRC: «<00:12.30>Word <00:12.80>next». Returns plain text and
    /// one start time per word, or nil when the line has no word stamps.
    static func words(_ raw: String, offset: TimeInterval) -> (String, [TimeInterval]?) {
        let pattern = try! NSRegularExpression(pattern: #"<(\d+):([0-5]?\d)(?:[.:](\d{1,3}))?>"#)
        let ns = raw as NSString
        let matches = pattern.matches(in: raw, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return (raw.trimmingCharacters(in: .whitespaces), nil) }
        var words: [String] = []
        var times: [TimeInterval] = []
        for (index, match) in matches.enumerated() {
            guard let minutes = Double(ns.substring(with: match.range(at: 1))),
                  let seconds = Double(ns.substring(with: match.range(at: 2))) else { continue }
            let fraction = match.range(at: 3).location == NSNotFound ? 0 : Double("0." + ns.substring(with: match.range(at: 3))) ?? 0
            let end = index + 1 < matches.count ? matches[index + 1].range.location : ns.length
            let chunk = ns.substring(with: NSRange(location: NSMaxRange(match.range), length: end - NSMaxRange(match.range)))
            for word in chunk.split(whereSeparator: \.isWhitespace) {
                words.append(String(word))
                times.append(max(0, minutes * 60 + seconds + fraction + offset))
            }
        }
        let text = words.joined(separator: " ")
        return words.isEmpty ? (text, nil) : (text, times)
    }

    /// Last timestamp not after the playback position. -1 before the first line.
    static func activeIndex(_ lines: [LyricLine], at time: TimeInterval) -> Int {
        var low = 0, high = lines.count
        while low < high {
            let mid = low + (high - low) / 2
            if lines[mid].time <= time { low = mid + 1 } else { high = mid }
        }
        return low - 1
    }
}

struct LRCLIBRecord: Decodable, Sendable {
    let trackName: String?
    let artistName: String?
    let albumName: String?
    let duration: Double?
    let instrumental: Bool?
    let plainLyrics: String?
    let syncedLyrics: String?

    var lyrics: TrackLyrics {
        if instrumental == true { return .unavailable }
        if let syncedLyrics {
            let lines = LRCParser.parse(syncedLyrics)
            if lines.contains(where: { !$0.text.isEmpty }) { return .synced(lines) }
        }
        if let plainLyrics, !plainLyrics.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .plain(plainLyrics)
        }
        return .unavailable
    }
}

enum LyricsMatch {
    static func cleaned(_ value: String) -> String {
        value.replacingOccurrences(of: #"(?i)\s*(?:[\(\[]\s*(?:feat\.?|ft\.?|featuring)\s+[^\)\]]+[\)\]]|\s+(?:feat\.?|ft\.?|featuring)\s+.+)$"#,
                                   with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Title without trailing "(…)", "[…]" or " - …" labels (remaster, edit).
    static func bareTitle(_ value: String) -> String {
        var result = cleaned(value)
        for _ in 0..<3 {
            result = result.replacingOccurrences(of: #"\s*(?:[\(\[][^\)\]]*[\)\]]|\s[-–]\s.*)$"#, with: "", options: .regularExpression)
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func sameTitle(_ name: String, _ wanted: String, bare wantedBare: String) -> Bool {
        let candidate = MusicCatalogMatch.normalize(cleaned(name))
        if candidate == wanted { return true }
        let bare = MusicCatalogMatch.normalize(bareTitle(name))
        return !bare.isEmpty && bare == wantedBare
    }

    /// "Artist" matches "Artist & Guest" / "Artist, Guest" (whole words).
    static func sameArtist(_ performer: String, _ wanted: String) -> Bool {
        let candidate = MusicCatalogMatch.normalize(cleaned(performer))
        if candidate == wanted { return true }
        return (" " + candidate + " ").contains(" " + wanted + " ") || (" " + wanted + " ").contains(" " + candidate + " ")
    }

    static func best(_ records: [LRCLIBRecord], artist: String, title: String, album: String?, duration: Double) -> LRCLIBRecord? {
        let wantedArtist = MusicCatalogMatch.normalize(cleaned(artist))
        let wantedTitle = MusicCatalogMatch.normalize(cleaned(title))
        let wantedAlbum = MusicCatalogMatch.normalize(album ?? "")
        let wantedBare = MusicCatalogMatch.normalize(bareTitle(title))
        guard duration > 0, !wantedArtist.isEmpty, !wantedTitle.isEmpty else { return nil }
        return records.filter {
            guard let seconds = $0.duration, abs(seconds - duration) <= 3,
                  let name = $0.trackName, let performer = $0.artistName else { return false }
            return sameTitle(name, wantedTitle, bare: wantedBare) && sameArtist(performer, wantedArtist)
        }.min {
            let a = abs(($0.duration ?? 0) - duration), b = abs(($1.duration ?? 0) - duration)
            if a != b { return a < b }
            let aAlbum = !wantedAlbum.isEmpty && MusicCatalogMatch.normalize($0.albumName ?? "") == wantedAlbum
            let bAlbum = !wantedAlbum.isEmpty && MusicCatalogMatch.normalize($1.albumName ?? "") == wantedAlbum
            return aAlbum && !bAlbum
        }
    }
}

/// Isolated from the UI; disk and decoding work never runs on the main actor.
actor LyricsClient {
    static let shared = LyricsClient()
    private struct Entry: Codable { let version: Int; let date: Date; let result: TrackLyrics }
    private let cacheVersion = 4
    private var memory: [String: Entry] = [:]
    private let directory: URL
    private let session: URLSession
    private let youtube = YTMusicClient(language: .en)
    private let ttl: TimeInterval = 7 * 24 * 60 * 60

    init(directory: URL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("lyrics", isDirectory: true),
         session: URLSession = .shared) {
        self.directory = directory
        self.session = session
    }

    func lyrics(for item: MusicItem, duration: TimeInterval) async throws -> TrackLyrics {
        try Task.checkCancellation()
        // YouTube video IDs are URL-safe. Encode anything else to prevent path traversal.
        let safeID = item.id.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95 }
            ? item.id : Data(item.id.utf8).base64EncodedString().replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "+", with: "-")
        let path = directory.appendingPathComponent(safeID + ".json")
        if let entry = memory[item.id], entry.version == cacheVersion, Date().timeIntervalSince(entry.date) < ttl { return entry.result }
        if let data = try? Data(contentsOf: path), let entry = try? JSONDecoder().decode(Entry.self, from: data),
           entry.version == cacheVersion, Date().timeIntervalSince(entry.date) < ttl {
            memory[item.id] = entry
            return entry.result
        }
        var lrc: TrackLyrics = .unavailable
        var lookupError: Error?
        let canMatchDuration = duration > 0 && duration.isFinite
        // YouTube Music's own timed lyrics come first: they are timed against
        // the exact audio we play, unlike LRCLIB entries for other releases.
        var yt: TrackLyrics = .unavailable
        do {
            yt = try await youtube.lyrics(for: item.id)
        } catch {
            try Task.checkCancellation()
            lookupError = error
        }
        if case .synced = yt {
            return store(yt, item: item, path: path)
        }
        if canMatchDuration {
            do {
                lrc = try await lrclib(for: item, duration: duration)
            } catch {
                try Task.checkCancellation()
                lookupError = lookupError ?? error
            }
        }
        let result = LyricsSourcePriority.choose(lrc: lrc, youtube: yt)
        try Task.checkCancellation()
        if let lookupError {
            if result == .unavailable { throw lookupError }
            // Do not cache a lower-priority answer when a provider failed.
            return result
        }
        // Missing duration is temporary; don't cache a lower-priority result yet.
        guard canMatchDuration else { return result }
        return store(result, item: item, path: path)
    }

    private func store(_ result: TrackLyrics, item: MusicItem, path: URL) -> TrackLyrics {
        let entry = Entry(version: cacheVersion, date: Date(), result: result)
        memory[item.id] = entry
        if memory.count > 256, let oldest = memory.min(by: { $0.value.date < $1.value.date })?.key { memory.removeValue(forKey: oldest) }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(entry) { try? data.write(to: path, options: .atomic) }
        return result
    }

    private func lrclib(for item: MusicItem, duration: TimeInterval) async throws -> TrackLyrics {
        let title = LyricsMatch.cleaned(MusicCatalogMatch.title(item))
        let artist = LyricsMatch.cleaned(MusicCatalogMatch.artist(item))
        guard !artist.isEmpty, !title.isEmpty else { return .unavailable }
        let common = [URLQueryItem(name: "track_name", value: title), URLQueryItem(name: "artist_name", value: artist)]
        let exact = common + [URLQueryItem(name: "album_name", value: item.album?.title ?? ""),
                              URLQueryItem(name: "duration", value: String(Int(duration.rounded())))]
        let response = try await request("get", query: exact)
        var fallback: TrackLyrics = .unavailable
        if (200..<300).contains(response.status) {
            let record = try JSONDecoder().decode(LRCLIBRecord.self, from: response.data)
            if case .synced = record.lyrics { return record.lyrics }
            fallback = record.lyrics
        } else if response.status != 404 {
            throw URLError(.badServerResponse)
        }
        // The exact lookup misses when YouTube's album or duration differs a
        // little; search by name, then by a free query, preferring timed lyrics.
        let searches = [common, [URLQueryItem(name: "q", value: artist + " " + LyricsMatch.bareTitle(title))]]
        for query in searches {
            // A failed broader search must not hide what was already found.
            let search = try? await request("search", query: query)
            try Task.checkCancellation()
            guard let search, (200..<300).contains(search.status),
                  let records = try? JSONDecoder().decode([LRCLIBRecord].self, from: search.data) else { continue }
            let synced = records.filter { if case .synced = $0.lyrics { return true }; return false }
            if let best = LyricsMatch.best(synced, artist: artist, title: title, album: item.album?.title, duration: duration) {
                return best.lyrics
            }
            if fallback == .unavailable,
               let best = LyricsMatch.best(records, artist: artist, title: title, album: item.album?.title, duration: duration) {
                fallback = best.lyrics
            }
        }
        return fallback
    }

    private func request(_ endpoint: String, query: [URLQueryItem]) async throws -> (data: Data, status: Int) {
        var parts = URLComponents()
        parts.scheme = "https"
        parts.host = "lrclib.net"
        parts.path = "/api/" + endpoint
        parts.queryItems = query
        guard let url = parts.url else { throw URLError(.badURL) }
        var request = URLRequest(url: url, timeoutInterval: 12)
        request.setValue("CINE (https://github.com/funnymataleao/cine-app)", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, http.statusCode)
    }
}

/// Precomputed word weights and binary line lookup. Only meaningful changes
/// are published by the playback-clock observer in the lyrics view.
struct LyricsTimeline: Sendable {
    struct Position: Equatable { let line: Int; let word: Int; let pauseStep: Int; var wordProgress: Double = 0 }
    let lines: [LyricLine]
    let words: [[String]]
    private let thresholds: [[Double]]

    init(lines: [LyricLine]) {
        self.lines = lines
        words = lines.map { $0.text.split(whereSeparator: \.isWhitespace).map(String.init) }
        thresholds = words.map { row in
            let total = Double(max(1, row.reduce(0) { $0 + $1.count }))
            var prefix = 0
            return row.map { word in
                defer { prefix += word.count }
                return Double(prefix) / total
            }
        }
    }

    /// True only when the source gave real per-word times for this line.
    func isWordTimed(_ index: Int) -> Bool {
        lines.indices.contains(index) && lines[index].wordTimes?.count == words[index].count && !words[index].isEmpty
    }

    func position(at time: TimeInterval, duration: TimeInterval) -> Position {
        let line = LRCParser.activeIndex(lines, at: time)
        guard lines.indices.contains(line) else { return Position(line: -1, word: -1, pauseStep: 0) }
        let next = line + 1 < lines.count ? lines[line + 1].time : max(lines[line].time + 0.3, duration)
        if isWordTimed(line), let times = lines[line].wordTimes {
            var word = -1
            for (index, start) in times.enumerated() where start <= time { word = index }
            guard word >= 0 else { return Position(line: line, word: 0, pauseStep: 0, wordProgress: 0) }
            let start = times[word]
            let end = word + 1 < times.count ? times[word + 1] : min(next, start + max(0.35, Double(words[line][word].count) * 0.09))
            let progress = min(1, max(0, (time - start) / max(0.05, end - start)))
            return Position(line: line, word: word, pauseStep: 0, wordProgress: progress)
        }
        let gap = max(0.3, next - lines[line].time)
        let starts = thresholds[line]
        // Words are sung in roughly 0.1 s per character, not spread over the
        // whole gap to the next line (which often includes an instrumental).
        let characters = Double(words[line].reduce(0) { $0 + $1.count })
        let cue = lines[line].end.map { $0 - lines[line].time }.flatMap { $0 > 0.2 ? $0 : nil }
        let sung = starts.isEmpty ? gap : min(gap, cue ?? max(1.2, characters * 0.1))
        let fraction = min(1, max(0, (time - lines[line].time) / sung))
        var low = 0, high = starts.count
        while low < high {
            let mid = low + (high - low) / 2
            if starts[mid] <= fraction { low = mid + 1 } else { high = mid }
        }
        let word = low - 1
        let start = word >= 0 ? starts[word] : 0
        let end = low < starts.count ? starts[low] : 1
        let progress = word >= 0 ? min(1, max(0, (fraction - start) / max(0.000001, end - start))) : 0
        return Position(line: line, word: word, pauseStep: starts.isEmpty ? Int(fraction * 12) : 0, wordProgress: progress)
    }
}

extension LyricsTimeline {
    /// Untimed lyrics: spread lines over the track by length (intro and outro
    /// left free), so the column can still follow the song approximately.
    static func estimated(_ text: String, duration: TimeInterval) -> LyricsTimeline {
        let rows = text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard !rows.isEmpty else { return LyricsTimeline(lines: []) }
        let total = duration > 30 ? duration : 180
        let start = total * 0.07, end = total * 0.93
        let weights = rows.map { Double($0.count) + 8 }
        let sum = weights.reduce(0, +)
        var time = start
        var lines: [LyricLine] = []
        for (row, weight) in zip(rows, weights) {
            lines.append(LyricLine(time: time, text: row))
            time += (end - start) * weight / sum
        }
        return LyricsTimeline(lines: lines)
    }
}
