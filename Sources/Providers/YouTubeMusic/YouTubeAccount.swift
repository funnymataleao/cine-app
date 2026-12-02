import Foundation
import Security

struct YouTubeDeviceCode: Decodable {
    let device_code: String
    let user_code: String
    let verification_url: URL
    let expires_in: Int
    let interval: Int?
}

struct YouTubeTokenResponse: Decodable {
    let access_token: String?
    let refresh_token: String?
    let expires_in: Int?
    let scope: String?
    let error: String?
}

struct YouTubeSavedToken: Codable {
    let access: String
    let refresh: String
    let expiresAt: Date
    var scope: String? = nil
}

struct YouTubeAccountPlaylist: Identifiable, Hashable {
    let id: String
    let title: String
    let subtitle: String
    let artwork: URL?
}

enum YouTubeAccountError: Error {
    case configuration, authorization, expired, network, response, storage
    case httpStatus(Int), unverifiedMusicSession
}

// Diagnostic output is limited to fixed endpoint labels and error categories.
func musicSyncDiagnostic(_ stage: String, error: Error? = nil, count: Int? = nil) {
    #if DEBUG
    guard ProcessInfo.processInfo.arguments.contains("-CINEMusicDiagnostics") ||
          ProcessInfo.processInfo.arguments.contains("-CINERecommendationDiagnostics") else { return }
    let status: String
    if let error {
        if let account = error as? YouTubeAccountError {
            switch account {
            case .httpStatus(let code): status = "HTTP " + String(code)
            case .unverifiedMusicSession: status = "account session not verified"
            case .configuration: status = "configuration"
            case .authorization: status = "authorization"
            case .expired: status = "expired"
            case .network: status = "network"
            case .response: status = "invalid response"
            case .storage: status = "storage"
            }
        } else if error is URLError { status = "network" }
        else { status = "parse or unavailable" }
    } else { status = "OK" + (count.map { " count=" + String($0) } ?? "") }
    FileHandle.standardError.write(Data(("CINE_MUSIC_SYNC " + stage + ": " + status + "\n").utf8))
    #endif
}

actor YouTubeAccount {
    static let shared = YouTubeAccount()
    static let readScope = "https://www.googleapis.com/auth/youtube.readonly"
    static let musicScope = "https://www.googleapis.com/auth/youtube"
    static func revisionKey(_ id: UUID) -> String { "music.youtube.revision." + id.uuidString }
    private let session = URLSession(configuration: .ephemeral)

    private static func configuration(_ key: String) -> String? {
        guard let value = Bundle.main.object(forInfoDictionaryKey: key) as? String,
              !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !value.contains("$(") else { return nil }
        return value
    }
    nonisolated static var configured: Bool {
        configuration("CineYouTubeOAuthClientID") != nil && configuration("CineYouTubeOAuthClientSecret") != nil
    }
    private func credentials() throws -> (String, String) {
        guard let id = Self.configuration("CineYouTubeOAuthClientID"),
              let secret = Self.configuration("CineYouTubeOAuthClientSecret") else { throw YouTubeAccountError.configuration }
        return (id, secret)
    }
    private func query(_ id: UUID) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: AppIdentity.bundleID + ".youtube",
         kSecAttrAccount as String: id.uuidString]
    }
    private func stored(_ id: UUID) -> YouTubeSavedToken? {
        var q = query(id)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess, let bytes = item as? Data else { return nil }
        return try? JSONDecoder().decode(YouTubeSavedToken.self, from: bytes)
    }
    private func save(_ token: YouTubeSavedToken, profile: UUID) throws {
        let bytes = try JSONEncoder().encode(token)
        let q = query(profile)
        let status = SecItemUpdate(q as CFDictionary, [kSecValueData as String: bytes] as CFDictionary)
        if status == errSecItemNotFound {
            var item = q
            item[kSecValueData as String] = bytes
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw YouTubeAccountError.storage }
        } else if status != errSecSuccess { throw YouTubeAccountError.storage }
    }
    func connected(_ profile: UUID) -> Bool { stored(profile) != nil }
    func hasMusicPermission(_ profile: UUID) -> Bool {
        stored(profile)?.scope?.split(separator: " ").contains(Substring(Self.musicScope)) == true
    }
    func signOut(_ profile: UUID) async {
        let saved = stored(profile)
        SecItemDelete(query(profile) as CFDictionary)
        if let saved { _ = try? await post("https://oauth2.googleapis.com/revoke", ["token": saved.refresh]) }
        changed(profile)
    }
    private func changed(_ profile: UUID) {
        MusicAccountSnapshot.clear(profileID: profile)
        let key = Self.revisionKey(profile)
        UserDefaults.standard.set(UserDefaults.standard.integer(forKey: key) + 1, forKey: key)
    }
    private func post(_ endpoint: String, _ fields: [String: String]) async throws -> Data {
        guard let url = URL(string: endpoint) else { throw YouTubeAccountError.response }
        var components = URLComponents()
        components.queryItems = fields.sorted(by: { $0.key < $1.key }).map { URLQueryItem(name: $0.key, value: $0.value) }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B").data(using: .utf8)
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode < 500 else { throw YouTubeAccountError.network }
        return data
    }
    func requestCode(musicAccess: Bool = false) async throws -> YouTubeDeviceCode {
        let (id, _) = try credentials()
        let data = try await post("https://oauth2.googleapis.com/device/code", [
            "client_id": id, "scope": musicAccess ? Self.musicScope : Self.readScope])
        return try JSONDecoder().decode(YouTubeDeviceCode.self, from: data)
    }
    func authorize(_ code: YouTubeDeviceCode, profile: UUID, musicAccess: Bool = false) async throws {
        let (id, secret) = try credentials()
        let deadline = Date().addingTimeInterval(TimeInterval(code.expires_in))
        var interval = max(5, code.interval ?? 5)
        while Date() < deadline {
            try await Task.sleep(for: .seconds(interval))
            try Task.checkCancellation()
            let data = try await post("https://oauth2.googleapis.com/token", [
                "client_id": id, "client_secret": secret,
                "device_code": code.device_code,
                "grant_type": "urn:ietf:params:oauth:grant-type:device_code"])
            let response = try JSONDecoder().decode(YouTubeTokenResponse.self, from: data)
            try Task.checkCancellation()
            if let access = response.access_token, let refresh = response.refresh_token {
                let granted = response.scope ?? (musicAccess ? Self.musicScope : Self.readScope)
                if musicAccess && !granted.split(separator: " ").contains(Substring(Self.musicScope)) {
                    throw YouTubeAccountError.authorization
                }
                try save(YouTubeSavedToken(access: access, refresh: refresh,
                    expiresAt: Date().addingTimeInterval(TimeInterval(response.expires_in ?? 3600)),
                    scope: granted), profile: profile)
                changed(profile)
                return
            }
            switch response.error {
            case "authorization_pending": continue
            case "slow_down": interval += 5
            case "expired_token": throw YouTubeAccountError.expired
            default: throw YouTubeAccountError.authorization
            }
        }
        throw YouTubeAccountError.expired
    }
    private func accessToken(_ profile: UUID) async throws -> String {
        guard let old = stored(profile) else { throw YouTubeAccountError.authorization }
        if old.expiresAt.timeIntervalSinceNow > 60 { return old.access }
        let (id, secret) = try credentials()
        let data = try await post("https://oauth2.googleapis.com/token", [
            "client_id": id, "client_secret": secret, "refresh_token": old.refresh, "grant_type": "refresh_token"])
        let response = try JSONDecoder().decode(YouTubeTokenResponse.self, from: data)
        guard let access = response.access_token else {
            if response.error == "invalid_grant" { SecItemDelete(query(profile) as CFDictionary); changed(profile) }
            throw YouTubeAccountError.authorization
        }
        guard stored(profile)?.refresh == old.refresh else { throw YouTubeAccountError.authorization }
        try save(YouTubeSavedToken(access: access, refresh: response.refresh_token ?? old.refresh,
                                  expiresAt: Date().addingTimeInterval(TimeInterval(response.expires_in ?? 3600)),
                                  scope: response.scope ?? old.scope), profile: profile)
        return access
    }
    // Use only the permission the user granted to this app. Private responses
    // are never stored in the shared HTTP cache or anonymous visitor store.
    func musicResponse(_ request: URLRequest, profile: UUID) async throws -> MusicObject {
        guard let url = request.url, url.scheme == "https",
              url.host == "music.youtube.com", url.path.hasPrefix("/youtubei/v1/") else {
            throw YouTubeAccountError.response
        }
        let token = try await accessToken(profile)
        var authorized = request
        authorized.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        authorized.setValue(String(Int(Date().timeIntervalSince1970)), forHTTPHeaderField: "X-Goog-Request-Time")
        let (data, response) = try await session.data(for: authorized)
        guard let http = response as? HTTPURLResponse else { throw YouTubeAccountError.response }
        guard (200..<300).contains(http.statusCode) else {
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-CINEMusicDiagnostics"),
               let json = try? JSONSerialization.jsonObject(with: data) as? MusicObject {
                let allowed = Set(["ACCESS_TOKEN_SCOPE_INSUFFICIENT", "PERMISSION_DENIED",
                                   "UNAUTHENTICATED", "SERVICE_DISABLED", "API_KEY_INVALID",
                                   "CONSUMER_INVALID", "ACCESS_TOKEN_TYPE_UNSUPPORTED",
                                   "INVALID_ARGUMENT", "RESOURCE_EXHAUSTED"])
                let error = MusicParser.object(json["error"])
                let labels = ([error["status"] as? String] +
                    MusicParser.values(error, named: "reason").map { $0 as? String })
                    .compactMap { $0 }.filter { allowed.contains($0) }
                for label in Set(labels).sorted() {
                    FileHandle.standardError.write(Data(("CINE_MUSIC_SYNC server classification: " + label + "\n").utf8))
                }
            }
            #endif
            throw YouTubeAccountError.httpStatus(http.statusCode)
        }
        guard let json = try JSONSerialization.jsonObject(with: data) as? MusicObject else { throw YouTubeAccountError.response }
        guard Self.isAuthenticatedMusicResponse(json) else { throw YouTubeAccountError.unverifiedMusicSession }
        return json
    }

    // Use the profile's explicitly granted Google permission with the television
    // music library format. This path does not import browser session material.
    private func tvBrowse(_ browseID: String, continuation: String? = nil, profile: UUID, language: AppLanguage) async throws -> MusicObject {
        var url = URLComponents(string: "https://music.youtube.com/youtubei/v1/browse")!
        url.queryItems = [URLQueryItem(name: "alt", value: "json")]
        if let continuation {
            url.queryItems? += [URLQueryItem(name: "ctoken", value: continuation), URLQueryItem(name: "continuation", value: continuation)]
        }
        guard let endpoint = url.url else { throw MusicError.network }
        var request = URLRequest(url: endpoint, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("https://music.youtube.com", forHTTPHeaderField: "Origin")
        request.setValue("Mozilla/5.0 (ChromiumStylePlatform) Cobalt/Version", forHTTPHeaderField: "User-Agent")
        let body: MusicObject = ["browseId": browseID, "context": [
            "client": ["clientName": "TVHTML5", "clientVersion": "7.20250923.13.00", "hl": language.rawValue],
            "user": MusicObject()
        ]]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return try await musicResponse(request, profile: profile)
    }

    /// The account's playlists from its TV music home (the first page plus up
    /// to `pages - 1` more); the video shelves there are left out.
    func tvHomeTopics(profile: UUID, language: AppLanguage, pages: Int = 3) async throws -> [MusicHomeShelf] {
        var shelves: [MusicHomeShelf] = []
        var next: String?
        var visited = Set<String>()
        for _ in 0..<max(1, pages) {
            try Task.checkCancellation()
            let page = try await tvBrowse("FEtopics_music", continuation: next, profile: profile, language: language)
            let parsed = MusicHomeParser.topics(page)
            shelves += parsed.shelves
            guard let token = parsed.continuation, visited.insert(token).inserted else { break }
            next = token
        }
        return MusicHomeParser.accountPlaylists(MusicHomeParser.renumbered(shelves))
    }

    func tvLibrary(_ browseID: String, allowedKinds: Set<MusicItemKind>, profile: UUID, language: AppLanguage) async throws -> [MusicItem] {
        var result: [MusicItem] = []
        var seen = Set<String>(), visited = Set<String>()
        var next: String?
        repeat {
            try Task.checkCancellation()
            let page = try await tvBrowse(browseID, continuation: next, profile: profile, language: language)
            let (items, token) = try TVMusicLibraryParser.library(page)
            result += items.filter { allowedKinds.contains($0.kind) && seen.insert($0.id).inserted }
            next = token.flatMap { visited.insert($0).inserted ? $0 : nil }
        } while next != nil && visited.count < 50
        return result
    }

    func tvPlaylistHasMusic(_ item: MusicItem, profile: UUID, language: AppLanguage) async throws -> Bool {
        let id = item.playlistId ?? item.id
        let browseID = id.hasPrefix("VL") ? id : "VL" + id
        var next: String?
        var visited = Set<String>()
        repeat {
            try Task.checkCancellation()
            let page = try await tvBrowse(browseID, continuation: next, profile: profile, language: language)
            let (items, token) = try TVMusicLibraryParser.playlist(page)
            if items.contains(where: MusicCatalogMatch.isMusicTrack) { return true }
            next = token.flatMap { visited.insert($0).inserted ? $0 : nil }
        } while next != nil && visited.count < 30
        return false
    }

    func tvPlaylist(_ item: MusicItem, profile: UUID, language: AppLanguage) async throws -> MusicCollectionPage {
        let id = item.playlistId ?? item.id
        let browseID = id.hasPrefix("VL") ? id : "VL" + id
        var tracks: [MusicItem] = []
        var visited = Set<String>()
        var next: String?
        repeat {
            try Task.checkCancellation()
            let page = try await tvBrowse(browseID, continuation: next, profile: profile, language: language)
            let (items, token) = try TVMusicLibraryParser.playlist(page)
            tracks += items.filter { $0.kind == .song || $0.kind == .video }
            next = token.flatMap { visited.insert($0).inserted ? $0 : nil }
        } while next != nil && visited.count < 100
        return MusicCollectionPage(item: item, description: nil, year: nil, trackCount: tracks.count,
                                   totalDuration: nil, tracks: tracks, continuation: nil)
    }

    nonisolated static func isAuthenticatedMusicResponse(_ json: MusicObject) -> Bool {
        guard json["error"] == nil else { return false }
        let context = MusicParser.object(json["responseContext"])
        let loggedOut = MusicParser.path(context, "mainAppWebResponseContext", "loggedOut") as? Bool
        let tracking = MusicParser.array(context["serviceTrackingParams"])
            .flatMap { MusicParser.array($0["params"]) }
            .filter { $0["key"] as? String == "logged_in" }
            .compactMap { $0["value"] as? String }
        if loggedOut == true || tracking.contains("0") { return false }
        return loggedOut == false || tracking.contains("1")
    }

    private func page(_ path: String, query: [URLQueryItem], profile: UUID) async throws -> [String: Any] {
        let token = try await accessToken(profile)
        var components = URLComponents(string: "https://www.googleapis.com/youtube/v3/" + path)!
        components.queryItems = query
        guard let url = components.url else { throw YouTubeAccountError.response }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw YouTubeAccountError.response }
        guard (200..<300).contains(http.statusCode) else { throw YouTubeAccountError.httpStatus(http.statusCode) }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw YouTubeAccountError.response }
        return json
    }
    private func pages(_ path: String, query: [URLQueryItem], profile: UUID) async throws -> [[String: Any]] {
        var result: [[String: Any]] = []
        var next: String?
        var visited = Set<String>()
        repeat {
            try Task.checkCancellation()
            var params = query + [URLQueryItem(name: "maxResults", value: "50")]
            if let next { params.append(URLQueryItem(name: "pageToken", value: next)) }
            let json = try await page(path, query: params, profile: profile)
            result += json["items"] as? [[String: Any]] ?? []
            next = json["nextPageToken"] as? String
        } while next.map({ visited.insert($0).inserted }) == true
        return result
    }
    static func artwork(_ snippet: [String: Any]) -> URL? {
        guard let thumbs = snippet["thumbnails"] as? [String: [String: Any]] else { return nil }
        for key in ["maxres", "standard", "high", "medium", "default"] {
            if let string = thumbs[key]?["url"] as? String, let url = URL(string: string), url.scheme == "https" { return url }
        }
        return nil
    }
    func playlists(_ profile: UUID) async throws -> [YouTubeAccountPlaylist] {
        let data = try await pages("playlists", query: [.init(name: "part", value: "snippet"), .init(name: "mine", value: "true")], profile: profile)
        return data.compactMap { row in
            guard let id = row["id"] as? String, let snippet = row["snippet"] as? [String: Any],
                  let title = snippet["title"] as? String else { return nil }
            return YouTubeAccountPlaylist(id: id, title: title, subtitle: snippet["channelTitle"] as? String ?? "", artwork: Self.artwork(snippet))
        }
    }
    func tracks(_ playlist: String, profile: UUID) async throws -> [MusicItem] {
        let data = try await pages("playlistItems", query: [.init(name: "part", value: "snippet,contentDetails"), .init(name: "playlistId", value: playlist)], profile: profile)
        return data.compactMap { row in
            guard let snippet = row["snippet"] as? [String: Any], let title = snippet["title"] as? String,
                  let details = row["contentDetails"] as? [String: Any], let id = details["videoId"] as? String,
                  !["Deleted video", "Private video"].contains(title) else { return nil }
            let artist = snippet["videoOwnerChannelTitle"] as? String ?? snippet["channelTitle"] as? String ?? ""
            return MusicItem(id: id, kind: .song, title: title, subtitle: artist,
                             artists: artist.isEmpty ? [] : [MusicArtistRef(id: nil, name: artist)], album: nil,
                             thumbnail: Self.artwork(snippet), duration: nil, explicit: false, playlistId: nil)
        }
    }
    func likedMusic(_ profile: UUID) async throws -> [MusicItem] {
        let data = try await pages("videos", query: [.init(name: "part", value: "snippet"), .init(name: "myRating", value: "like")], profile: profile)
        return data.compactMap { row in
            guard let id = row["id"] as? String, let s = row["snippet"] as? [String: Any],
                  s["categoryId"] as? String == "10", let title = s["title"] as? String else { return nil }
            let artist = s["channelTitle"] as? String ?? ""
            return MusicItem(id: id, kind: .song, title: title, subtitle: artist,
                             artists: artist.isEmpty ? [] : [MusicArtistRef(id: nil, name: artist)], album: nil,
                             thumbnail: Self.artwork(s), duration: nil, explicit: false, playlistId: nil)
        }
    }
}
