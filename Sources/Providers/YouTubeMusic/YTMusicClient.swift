import Foundation

actor YTMusicClient {
    private let language: AppLanguage
    private let browseRegion: String
    private let profileID: UUID?
    private var visitors: [String: String] = [:]
    private let feedTTL: TimeInterval = 30 * 60
    private let collectionTTL: TimeInterval = 6 * 3600

    init(language: AppLanguage, browseRegion: String = "US", profileID: UUID? = nil) {
        self.language = language
        self.browseRegion = browseRegion
        self.profileID = profileID
    }

    private func request(_ endpoint: String, _ extra: MusicObject, ttl: TimeInterval = 0, region: String? = nil,
                         profileLanguage: Bool = false) async throws -> MusicObject {
        guard let url = URL(string: "https://music.youtube.com/youtubei/v1/\(endpoint)?alt=json") else { throw MusicError.network }
        let country = (profileID == nil ? region : nil) ?? Locale.current.region?.identifier ?? "US"
        // The home feed keeps the browse region (gl) but speaks the profile language (hl).
        let requestLanguage = profileID == nil && region == "US" && !profileLanguage ? "en" : language.rawValue
        let visitorKey = "ytmusic.visitor.\(country).\(requestLanguage)"
        let visitor = profileID == nil ? (visitors[visitorKey] ?? UserDefaults.standard.string(forKey: visitorKey)) : nil
        var client: MusicObject = ["clientName": "WEB_REMIX", "clientVersion": YouTubeClients.musicVersion,
                                   "hl": requestLanguage, "gl": country]
        if let visitor { client["visitorData"] = visitor }
        var body: MusicObject = ["context": ["client": client, "user": MusicObject()]]
        body.merge(extra) { _, rhs in rhs }
        let data = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        var req = URLRequest(url: url, timeoutInterval: 15)
        req.httpMethod = "POST"
        req.httpBody = data
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue(YouTubeClients.webAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("https://music.youtube.com", forHTTPHeaderField: "Origin")
        req.setValue("https://music.youtube.com/", forHTTPHeaderField: "Referer")
        if let visitor { req.setValue(visitor, forHTTPHeaderField: "X-Goog-Visitor-Id") }
        if let profileID {
            return try await YouTubeAccount.shared.musicResponse(req, profile: profileID)
        }
        let cacheKey = "ytmusic:\(language.rawValue):\(endpoint):\(String(decoding: data, as: UTF8.self))"
        let response = try await HTTPClient.shared.decode(MusicJSON.self, request: req, cacheKey: cacheKey, ttl: ttl)
        let json = MusicParser.object(response.value)
        guard !json.isEmpty else { throw MusicError.parse }
        if let value = MusicParser.path(json, "responseContext", "visitorData") as? String, !value.isEmpty {
            visitors[visitorKey] = value
            UserDefaults.standard.set(value, forKey: visitorKey)
        }
        return json
    }

    func home(continuation: String? = nil) async throws -> MusicFeed {
        if let continuation {
            return MusicParser.feed(try await request("browse", ["continuation": continuation], ttl: feedTTL, region: browseRegion), browseID: "FEmusic_home")
        }
        let initial = MusicParser.feed(try await request("browse", ["browseId": "FEmusic_home"], ttl: feedTTL, region: browseRegion), browseID: "FEmusic_home")
        var shelves = initial.shelves
        var token = initial.continuation
        var seen = Set<String>()
        for _ in 0..<2 {
            guard let next = token, seen.insert(next).inserted, !Task.isCancelled else { break }
            do {
                let page = try await home(continuation: next)
                shelves += page.shelves
                token = page.continuation
            } catch {
                if Task.isCancelled { throw CancellationError() }
                break
            }
        }
        guard !shelves.isEmpty else { throw MusicError.parse }
        return MusicFeed(shelves: shelves, continuation: token)
    }

    /// The YouTube Music style home: chips and shelves of FEmusic_home (or of
    /// a chip's feed when `params` is set), up to `pages` continuation pages.
    func homePage(params: String? = nil, pages: Int = 5) async throws -> MusicHomePage {
        var body: MusicObject = ["browseId": "FEmusic_home"]
        if let params { body["params"] = params }
        var page = MusicHomeParser.page(try await request("browse", body, ttl: feedTTL, region: browseRegion, profileLanguage: true))
        var token = page.continuation
        var seen = Set<String>()
        for _ in 1..<max(1, pages) {
            guard let next = token, seen.insert(next).inserted, !Task.isCancelled else { break }
            do {
                let more = MusicHomeParser.page(try await request("browse", ["continuation": next], ttl: feedTTL, region: browseRegion,
                                                                          profileLanguage: true))
                page.shelves += more.shelves
                if page.chips.isEmpty { page.chips = more.chips }
                token = more.continuation
            } catch {
                if Task.isCancelled { throw CancellationError() }
                break
            }
        }
        page.shelves = MusicHomeParser.renumbered(page.shelves)
        page.continuation = token
        guard !page.shelves.isEmpty else { throw MusicError.parse }
        return page
    }

    /// A home shelf's full list (its «More» page), up to `limit` new items.
    func homeShelfMore(_ shelf: MusicHomeShelf, limit: Int) async throws -> [MusicItem] {
        guard let id = shelf.moreBrowseID else { return [] }
        var body: MusicObject = ["browseId": id]
        if let params = shelf.moreParams { body["params"] = params }
        let root = try await request("browse", body, ttl: feedTTL, region: browseRegion, profileLanguage: true)
        var seen = Set(shelf.items.map { $0.kind.rawValue + ":" + $0.id })
        return Array(MusicHomeParser.moreItems(root, layout: shelf.layout)
            .filter { seen.insert($0.kind.rawValue + ":" + $0.id).inserted }.prefix(limit))
    }

    /// Authenticated music browse only. Never substitutes anonymous results.
    func personalLibrary(_ browseID: String, allowedKinds: Set<MusicItemKind>) async throws -> [MusicItem] {
        guard profileID != nil else { throw YouTubeAccountError.authorization }
        var result: [MusicItem] = []
        var seen = Set<String>()
        var pages = Set<String>()
        var body: MusicObject = ["browseId": browseID]
        repeat {
            try Task.checkCancellation()
            let root = try await request("browse", body)
            let items = MusicParser.feed(root, browseID: browseID).shelves.flatMap(\.items) +
                MusicParser.search(root, filter: .all)
            result += items.filter { allowedKinds.contains($0.kind) && seen.insert($0.id).inserted }
            guard let next = MusicParser.continuation(root), pages.insert(next).inserted else { break }
            body = ["continuation": next]
        } while pages.count < 50
        return result
    }

    func charts() async throws -> MusicFeed {
        MusicParser.feed(try await request("browse", ["browseId": "FEmusic_charts"], ttl: feedTTL, region: browseRegion), browseID: "FEmusic_charts")
    }
    func newReleases() async throws -> MusicFeed {
        let visitorKey = "ytmusic.visitor.\(browseRegion).\(browseRegion == "US" ? "en" : language.rawValue)"
        if visitors[visitorKey] == nil && UserDefaults.standard.string(forKey: visitorKey) == nil {
            _ = try? await request("browse", ["browseId": "FEmusic_home"], region: browseRegion)
        }
        return MusicParser.feed(try await request("browse", ["browseId": "FEmusic_new_releases"], ttl: feedTTL, region: browseRegion), browseID: "FEmusic_new_releases")
    }
    func moods() async throws -> [MusicMood] {
        MusicParser.moods(try await request("browse", ["browseId": "FEmusic_moods_and_genres"], ttl: feedTTL, region: browseRegion))
    }
    func mood(params: String) async throws -> MusicFeed {
        MusicParser.feed(try await request("browse", ["browseId": "FEmusic_moods_and_genres_category", "params": params], ttl: feedTTL, region: browseRegion),
                         browseID: "FEmusic_moods_and_genres_category")
    }

    static func filterParams(_ filter: MusicSearchFilter) -> String? {
        switch filter {
        case .all: return nil
        case .songs: return "EgWKAQIIAWoKEAkQBRAKEAMQBA%3D%3D"
        case .videos: return "EgWKAQIQAWoKEAkQChAFEAMQBA%3D%3D"
        case .albums: return "EgWKAQIYAWoKEAkQChAFEAMQBA%3D%3D"
        case .artists: return "EgWKAQIgAWoKEAkQChAFEAMQBA%3D%3D"
        case .playlists: return "EgeKAQQoAEABagoQCRAKEAUQAxAE"
        }
    }

    func search(_ query: String, filter: MusicSearchFilter = .all) async throws -> [MusicItem] {
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        var body: MusicObject = ["query": query]
        if let params = Self.filterParams(filter) { body["params"] = params }
        return MusicParser.search(try await request("search", body), filter: filter)
    }
    /// Match exact IDs against the Music song search. Category 10 from the
    /// general YouTube API alone does not establish that a video is a track.
    func verifiedLikedSongs(_ candidates: [MusicItem]) async -> [MusicItem] {
        var result: [MusicItem] = []
        // Bounded batches avoid flooding the public catalog.
        for start in stride(from: 0, to: candidates.count, by: 6) {
            if Task.isCancelled { break }
            let end = min(start + 6, candidates.count)
            let batch = Array(candidates[start..<end])
            let matches = await withTaskGroup(of: (Int, MusicItem?).self) { group in
                for (index, candidate) in batch.enumerated() {
                    group.addTask {
                        let query = candidate.title + " " + candidate.subtitle
                        let songs = try? await self.search(query, filter: .songs)
                        return (index, songs?.first(where: { $0.id == candidate.id && $0.kind == .song }))
                    }
                }
                var matched: [(Int, MusicItem?)] = []
                for await entry in group { matched.append(entry) }
                return matched.sorted { $0.0 < $1.0 }.compactMap { $0.1 }
            }
            result += matches
        }
        return result
    }

    func searchSuggestions(_ query: String) async throws -> [String] {
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        return MusicParser.suggestions(try await request("music/get_search_suggestions", ["input": query]))
    }
    func album(_ browseId: String) async throws -> MusicCollectionPage {
        try await collection(browseId, kind: .album)
    }
    func playlist(_ id: String) async throws -> MusicCollectionPage {
        try await collection(id.hasPrefix("VL") ? id : "VL" + id, kind: .playlist)
    }
    func verifiedPlaylists(_ items: [MusicItem]) async -> [String: [MusicItem]] {
        var verified: [String: [MusicItem]] = [:]
        for batch in stride(from: 0, to: items.count, by: 3) {
            guard !Task.isCancelled else { return verified }
            let page = items[batch..<min(batch + 3, items.count)]
            await withTaskGroup(of: (String, [MusicItem]).self) { group in
                for item in page {
                    group.addTask {
                        let id = item.id.hasPrefix("VL") ? item.id : "VL" + item.id
                        let root = try? await self.request("browse", ["browseId": id], ttl: self.collectionTTL)
                        let tracks = root.flatMap { try? MusicParser.collection($0, id: id, kind: .playlist) }?.tracks ?? []
                        return (item.id, tracks.filter(MusicCatalogMatch.isMusicTrack))
                    }
                }
                for await (id, tracks) in group where !tracks.isEmpty { verified[id] = tracks }
            }
        }
        return verified
    }

    private func collection(_ id: String, kind: MusicItemKind) async throws -> MusicCollectionPage {
        let root = try await request("browse", ["browseId": id], ttl: collectionTTL)
        let page = try MusicParser.collection(root, id: id, kind: kind)
        var tracks = page.tracks
        var token = page.continuation
        var seen = Set<String>()
        while let next = token, seen.insert(next).inserted {
            try Task.checkCancellation()
            do {
                let result = try await request("browse", ["continuation": next], ttl: collectionTTL)
                let more = MusicParser.collectionTracks(result)
                if more.isEmpty { break }
                tracks += more
                token = MusicParser.continuation(result)
            } catch {
                if Task.isCancelled { throw CancellationError() }
                break
            }
        }
        return MusicCollectionPage(item: page.item, description: page.description, year: page.year, trackCount: page.trackCount,
                                   totalDuration: page.totalDuration, tracks: tracks, continuation: token)
    }
    func artistShelf(_ shelf: MusicShelf) async throws -> [MusicItem] {
        guard let id = shelf.sourceBrowseID, let params = shelf.moreParams else { return shelf.items }
        let root = try await request("browse", ["browseId": id, "params": params], ttl: collectionTTL)
        let feed = MusicParser.feed(root, artistPage: true)
        var items = feed.shelves.flatMap(\.items)
        var seenTokens = Set<String>()
        var continuation = feed.continuation
        while let token = continuation, seenTokens.insert(token).inserted {
            try Task.checkCancellation()
            let next = MusicParser.feed(try await request("browse", ["continuation": token], ttl: collectionTTL), artistPage: true)
            items += next.shelves.flatMap(\.items)
            continuation = next.continuation
        }
        var seen = Set<String>()
        let kinds = Set(shelf.items.map(\.kind))
        return items.filter {
            (shelf.style == .songsGrid ? ($0.kind == .song || $0.kind == .video) : kinds.contains($0.kind)) &&
            seen.insert($0.id).inserted
        }
    }

    func artist(_ channelId: String) async throws -> MusicArtistPage {
        try MusicParser.artist(try await request("browse", ["browseId": channelId], ttl: collectionTTL), id: channelId)
    }
    func trackMetadata(_ videoID: String) async throws -> MusicItem {
        let root = try await request("next", ["videoId": videoID, "isAudioOnly": true,
                                              "enablePersistentPlaylistPanel": true], ttl: collectionTTL)
        if let item = MusicParser.radio(root).tracks.first(where: {
            $0.id == videoID && MusicCatalogMatch.isMusicTrack($0) && !$0.artists.isEmpty &&
            $0.album != nil && $0.thumbnail != nil
        }) { return item }
        throw MusicError.notFound
    }

    /// The anonymous WEB_REMIX player exposes a dedicated lyrics browse page.
    func lyrics(for videoId: String) async throws -> TrackLyrics {
        let next = try await request("next", ["videoId": videoId, "isAudioOnly": true,
                                              "enablePersistentPlaylistPanel": true], region: "US")
        guard let browseID = YouTubeLyricsParser.browseID(next) else { return .unavailable }
        try Task.checkCancellation()
        if let timed = try? await androidBrowse(browseID) {
            let lyrics = YouTubeLyricsParser.parseTimed(timed)
            if lyrics != .unavailable { return lyrics }
        }
        try Task.checkCancellation()
        let root = try await request("browse", ["browseId": browseID], region: "US")
        return YouTubeLyricsParser.parse(root)
    }

    /// The lyrics tab as the Android app sees it: only that client gets line
    /// timestamps (same approach as ytmusicapi's get_lyrics(timestamps=True)).
    private func androidBrowse(_ browseID: String) async throws -> MusicObject {
        guard let url = URL(string: "https://music.youtube.com/youtubei/v1/browse?alt=json") else { throw MusicError.network }
        let body: MusicObject = ["context": ["client": ["clientName": "ANDROID_MUSIC", "clientVersion": "7.21.50",
                                                        "hl": "en", "gl": "US"] as MusicObject, "user": MusicObject()] as MusicObject,
                                 "browseId": browseID]
        var req = URLRequest(url: url, timeoutInterval: 12)
        req.httpMethod = "POST"
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("https://music.youtube.com", forHTTPHeaderField: "Origin")
        let (data, response) = try await URLSession.shared.data(for: req)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw MusicError.network }
        let json = MusicParser.object(try JSONSerialization.jsonObject(with: data))
        guard !json.isEmpty else { throw MusicError.parse }
        return json
    }

    func radio(for videoId: String, playlistId: String? = nil) async throws -> (tracks: [MusicItem], continuation: String?) {
        try await radio(for: videoId, playlistId: playlistId, recommendationsOnly: false)
    }
    func radio(for videoId: String, playlistId: String? = nil, recommendationsOnly: Bool) async throws -> (tracks: [MusicItem], continuation: String?) {
        MusicParser.radio(try await request("next", ["videoId": videoId, "playlistId": playlistId ?? "RDAMVM" + videoId,
                                                     "isAudioOnly": true, "enablePersistentPlaylistPanel": true,
                                                     "tunerSettingValue": "AUTOMIX_SETTING_NORMAL"]), recommendationsOnly: recommendationsOnly)
    }
    func radioContinuation(_ token: String) async throws -> (tracks: [MusicItem], continuation: String?) {
        try await radioContinuation(token, recommendationsOnly: false)
    }
    func radioContinuation(_ token: String, recommendationsOnly: Bool) async throws -> (tracks: [MusicItem], continuation: String?) {
        MusicParser.radio(try await request("next", ["continuation": token, "isAudioOnly": true,
                                                     "enablePersistentPlaylistPanel": true, "tunerSettingValue": "AUTOMIX_SETTING_NORMAL"]), recommendationsOnly: recommendationsOnly)
    }
}
