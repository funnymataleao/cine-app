import Foundation

/// Where a title stands in the user's own library manager.
enum LibraryState: Equatable {
    case unavailable          // no manager connected for this kind of title
    case absent               // can be added
    case registered
    case requested            // Overseerr/Jellyseerr: waiting for approval
    case queued               // added, searching / waiting for a download
    case downloading(Int)     // percent
    case importing
    case available            // file is in the library
    case failed(String)

    var label: String {
        switch self {
        case .unavailable: ""
        case .absent: L("Add to Library")
        case .registered: L("Added to Radarr")
        case .requested: L("Requested")
        case .queued: L("In queue")
        case .importing: L("Importing…")
        case .downloading(let p): String(format: L("Downloading %d%%"), p)
        case .available: L("In Library")
        case .failed(let message): message
        }
    }
    var canAdd: Bool { if case .absent = self { return true }; if case .failed = self { return true }; return false }
}

struct ArrOption: Identifiable, Equatable {
    let id: Int
    let name: String
    var accessible: Bool? = nil
    var qualityID: Int? = nil
    var metadataID: Int? = nil
}

/// Radarr (movies) or Sonarr (series) of the user. Requests go to the user's own server;
/// the server decides what and how to download.
struct ArrClient {
    let kind: ServerKind
    let address: String
    let apiKey: String
    var http = LocalHTTP.shared

    static func configured(_ kind: ServerKind) -> ArrClient? {
        let c = ServerCredentials(kind: kind)
        guard [.radarr, .sonarr, .lidarr].contains(kind), c.status == .connected, !c.address.isEmpty, !c.token.isEmpty else { return nil }
        return ArrClient(kind: kind, address: c.address, apiKey: c.token)
    }

    // MARK: HTTP

    func timeout(for path: String, method: String) -> TimeInterval {
        if kind == .lidarr, method == "GET" {
            if path == "api/v1/rootfolder" { return 5 }
            if path == "api/v1/release" { return 90 }
        }
        guard kind == .radarr, method == "GET" else { return 20 }
        switch path {
        case "api/v3/release": return 90
        case "api/v3/rootfolder", "api/v3/movie": return 5
        default: return 20
        }
    }

    func request(_ path: String, query: [URLQueryItem] = [], method: String = "GET", body: Any? = nil) async throws -> Any {
        var req = URLRequest(url: try LocalHTTP.url(address, path: path, query: query), timeoutInterval: timeout(for: path, method: method))
        req.httpMethod = method
        req.setValue(apiKey, forHTTPHeaderField: "X-Api-Key")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let data: Data
        let http: HTTPURLResponse
        do {
            (data, http) = try await self.http.send(req)
        } catch TorrentFailure.slow where (kind == .radarr || kind == .lidarr) && !(method == "GET" && path == api + "release") {
            throw TorrentFailure.unavailable
        }
        if kind == .lidarr, method == "GET", path == "api/v1/album/lookup", [502, 503, 504].contains(http.statusCode) {
            throw LibraryFailure.metadataUnavailable
        }
        if [401, 403].contains(http.statusCode) { throw TorrentFailure.unauthorized }
        if (300..<400).contains(http.statusCode) { throw TorrentFailure.proxyLogin }
        guard (200..<300).contains(http.statusCode) else {
            let message = (try? JSONSerialization.jsonObject(with: data) as? [[String: Any]])?.first?["errorMessage"] as? String
            throw LibraryFailure.server(message ?? L("Server is not responding"))
        }
        return data.isEmpty ? [:] : try JSONSerialization.jsonObject(with: data)
    }

    // MARK: Settings

    var api: String { kind == .lidarr ? "api/v1/" : "api/v3/" }

    func qualityProfiles() async throws -> [ArrOption] {
        let list = try await request(api + "qualityprofile") as? [[String: Any]] ?? []
        return list.compactMap { o in (o["id"] as? Int).map { ArrOption(id: $0, name: o["name"] as? String ?? "") } }
    }
    func rootFolders() async throws -> [ArrOption] {
        let list = try await request(api + "rootfolder") as? [[String: Any]] ?? []
        return list.compactMap { o in
            guard let id = o["id"] as? Int, let path = o["path"] as? String else { return nil }
            let free = (o["freeSpace"] as? NSNumber)?.int64Value
            let name = free.map { path + " · " + ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) + " " + L("free") } ?? path
            return ArrOption(id: id, name: name, accessible: o["accessible"] as? Bool,
                             qualityID: o["defaultQualityProfileId"] as? Int, metadataID: o["defaultMetadataProfileId"] as? Int)
        }
    }
    static func rootPath(_ option: ArrOption) -> String { option.name.components(separatedBy: " · ").first ?? option.name }

    private var prefix: String { "cine.arr." + kind.rawValue + "." }
    var selectedProfileID: Int? {
        get { UserDefaults.standard.object(forKey: prefix + "profile") as? Int }
        nonmutating set { UserDefaults.standard.set(newValue, forKey: prefix + "profile") }
    }
    var selectedRootID: Int? {
        get { UserDefaults.standard.object(forKey: prefix + "root") as? Int }
        nonmutating set { UserDefaults.standard.set(newValue, forKey: prefix + "root") }
    }
    /// Saved choice, else a profile with "1080" in its name, else the first one.
    static func defaultProfile(_ profiles: [ArrOption], saved: Int?) -> ArrOption? {
        profiles.first { $0.id == saved } ?? profiles.first { $0.name.contains("1080") } ?? profiles.first
    }
    static func defaultRoot(_ roots: [ArrOption], saved: Int?) -> ArrOption? {
        roots.first { $0.id == saved } ?? roots.first
    }

    func checkedRoot() async throws -> ArrOption {
        let roots = try await rootFolders()
        guard let root = Self.defaultRoot(roots, saved: selectedRootID) else { throw LibraryFailure.notConfigured }
        guard root.accessible != false else { throw LibraryFailure.server(L("Library folder is inaccessible")) }
        return root
    }

    // MARK: State & add

    private func existing(_ title: Title) async throws -> [String: Any]? {
        if kind == .radarr {
            let list = try await request("api/v3/movie", query: [URLQueryItem(name: "tmdbId", value: String(title.tmdbID))]) as? [[String: Any]]
            return list?.first
        }
        guard let candidate = try await lookup(title), let tvdb = candidate["tvdbId"] as? Int, tvdb > 0 else { return nil }
        let list = try await request("api/v3/series", query: [URLQueryItem(name: "tvdbId", value: String(tvdb))]) as? [[String: Any]]
        return list?.first
    }

    private func lookup(_ title: Title) async throws -> [String: Any]? {
        if kind == .radarr {
            return try await request("api/v3/movie/lookup/tmdb", query: [URLQueryItem(name: "tmdbId", value: String(title.tmdbID))]) as? [String: Any]
        }
        var terms: [String] = []
        if let imdb = title.imdbID, imdb.hasPrefix("tt") { terms.append("imdb:" + imdb) }
        terms.append("tmdb:\(title.tmdbID)")
        terms.append(title.originalName ?? title.name)
        for term in terms {
            guard let list = try? await request("api/v3/series/lookup", query: [URLQueryItem(name: "term", value: term)]) as? [[String: Any]] else { continue }
            if term.hasPrefix("imdb:") || term.hasPrefix("tmdb:"), let first = list.first { return first }
            if let year = title.year, let hit = list.first(where: { ($0["year"] as? Int).map { abs($0 - year) <= 1 } ?? false }) { return hit }
            if let first = list.first { return first }
        }
        return nil
    }

    func state(_ title: Title) async -> LibraryState {
        do {
            guard let item = try await existing(title), let id = item["id"] as? Int else { return .absent }
            if kind == .radarr, item["hasFile"] as? Bool == true { return .available }
            if kind == .sonarr, let stats = item["statistics"] as? [String: Any],
               let percent = (stats["percentOfEpisodes"] as? NSNumber)?.doubleValue, percent >= 100 { return .available }
            let key = kind == .radarr ? "movieId" : "seriesId"
            let queue = (try? await request("api/v3/queue/details", query: [URLQueryItem(name: key, value: String(id))])) as? [[String: Any]] ?? []
            let size = queue.compactMap { ($0["size"] as? NSNumber)?.doubleValue }.reduce(0, +)
            let left = queue.compactMap { ($0["sizeleft"] as? NSNumber)?.doubleValue }.reduce(0, +)
            if size > 0 { return .downloading(max(0, min(99, Int(((size - left) / size * 100).rounded())))) }
            if kind == .sonarr, let stats = item["statistics"] as? [String: Any],
               (stats["episodeFileCount"] as? Int ?? 0) > 0 { return .available }
            if item["monitored"] as? Bool == false {
                return kind == .radarr ? .registered : .absent
            }
            return .queued
        } catch {
            return .failed((error as? TorrentFailure)?.message ?? (error as? LibraryFailure)?.message ?? L("Server is not responding"))
        }
    }

    func prepare(_ title: Title, searchAutomatically: Bool = false) async throws -> [String: Any] {
        let root = try await checkedRoot()
        if let item = try await existing(title) { return item }
        guard var item = try await lookup(title) else { throw LibraryFailure.notFound }
        let profiles = try await qualityProfiles()
        guard let profile = Self.defaultProfile(profiles, saved: selectedProfileID) else { throw LibraryFailure.notConfigured }
        item["qualityProfileId"] = profile.id
        item["rootFolderPath"] = Self.rootPath(root)
        item["monitored"] = searchAutomatically
        if kind == .radarr {
            item["minimumAvailability"] = item["minimumAvailability"] ?? "released"
            item["addOptions"] = ["searchForMovie": searchAutomatically]
            guard let created = try await request("api/v3/movie", method: "POST", body: item) as? [String: Any] else { throw TorrentFailure.invalidResponse }
            return created
        } else {
            item["seasonFolder"] = true
            if item["languageProfileId"] == nil { item["languageProfileId"] = 1 }
            item["addOptions"] = ["monitor": searchAutomatically ? "all" : "none", "searchForMissingEpisodes": searchAutomatically]
            guard let created = try await request("api/v3/series", method: "POST", body: item) as? [String: Any] else { throw TorrentFailure.invalidResponse }
            return created
        }
    }

    func add(_ title: Title) async throws {
        _ = try await prepare(title, searchAutomatically: true)
    }
}

/// Overseerr or Jellyseerr of the user: requests instead of direct adds.
struct SeerrClient {
    let kind: ServerKind
    let address: String
    let apiKey: String
    var http = LocalHTTP.shared

    static var configured: SeerrClient? {
        for kind in [ServerKind.overseerr, .jellyseerr] {
            let c = ServerCredentials(kind: kind)
            if c.status == .connected, !c.address.isEmpty, !c.token.isEmpty { return SeerrClient(kind: kind, address: c.address, apiKey: c.token) }
        }
        return nil
    }

    private func request(_ path: String, method: String = "GET", body: Any? = nil) async throws -> [String: Any] {
        var req = URLRequest(url: try LocalHTTP.url(address, path: path), timeoutInterval: 20)
        req.httpMethod = method
        req.setValue(apiKey, forHTTPHeaderField: "X-Api-Key")
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, http) = try await self.http.send(req)
        if [401, 403].contains(http.statusCode) { throw TorrentFailure.unauthorized }
        if (300..<400).contains(http.statusCode) { throw TorrentFailure.proxyLogin }
        guard (200..<300).contains(http.statusCode) else {
            let message = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["message"] as? String
            throw LibraryFailure.server(message ?? L("Server is not responding"))
        }
        return (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }

    /// Overseerr media status: 1 unknown, 2 pending, 3 processing, 4 partially available, 5 available.
    static func state(status: Int?, requests: Int) -> LibraryState {
        switch status {
        case 5?: .available
        case 4?: .available
        case 3?: .queued
        case 2?: .requested
        default: requests > 0 ? .requested : .absent
        }
    }

    func state(_ title: Title) async -> LibraryState {
        do {
            let info = try await request("api/v1/\(title.kind == .movie ? "movie" : "tv")/\(title.tmdbID)")
            let media = info["mediaInfo"] as? [String: Any]
            return Self.state(status: media?["status"] as? Int, requests: (media?["requests"] as? [Any])?.count ?? 0)
        } catch {
            return .failed((error as? TorrentFailure)?.message ?? (error as? LibraryFailure)?.message ?? L("Server is not responding"))
        }
    }

    func add(_ title: Title) async throws {
        var body: [String: Any] = ["mediaType": title.kind == .movie ? "movie" : "tv", "mediaId": title.tmdbID]
        if title.kind == .tv { body["seasons"] = "all" }
        _ = try await request("api/v1/request", method: "POST", body: body)
    }
}

enum LibraryFailure: Error {
    case notFound, notConfigured, metadataUnavailable, server(String)
    var message: String {
        switch self {
        case .metadataUnavailable: L("Lidarr is online, but album search is temporarily unavailable.")
        case .notFound: L("This title was not found on the server")
        case .notConfigured: L("Choose a folder and quality in the service settings")
        case .server(let message): message
        }
    }
}

/// One entry point for the "+" popup: Overseerr/Jellyseerr first, else Radarr/Sonarr.
enum LibraryManager {
    static func available(for kind: TitleKind) -> Bool {
        SeerrClient.configured != nil || ArrClient.configured(kind == .movie ? .radarr : .sonarr) != nil
    }
    static func state(_ title: Title) async -> LibraryState {
        if let arr = ArrClient.configured(title.kind == .movie ? .radarr : .sonarr) { return await arr.state(title) }
        if let seerr = SeerrClient.configured { return await seerr.state(title) }
        return .unavailable
    }
    static func add(_ title: Title) async throws {
        if let arr = ArrClient.configured(title.kind == .movie ? .radarr : .sonarr) { return try await arr.add(title) }
        if let seerr = SeerrClient.configured { return try await seerr.add(title) }
        throw LibraryFailure.notConfigured
    }
}

// MARK: Music library
struct MusicLibraryManager {
    let client: ArrClient
    static var configured: Self? { ArrClient.configured(.lidarr).map { Self(client: $0) } }

    static func albumTitle(_ item: MusicItem) -> String? {
        switch item.kind {
        case .album, .single: return item.title
        case .song, .video: return item.album?.title
        default: return nil
        }
    }

    static func exactMatches(_ candidates: [[String: Any]], album: String, artist: String) -> [[String: Any]] {
        let normalized = MusicCatalogMatch.normalize
        guard !normalized(album).isEmpty, !normalized(artist).isEmpty else { return [] }
        var seen = Set<String>()
        return candidates.filter { candidate in
            guard let title = candidate["title"] as? String,
                  let owner = candidate["artist"] as? [String: Any],
                  let name = owner["artistName"] as? String,
                  let id = candidate["foreignAlbumId"] as? String, !id.isEmpty,
                  normalized(title) == normalized(album), normalized(name) == normalized(artist) else { return false }
            return seen.insert(id).inserted
        }
    }

    static func accepts(_ type: String?, for kind: MusicItemKind) -> Bool {
        guard let type, !type.isEmpty else { return true }
        switch kind {
        case .album: return type.lowercased() != "single"
        case .single: return ["single", "ep"].contains(type.lowercased())
        default: return true
        }
    }

    static func preferred(_ matches: [[String: Any]], kind: MusicItemKind) -> [String: Any]? {
        let compatible = matches.filter { accepts($0["albumType"] as? String, for: kind) }
        let exact = compatible.filter { ($0["albumType"] as? String)?.lowercased() == kind.rawValue }
        let pool = exact.isEmpty ? compatible : exact
        return pool.count == 1 ? pool.first : nil
    }

    private func lookup(_ item: MusicItem) async throws -> [String: Any] {
        guard let album = Self.albumTitle(item) else { throw LibraryFailure.notFound }
        let artist = MusicCatalogMatch.artist(item)
        guard !artist.isEmpty else { throw LibraryFailure.notFound }
        // MusicBrainz search can miss «artist album» with Cyrillic or an
        // apostrophe (5'nizza «Пятница»): try the album and the artist alone too.
        var searchUnavailable = false
        func search(_ term: String) async throws -> [[String: Any]] {
            try Task.checkCancellation()
            do {
                return try await client.request("api/v1/album/lookup", query: [.init(name: "term", value: term)]) as? [[String: Any]] ?? []
            } catch LibraryFailure.metadataUnavailable {
                searchUnavailable = true
                return []
            }
        }
        for term in [artist + " " + album, album, artist] {
            let results = try await search(term)
            if let match = Self.preferred(Self.exactMatches(results, album: album, artist: artist), kind: item.kind) {
                return match
            }
            try Task.checkCancellation()
        }

        // Music providers often append an edition to the title of a MusicBrainz release group.
        let releaseGroup = album.replacingOccurrences(
            of: #"(?i)\s*[\(\[][^()\[\]]*\b(?:deluxe|expanded|anniversary|special) edition[\)\]]\s*$"#,
            with: "", options: .regularExpression
        )
        if let match = try await localAlbum(artist: artist, releaseGroup: releaseGroup, kind: item.kind) { return match }

        if let id = try await MusicArtistInfoService.shared.releaseGroupID(title: releaseGroup, artist: artist, kind: item.kind) {
            try Task.checkCancellation()
            let byID = try await search("lidarr:" + id.uuidString.lowercased())
            let verified = Self.exactMatches(byID, album: releaseGroup, artist: artist)
                .filter { ($0["foreignAlbumId"] as? String).flatMap(UUID.init(uuidString:)) == id }
            if let match = Self.preferred(verified, kind: item.kind) { return match }
        }
        if searchUnavailable { throw LibraryFailure.metadataUnavailable }
        throw LibraryFailure.server(L("No unique matching album on Lidarr"))
    }

    private func existing(_ foreignID: String) async throws -> [String: Any]? {
        let albums = try await client.request("api/v1/album", query: [.init(name: "foreignAlbumId", value: foreignID)]) as? [[String: Any]] ?? []
        return albums.first { $0["foreignAlbumId"] as? String == foreignID }
    }

    private func localAlbum(artist: String, releaseGroup: String, kind: MusicItemKind) async throws -> [String: Any]? {
        let libraryArtists = try await client.request("api/v1/artist") as? [[String: Any]] ?? []
        let artistIDs = libraryArtists.filter {
            MusicCatalogMatch.normalize($0["artistName"] as? String ?? "") == MusicCatalogMatch.normalize(artist)
        }.compactMap { $0["id"] as? Int }
        if artistIDs.count == 1, let artistID = artistIDs.first {
            let albums = try await client.request("api/v1/album", query: [.init(name: "artistId", value: String(artistID))]) as? [[String: Any]] ?? []
            let local = albums.filter {
                $0["artistId"] as? Int == artistID && $0["foreignAlbumId"] is String &&
                MusicCatalogMatch.normalize($0["title"] as? String ?? "") == MusicCatalogMatch.normalize(releaseGroup)
            }
            if let match = Self.preferred(local, kind: kind) { return match }
        }

        return nil
    }

    static func downloadState(album: [String: Any], queue: [[String: Any]]) -> LibraryState {
        guard let id = album["id"] as? Int, id > 0 else { return .absent }
        let stats = album["statistics"] as? [String: Any]
        // trackCount counts monitored tracks only. Manually picked albums
        // can have eight imported files and zero monitored tracks.
        let tracks = max(stats?["totalTrackCount"] as? Int ?? 0, stats?["trackCount"] as? Int ?? 0)
        let files = stats?["trackFileCount"] as? Int ?? 0
        if tracks > 0, files >= tracks { return .available }
        let matching = queue.filter { $0["albumId"] as? Int == id }
        guard !matching.isEmpty else { return .absent }
        if matching.allSatisfy({ row in
            let stage = (row["trackedDownloadState"] as? String)?.lowercased()
            return stage == "importpending" || stage == "importing" || row["status"] as? String == "completed"
        }) { return .importing }
        var size = 0.0, left = 0.0
        for row in matching {
            guard let bytes = (row["size"] as? NSNumber)?.doubleValue, bytes > 0,
                  let remaining = (row["sizeleft"] as? NSNumber)?.doubleValue, remaining >= 0 else { return .queued }
            size += bytes
            left += remaining
        }
        guard size.isFinite, left.isFinite else { return .queued }
        if left == 0 { return .importing }
        return .downloading(Int(max(0, min(99, (size - left) / size * 100))))
    }

    func state(albumID: Int) async throws -> LibraryState {
        guard let album = try await client.request("api/v1/album/\(albumID)") as? [String: Any],
              album["id"] as? Int == albumID else { throw TorrentFailure.invalidResponse }
        if Self.downloadState(album: album, queue: []) == .available { return .available }
        guard let queue = try await client.request("api/v1/queue/details", query: [.init(name: "albumId", value: String(albumID))]) as? [[String: Any]]
        else { throw TorrentFailure.invalidResponse }
        return Self.downloadState(album: album, queue: queue)
    }

    func localID(_ item: MusicItem) async throws -> Int? {
        guard let title = Self.albumTitle(item) else { return nil }
        let artist = MusicCatalogMatch.artist(item)
        guard !artist.isEmpty else { return nil }
        return try await localAlbum(artist: artist, releaseGroup: title, kind: item.kind)?["id"] as? Int
    }

    func prepare(_ item: MusicItem) async throws -> [String: Any] {
        let root = try await client.checkedRoot()
        var match = try await lookup(item)
        guard let foreignID = match["foreignAlbumId"] as? String else { throw LibraryFailure.notFound }
        if let album = try await existing(foreignID) { return album }
        let profiles = try await client.qualityProfiles()
        guard let quality = ArrClient.defaultProfile(profiles, saved: client.selectedProfileID ?? root.qualityID),
              let defaultMetadata = root.metadataID, defaultMetadata > 0 else { throw LibraryFailure.notConfigured }
        guard var artist = match["artist"] as? [String: Any] else { throw LibraryFailure.notFound }
        var metadata = defaultMetadata
        if let artistID = artist["foreignArtistId"] as? String {
            let artists = try await client.request("api/v1/artist", query: [.init(name: "foreignArtistId", value: artistID)]) as? [[String: Any]] ?? []
            let existingArtist = artists.first { $0["foreignArtistId"] as? String == artistID }
            metadata = existingArtist?["metadataProfileId"] as? Int ?? defaultMetadata
        }
        if (match["secondaryTypes"] as? [String])?.contains("Soundtrack") == true {
            let profile = try await client.request("api/v1/metadataprofile/\(metadata)") as? [String: Any]
            let secondaryTypes = profile?["secondaryAlbumTypes"] as? [[String: Any]] ?? []
            if let soundtrack = secondaryTypes.first(where: { ($0["albumType"] as? [String: Any])?["name"] as? String == "Soundtrack" }),
               soundtrack["allowed"] as? Bool == false {
                let name = profile?["name"] as? String ?? String(metadata)
                throw LibraryFailure.server(String(format: L("The Lidarr metadata profile %@ excludes soundtracks."), name))
            }
        }
        artist["metadataProfileId"] = metadata
        artist["qualityProfileId"] = quality.id
        artist["rootFolderPath"] = ArrClient.rootPath(root)
        artist["monitored"] = false
        artist["addOptions"] = ["monitor": "none", "searchForMissingAlbums": false]
        match["artist"] = artist
        match["monitored"] = false
        match["addOptions"] = ["searchForNewAlbum": false]
        _ = try await client.request("api/v1/album", method: "POST", body: match)
        guard let album = try await existing(foreignID) else { throw TorrentFailure.invalidResponse }
        return album
    }

}

// MARK: - Connect Radarr/Sonarr from Prowlarr or Overseerr

/// Reads Radarr/Sonarr connections the user already configured in their own Prowlarr
/// or Overseerr (with the key the user entered for it) and connects the same servers here.
enum LibraryAutoConnect {
    // Offer a host change only for a numeric LAN address and the user's
    // configured local Prowlarr. Never infer consent from a failed request.
    static func repairCandidate(_ kind: ServerKind, saved: String, prowlarr: String) -> String? {
        guard [.radarr, .lidarr].contains(kind), var target = URLComponents(string: saved),
              let ip = target.host?.split(separator: ".").compactMap({ UInt8($0) }),
              ip.count == 4, ip.map({ String($0) }).joined(separator: ".") == target.host,
              ip[0] == 10 || (ip[0] == 192 && ip[1] == 168) || (ip[0] == 172 && (16...31).contains(ip[1])),
              let source = URLComponents(string: prowlarr), let host = source.host,
              host.lowercased().hasSuffix(".local"), source.user == nil, source.password == nil,
              source.scheme == target.scheme else { return nil }
        target.host = host
        guard let address = target.string else { return nil }
        return sameHostCandidates(address, base: prowlarr, kind: kind).first
    }

    static func repairAddress(_ kind: ServerKind) -> String? {
        let source = ServerCredentials(kind: .prowlarr)
        guard source.status == .connected else { return nil }
        return repairCandidate(kind, saved: ServerCredentials(kind: kind).address, prowlarr: source.address)
    }

    @MainActor
    static func reconnect(_ kind: ServerKind, to address: String) async throws {
        let saved = ServerCredentials(kind: kind)
        let old = saved.address
        let token = saved.token
        guard address == repairAddress(kind) else { throw ServerFailure.invalidAddress }
        let name = try await ServerClient().checkManagementService(kind, address: address, token: token)
        try Task.checkCancellation()
        guard saved.address == old, saved.token == token, address == repairAddress(kind) else {
            throw ServerFailure.invalidAddress
        }
        saved.saveAddress(address, username: saved.username)
        saved.saveStatus(.connected, name: name)
    }

    struct Found: Equatable { let kind: ServerKind; let address: String; let apiKey: String }

    /// Docker service names and loopback addresses are only reachable from the server itself:
    /// use the host the user reached Prowlarr/Overseerr at, keep the port and path.
    static func reachable(_ raw: String, via base: String) -> String? {
        guard var c = URLComponents(string: raw), let host = c.host?.lowercased(), !host.isEmpty,
              let baseHost = URLComponents(string: base)?.host else { return nil }
        let loopback = ["localhost", "127.0.0.1", "0.0.0.0", "::1", "host.docker.internal"].contains(host)
        let internalName = !host.contains(".") && host.range(of: "^[0-9a-f:]+$", options: .regularExpression) == nil
        if loopback || internalName { c.host = baseHost }
        if c.path.hasSuffix("/") { c.path.removeLast() }
        return c.string
    }

    /// The address as configured on the server, then the same port on the host the user
    /// reached the server at (container IPs are private to the server), then the standard port.
    static func alternatives(_ address: String, base: String, kind: ServerKind) -> [String] {
        var result = [address]
        guard let baseHost = URLComponents(string: base)?.host, var c = URLComponents(string: address) else { return result }
        c.host = baseHost
        if let same = c.string { result.append(same) }
        if let port = kind.standardPorts.first {
            c.port = port
            c.path = ""
            if let standard = c.string { result.append(standard) }
        }
        var seen = Set<String>()
        return result.filter { seen.insert($0).inserted }
    }

    static func parseProwlarrApplications(_ data: Data, base: String) -> [Found] {
        guard let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        return list.compactMap { app in
            let impl = (app["implementation"] as? String ?? "").lowercased()
            guard let kind: ServerKind = impl == "radarr" ? .radarr : impl == "sonarr" ? .sonarr : impl == "lidarr" ? .lidarr : nil,
                  let fields = app["fields"] as? [[String: Any]] else { return nil }
            func value(_ name: String) -> String? { fields.first { ($0["name"] as? String) == name }?["value"] as? String }
            guard let url = value("baseUrl"),
                  let address = reachable(url, via: base) else { return nil }
            return Found(kind: kind, address: address, apiKey: value("apiKey") ?? "")
        }
    }

    static func parseSeerrServers(_ data: Data, kind: ServerKind, base: String) -> [Found] {
        guard let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        return list.compactMap { s in
            guard let host = s["hostname"] as? String, let port = s["port"] as? Int,
                  let key = s["apiKey"] as? String, !key.isEmpty else { return nil }
            var c = URLComponents()
            c.scheme = (s["useSsl"] as? Bool) == true ? "https" : "http"
            c.host = host
            c.port = port
            if let path = s["baseUrl"] as? String, !path.isEmpty { c.path = path.hasPrefix("/") ? path : "/" + path }
            guard let raw = c.string, let address = reachable(raw, via: base) else { return nil }
            return Found(kind: kind, address: address, apiKey: key)
        }
    }

    struct Result: Identifiable {
        let kind: ServerKind
        let connected: Bool
        let detail: String
        var id: String { kind.rawValue }
    }

    /// The server may mask its stored credentials. Never submit a redaction
    /// marker as a real key or try to extract a replacement from a web page.
    static func usableKey(_ value: String) -> Bool {
        let key = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return !key.isEmpty && !key.contains("*") && !key.contains("•")
            && !["redacted", "hidden", "[redacted]"].contains(key.lowercased())
    }

    static func failureMessage(_ error: Error) -> String {
        (error as? ServerFailure)?.message ?? (error as? TorrentFailure)?.message ?? L("Server is not responding")
    }

    /// Only try automatic credentials on the already selected server host.
    /// For separate hosts, leave the connection to explicit user setup.
    static func sameHostCandidates(_ address: String, base: String, kind: ServerKind) -> [String] {
        guard let source = URLComponents(string: base),
              let target = URLComponents(string: address),
              let host = source.host?.lowercased(), target.host?.lowercased() == host,
              target.user == nil, target.password == nil, target.query == nil, target.fragment == nil,
              ["http", "https"].contains(target.scheme?.lowercased() ?? ""),
              source.scheme?.lowercased() != "https" || target.scheme?.lowercased() == "https"
        else { return [] }
        return alternatives(address, base: base, kind: kind)
    }

    @MainActor
    static func report(from kind: ServerKind, address: String, apiKey: String,
                       verifyExisting: Bool = false) async -> [Result] {
        let expected: [ServerKind] = kind == .prowlarr ? [.radarr, .sonarr, .lidarr] : [.radarr, .sonarr]
        var found: [Found] = []
        var fetchError: String?
        func get(_ path: String) async throws -> Data {
            var req = URLRequest(url: try LocalHTTP.url(address, path: path), timeoutInterval: 10)
            req.setValue(apiKey, forHTTPHeaderField: "X-Api-Key")
            let (data, http) = try await LocalHTTP.shared.send(req)
            if (300..<400).contains(http.statusCode) { throw ServerFailure.proxyAuthentication }
            if [401, 403].contains(http.statusCode) { throw ServerFailure.invalidAPIKey }
            guard http.statusCode == 200 else { throw ServerFailure.unavailable }
            guard (try? JSONSerialization.jsonObject(with: data)) is [[String: Any]] else { throw ServerFailure.invalidResponse }
            return data
        }
        do {
            switch kind {
            case .prowlarr:
                found = parseProwlarrApplications(try await get("api/v1/applications"), base: address)
            case .overseerr, .jellyseerr:
                for manager in expected {
                    do {
                        found += parseSeerrServers(try await get("api/v1/settings/" + manager.rawValue), kind: manager, base: address)
                    } catch { fetchError = failureMessage(error) }
                }
            default: return []
            }
        } catch { fetchError = failureMessage(error) }

        var results: [Result] = []
        for manager in expected {
            if Task.isCancelled { break }
            let credentials = ServerCredentials(kind: manager)
            if credentials.hasConfirmedConnection, !credentials.address.isEmpty {
                if credentials.status == .connected && !verifyExisting {
                    results.append(Result(kind: manager, connected: true, detail: credentials.address))
                    continue
                }
                do {
                    let name = try await ServerClient().checkManagementService(manager, address: credentials.address, token: credentials.token)
                    try Task.checkCancellation()
                    credentials.saveStatus(.connected, name: name)
                    results.append(Result(kind: manager, connected: true, detail: credentials.address))
                } catch {
                    if Task.isCancelled { break }
                    // Preserve the saved address/key; a failed check must not
                    // silently replace a user's independently configured server.
                    credentials.saveStatus(.unreachable, name: credentials.name)
                    results.append(Result(kind: manager, connected: false, detail: failureMessage(error)))
                }
                continue
            }
            let candidates = found.filter { $0.kind == manager }
            var detail = fetchError ?? L("No linked service found")
            var connected = false
            for item in candidates {
                guard usableKey(item.apiKey) else {
                    detail = L("API key not provided by the server")
                    continue
                }
                let addresses = sameHostCandidates(item.address, base: address, kind: manager)
                guard !addresses.isEmpty else {
                    detail = L("Connect this service manually in Settings")
                    continue
                }
                for candidate in addresses {
                    do {
                        let name = try await ServerClient().checkManagementService(manager, address: candidate, token: item.apiKey)
                        try Task.checkCancellation()
                        try credentials.saveSecret(item.apiKey, field: "token")
                        credentials.saveAddress(candidate, username: "")
                        credentials.confirmConnection()
                        credentials.saveStatus(.connected, name: name)
                        detail = candidate
                        connected = true
                        break
                    } catch { detail = failureMessage(error) }
                }
                if connected { break }
            }
            results.append(Result(kind: manager, connected: connected, detail: detail))
        }
        return results
    }

    @MainActor
    static func connect(from kind: ServerKind, address: String, apiKey: String) async -> [ServerKind] {
        await report(from: kind, address: address, apiKey: apiKey)
            .filter(\.connected).map(\.kind)
    }

}
