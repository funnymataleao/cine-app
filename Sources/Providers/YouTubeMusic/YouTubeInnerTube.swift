import Foundation

enum YouTubeClients {
    static let webAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15"
    static let visionAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15"
    static let visionVersion = "1.02"
    static let musicVersion = "1.20260304.03.00"
}

actor YouTubeInnerTube {
    static let shared = YouTubeInnerTube()
    private var innertube: (key: String, visitor: String?)?
    private let session: URLSession

    init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 6
        config.timeoutIntervalForResource = 8
        session = URLSession(configuration: config)
    }

    private func config(for videoID: String) async -> (key: String, visitor: String?)? {
        if let innertube { return innertube }
        var request = URLRequest(url: URL(string: "https://www.youtube.com/watch?v=\(videoID)&hl=en")!)
        request.setValue(YouTubeClients.webAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        guard let (data, _) = try? await session.data(for: request), let html = String(data: data, encoding: .utf8),
              let key = Self.capture("\"INNERTUBE_API_KEY\":\"([^\"]+)\"", in: html) else { return nil }
        let value = (key, Self.capture("\"VISITOR_DATA\":\"([^\"]+)\"", in: html))
        innertube = value
        return value
    }

    func player(videoId videoID: String) async throws -> [String: Any] {
        guard let config = await config(for: videoID),
              let endpoint = URL(string: "https://www.youtube.com/youtubei/v1/player?key=" + config.key) else { throw MusicError.network }
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("https://www.youtube.com", forHTTPHeaderField: "Origin")
        request.setValue("101", forHTTPHeaderField: "X-YouTube-Client-Name")
        request.setValue(YouTubeClients.visionVersion, forHTTPHeaderField: "X-YouTube-Client-Version")
        request.setValue(YouTubeClients.visionAgent, forHTTPHeaderField: "User-Agent")
        if let visitor = config.visitor { request.setValue(visitor, forHTTPHeaderField: "X-Goog-Visitor-Id") }
        let body: [String: Any] = [
            "videoId": videoID, "contentCheckOk": true, "racyCheckOk": true,
            "context": ["client": ["clientName": "VISIONOS", "clientVersion": YouTubeClients.visionVersion, "deviceMake": "Apple",
                                   "deviceModel": "RealityDevice17,1", "osName": "visionOS", "osVersion": "26.5.23O471",
                                   "hl": "en", "gl": "US"]],
            "playbackContext": ["contentPlaybackContext": ["html5Preference": "HTML5_PREF_WANTS"]]
        ]
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        guard let (data, response) = try? await session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            innertube = nil
            throw MusicError.network
        }
        if let streaming = json["streamingData"] as? [String: Any],
           let manifest = streaming["hlsManifestUrl"] as? String, URL(string: manifest) != nil {
            return json
        }
        innertube = nil
        return json
    }

    private static func capture(_ pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[range])
    }
}
