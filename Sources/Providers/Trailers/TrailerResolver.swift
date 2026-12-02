import Foundation
import CryptoKit

struct ITunesSearchResponse: Decodable {
    struct Result: Decodable {
        let trackName: String?
        let artistName: String?
        let collectionId: Int?
        let trackNumber: Int?
        let releaseDate: String?
        let previewUrl: String?

        var directVideo: URL? {
            guard let previewUrl, let url = URL(string: previewUrl), url.scheme == "https",
                  ["mp4", "m4v"].contains(url.pathExtension.lowercased()) else { return nil }
            return url
        }
    }
    let results: [Result]

    static func normalized(_ name: String) -> String {
        name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US"))
            .unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(String.init).joined()
    }

    func preview(year: Int, name: String) -> URL? {
        let normalized = Self.normalized(name)
        return results.first {
            guard let date = $0.releaseDate.flatMap({ Int($0.prefix(4)) }), let title = $0.trackName else { return false }
            return abs(date - year) <= 1 && Self.normalized(title) == normalized && $0.directVideo != nil
        }?.directVideo
    }

    func season(name: String) -> Int? {
        results.first { $0.artistName.map(Self.normalized) == Self.normalized(name) && $0.collectionId != nil }?.collectionId
    }

    var firstEpisode: URL? {
        results.filter { $0.trackNumber != nil }.sorted { ($0.trackNumber ?? Int.max) < ($1.trackNumber ?? Int.max) }.first?.directVideo
    }
}

/// Same approach as NuvioTV: take the title's official trailer key from TMDB
/// videos, ask YouTube's player endpoint as the visionOS client (which returns an
/// HLS master playlist with H.264/AAC variants) and hand that to AVPlayer.
actor TrailerResolver {
    static let shared = TrailerResolver()
    private struct Entry: Codable { let url: URL?; let date: Date }
    private let directory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("cine-trailers")
    private var memory: [String: Entry] = [:]
    private var youtubeTasks: [String: Task<URL?, Never>] = [:]
    private let session: URLSession
    // HLS URLs signed by YouTube expire after ~6 h; misses are retried sooner.
    private let hitTTL: TimeInterval = 3 * 3600
    private let missTTL: TimeInterval = 5 * 60

    init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 6
        config.timeoutIntervalForResource = 8
        session = URLSession(configuration: config)
    }

    func resolve(_ title: Title, language: AppLanguage, englishFallback: Bool = false) async -> URL? {
        let key = cacheKey(title, language: language) + (englishFallback ? ":en" : "")
        let file = cacheFile(key)
        let old = memory[key] ?? (try? JSONDecoder().decode(Entry.self, from: Data(contentsOf: file)))
        if let old, Date().timeIntervalSince(old.date) < (old.url == nil ? missTTL : hitTTL) { return old.url }
        let url = await withTaskGroup(of: URL?.self) { group in
            group.addTask { await self.find(title, language: language, englishFallback: englishFallback) }
            group.addTask { try? await Task.sleep(for: .seconds(10)); return nil }
            let result = await group.next() ?? nil
            group.cancelAll()
            return result
        }
        guard !Task.isCancelled else { return nil }
        let entry = Entry(url: url, date: .now)
        memory[key] = entry
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if url != nil, let data = try? JSONEncoder().encode(entry) { try? data.write(to: file, options: .atomic) }
        return url
    }

    func resolve(youTubeKey: String) async -> URL? {
        let key = "youtube:" + youTubeKey
        if let old = memory[key], Date().timeIntervalSince(old.date) < (old.url == nil ? missTTL : hitTTL) { return old.url }
        if let task = youtubeTasks[key] { return await task.value }
        let task = Task { await self.hls(youTubeKey) }
        youtubeTasks[key] = task
        let url = await task.value
        youtubeTasks[key] = nil
        memory[key] = Entry(url: url, date: .now)
        return url
    }

    // A TMDB "Trailer" label alone does not exclude portrait social clips.
    // Validate the actual HLS master resolution before displaying it in details.
    private var landscapeCache: [URL: Bool] = [:]
    private var landscapeTitles: [String: Entry] = [:]
    private var landscapeTasks: [String: Task<URL?, Never>] = [:]
    static func landscapeManifest(_ text: String) -> Bool {
        let pattern = #"RESOLUTION=(\d+)x(\d+)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return false }
        let matches = regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
        return matches.contains { match in
            guard let w = Range(match.range(at: 1), in: text),
                  let h = Range(match.range(at: 2), in: text),
                  let width = Double(text[w]), let height = Double(text[h]), height > 0 else { return false }
            return height >= 720 && width / height >= 1.33
        }
    }

    func isLandscape(_ url: URL) async -> Bool {
        if let cached = landscapeCache[url] { return cached }
        guard let (data, response) = try? await session.data(for: URLRequest(url: url, timeoutInterval: 8)),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let text = String(data: data, encoding: .utf8) else { return false }
        let valid = Self.landscapeManifest(text)
        landscapeCache[url] = valid
        return valid
    }

    func resolveLandscape(_ title: Title, language: AppLanguage) async -> URL? {
        let key = cacheKey(title, language: language)
        if let old = landscapeTitles[key], Date().timeIntervalSince(old.date) < (old.url == nil ? missTTL : hitTTL) { return old.url }
        if let task = landscapeTasks[key] { return await task.value }
        let task = Task { await self.findLandscape(title, language: language) }
        landscapeTasks[key] = task
        let url = await task.value
        landscapeTasks[key] = nil
        landscapeTitles[key] = Entry(url: url, date: .now)
        return url
    }
    private func findLandscape(_ title: Title, language: AppLanguage) async -> URL? {
        if let url = title.trailerURL, await isLandscape(url) { return url }
        if let url = await resolve(title, language: language, englishFallback: true), await isLandscape(url) { return url }
        guard !Task.isCancelled else { return nil }
        for key in await TMDBClient(language: language).trailerKeys(title, englishFallback: true).prefix(6) {
            guard !Task.isCancelled else { return nil }
            if let url = await resolve(youTubeKey: key), await isLandscape(url) { return url }
        }
        return nil
    }

    func invalidate(_ title: Title, language: AppLanguage, url: URL, englishFallback: Bool = false) {
        let landscapeKey = cacheKey(title, language: language)
        if landscapeTitles[landscapeKey]?.url == url { landscapeTitles[landscapeKey] = nil }
        landscapeCache[url] = nil
        for key in Array(memory.keys) where memory[key]?.url == url {
            memory[key] = nil
            try? FileManager.default.removeItem(at: cacheFile(key))
        }
        let key = cacheKey(title, language: language) + (englishFallback ? ":en" : "")
        let file = cacheFile(key)
        if let entry = try? JSONDecoder().decode(Entry.self, from: Data(contentsOf: file)), entry.url == url {
            try? FileManager.default.removeItem(at: file)
        }
    }

    private func cacheKey(_ title: Title, language: AppLanguage) -> String {
        "v9:" + title.id + ":" + language.tmdbCode
    }

    private func cacheFile(_ key: String) -> URL {
        directory.appendingPathComponent(SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined())
    }

    private func find(_ title: Title, language: AppLanguage, englishFallback: Bool) async -> URL? {
        // Fall through to the next candidate when a video cannot be resolved.
        // Prefer a trailer that really has 1080p: dubbed uploads are often 480–720p.
        var fallback: (url: URL, height: Int)?
        for videoID in await TMDBClient(language: language).trailerKeys(title, englishFallback: englishFallback).prefix(4) {
            guard !Task.isCancelled else { break }
            guard let url = await resolve(youTubeKey: videoID) else { continue }
            let height = await landscapeHeight(url)
            if height >= 1080 { return url }
            if fallback == nil || height > fallback!.height { fallback = (url, height) }
        }
        return fallback?.url
    }

    private var heights: [URL: Int] = [:]
    /// Tallest landscape variant in an HLS master playlist (0 when unknown).
    private func landscapeHeight(_ url: URL) async -> Int {
        if let cached = heights[url] { return cached }
        guard let (data, response) = try? await session.data(for: URLRequest(url: url, timeoutInterval: 4)),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let raw = String(data: data, encoding: .utf8),
              let regex = try? NSRegularExpression(pattern: #"RESOLUTION=(\d+)x(\d+)"#) else { return 0 }
        // Only variants AVPlayer can decode (H.264/HEVC); VP9 4K does not count.
        let playable = raw.components(separatedBy: "\n").filter {
            $0.hasPrefix("#EXT-X-STREAM-INF") && ($0.contains("avc1") || $0.contains("hvc1") || $0.contains("hev1"))
        }.joined(separator: "\n")
        let text = playable
        let best = regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match -> Int? in
            guard let w = Range(match.range(at: 1), in: text), let h = Range(match.range(at: 2), in: text),
                  let width = Double(text[w]), let height = Int(text[h]), height > 0,
                  width / Double(height) >= 1.33 else { return nil }
            return height
        }.max() ?? 0
        heights[url] = best
        return best
    }

    private func hls(_ videoID: String) async -> URL? {
        guard let json = try? await YouTubeInnerTube.shared.player(videoId: videoID),
              let streaming = json["streamingData"] as? [String: Any],
              let manifest = streaming["hlsManifestUrl"] as? String else { return nil }
        return URL(string: manifest)
    }
}
