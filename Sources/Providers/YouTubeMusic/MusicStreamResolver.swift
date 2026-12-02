import Foundation

actor MusicStreamResolver {
    static let shared = MusicStreamResolver()
    private struct Entry {
        let url: URL
        let expires: Date
    }
    private struct Pending {
        let id: UUID
        let task: Task<Entry, Error>
    }
    private var cache: [String: Entry] = [:]
    private var tasks: [String: Pending] = [:]

    func audioURL(for videoId: String) async throws -> URL {
        if let cached = cache[videoId], cached.expires > Date() { return cached.url }
        if let pending = tasks[videoId] { return try await pending.task.value.url }
        let id = UUID()
        let task = Task { try await Self.resolve(videoId) }
        tasks[videoId] = Pending(id: id, task: task)
        do {
            let entry = try await task.value
            if tasks[videoId]?.id == id {
                cache[videoId] = entry
                tasks[videoId] = nil
            }
            return entry.url
        } catch {
            if tasks[videoId]?.id == id { tasks[videoId] = nil }
            throw error
        }
    }

    func invalidate(_ videoId: String) {
        cache[videoId] = nil
        tasks[videoId]?.task.cancel()
        tasks[videoId] = nil
    }
    func invalidate(videoId: String) { invalidate(videoId) }

    private static func streaming(_ json: MusicObject) throws -> MusicObject {
        let status = MusicParser.object(json["playabilityStatus"])
        guard status["status"] as? String == "OK" else {
            throw MusicError.unplayable(status["reason"] as? String ?? "Unavailable")
        }
        guard let data = json["streamingData"] as? MusicObject else { throw MusicError.parse }
        return data
    }

    static func progressiveURL(_ json: MusicObject) throws -> URL? {
        let formats = MusicParser.array(try streaming(json)["adaptiveFormats"])
        for itag in [140, 139] {
            if let url = formats.first(where: { $0["itag"] as? Int == itag })?["url"] as? String,
               let parsed = URL(string: url), parsed.scheme == "https" { return parsed }
        }
        return nil
    }

    static func hlsAudioURL(_ master: String, baseURL: URL) -> URL? {
        let lines = master.split(whereSeparator: \.isNewline).map(String.init)
        for group in ["234", "233"] {
            for line in lines where line.hasPrefix("#EXT-X-MEDIA:") && line.contains("GROUP-ID=\"\(group)\"") {
                guard let range = line.range(of: #"URI="([^"]+)""#, options: .regularExpression) else { continue }
                let match = line[range]
                let raw = String(match.dropFirst(5).dropLast())
                if let url = URL(string: raw, relativeTo: baseURL)?.absoluteURL, url.scheme == "https" { return url }
            }
        }
        return nil
    }
    private static func resolve(_ videoId: String) async throws -> Entry {
        let json = try await YouTubeInnerTube.shared.player(videoId: videoId)
        let data = try streaming(json)
        let seconds = (data["expiresInSeconds"] as? String).flatMap(Double.init) ?? data["expiresInSeconds"] as? Double ?? 0
        let expiry = Date().addingTimeInterval(max(0, seconds - 600))
        if let url = try progressiveURL(json) { return Entry(url: url, expires: expiry) }
        guard let raw = data["hlsManifestUrl"] as? String, let master = URL(string: raw) else { throw MusicError.notFound }
        let (bytes, response) = try await URLSession.shared.data(for: URLRequest(url: master, timeoutInterval: 8))
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let manifest = String(data: bytes, encoding: .utf8), let url = hlsAudioURL(manifest, baseURL: master) else { throw MusicError.notFound }
        return Entry(url: url, expires: expiry)
    }

    func videoURL(for videoId: String) async throws -> URL {
        let data = try Self.streaming(try await YouTubeInnerTube.shared.player(videoId: videoId))
        guard let raw = data["hlsManifestUrl"] as? String, let url = URL(string: raw) else { throw MusicError.notFound }
        return url
    }
}
