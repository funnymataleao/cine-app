import Foundation

/// A release returned by the user's own Prowlarr. CINÉ ships no indexers;
/// it only shows what the user's Prowlarr instance is configured to return.
struct TorrentRelease: Decodable, Identifiable, Hashable {
    let guid: String
    let title: String
    let size: Int64?
    let seeders: Int?
    let leechers: Int?
    let indexer: String?
    let indexerId: Int?
    let magnetUrl: String?
    let downloadUrl: String?
    let infoHash: String?
    let imdbId: Int?
    let `protocol`: String?
    /// Parsed once at decode time: parsing runs dozens of regexes and the list re-renders while scrolling.
    let info: ReleaseInfo
    var id: String { infoHash?.lowercased() ?? guid }
    var seedCount: Int { seeders ?? 0 }

    private enum CodingKeys: String, CodingKey {
        case guid, title, size, seeders, leechers, indexer, indexerId, magnetUrl, downloadUrl, infoHash, imdbId, `protocol`
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guid = try c.decode(String.self, forKey: .guid)
        title = try c.decode(String.self, forKey: .title)
        size = try c.decodeIfPresent(Int64.self, forKey: .size)
        seeders = try c.decodeIfPresent(Int.self, forKey: .seeders)
        leechers = try c.decodeIfPresent(Int.self, forKey: .leechers)
        indexer = try c.decodeIfPresent(String.self, forKey: .indexer)
        indexerId = try c.decodeIfPresent(Int.self, forKey: .indexerId)
        magnetUrl = try c.decodeIfPresent(String.self, forKey: .magnetUrl)
        downloadUrl = try c.decodeIfPresent(String.self, forKey: .downloadUrl)
        infoHash = try c.decodeIfPresent(String.self, forKey: .infoHash)
        imdbId = try c.decodeIfPresent(Int.self, forKey: .imdbId)
        `protocol` = try c.decodeIfPresent(String.self, forKey: .protocol)
        info = ReleaseInfo(title)
    }
}

enum TorrentFailure: Error, Equatable {
    case notConfigured, unauthorized, proxyLogin, unavailable, torrServerDown, slow, noResults, noLink, noVideo, timeout, invalidResponse
    var message: String {
        switch self {
        case .notConfigured: L("Connect Prowlarr and TorrServer in Settings")
        case .unauthorized: L("Incorrect API key")
        case .proxyLogin: L("The server redirected to a sign-in page. Allow API access for this app in your server's proxy settings.")
        case .unavailable: L("Server is not responding")
        case .torrServerDown: L("TorrServer is not responding. Restart it on your server and try again.")
        case .slow: L("Trackers are taking too long to respond. Try again in a minute.")
        case .noResults: L("No releases found")
        case .noLink: L("This release has no magnet or torrent link")
        case .noVideo: L("No playable video in this release")
        case .timeout: L("No peers yet. Try another release.")
        case .invalidResponse: L("Invalid server response")
        }
    }
}

/// Minimal HTTP for the user's local services: no redirects followed,
/// so a sign-in proxy or a magnet redirect is visible to the caller.
final class LocalHTTP: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    static let shared = LocalHTTP()
    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 120
        config.waitsForConnectivity = false
        return URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }()
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response): (Data, URLResponse)
        do { (data, response) = try await session.data(for: request) }
        catch is CancellationError { throw CancellationError() }
        catch let error as URLError where error.code == .cancelled { throw CancellationError() }
        catch let error as URLError where error.code == .timedOut { throw TorrentFailure.slow }
        catch { throw TorrentFailure.unavailable }
        guard let http = response as? HTTPURLResponse else { throw TorrentFailure.invalidResponse }
        return (data, http)
    }
    static func url(_ base: String, path: String, query: [URLQueryItem] = []) throws -> URL {
        guard var c = URLComponents(string: base.trimmingCharacters(in: .whitespacesAndNewlines)),
              ["http", "https"].contains(c.scheme?.lowercased() ?? ""), c.host?.isEmpty == false else { throw TorrentFailure.notConfigured }
        let prefix = c.path.hasSuffix("/") ? String(c.path.dropLast()) : c.path
        c.path = prefix + "/" + path
        c.queryItems = query.isEmpty ? nil : query
        guard let url = c.url else { throw TorrentFailure.notConfigured }
        return url
    }
}

// MARK: - Prowlarr

struct ProwlarrSearch {
    let address: String
    let apiKey: String
    var http = LocalHTTP.shared

    static var configured: ProwlarrSearch? {
        let c = ServerCredentials(kind: .prowlarr)
        guard c.status == .connected, !c.address.isEmpty, !c.token.isEmpty else { return nil }
        return ProwlarrSearch(address: c.address, apiKey: c.token)
    }

    /// Queries for a title: IMDb id, original title + year, localized title + year.
    static func queries(for title: Title, language: AppLanguage) -> [(query: String, type: String)] {
        let type = title.kind == .movie ? "movie" : "tvsearch"
        var result: [(String, String)] = []
        if let imdb = title.imdbID, imdb.hasPrefix("tt") { result.append(("{ImdbId:\(imdb)}", type)) }
        let year = title.year.map { " \($0)" } ?? ""
        var names: [String] = []
        for name in [title.originalName, title.name].compactMap({ $0 }) where !name.isEmpty {
            if !names.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) { names.append(name) }
        }
        for name in names {
            result.append((title.kind == .movie ? name + year : name, "search"))
        }
        return result
    }

    func search(_ query: String, type: String, kind: TitleKind, indexer: Int? = nil, timeout: TimeInterval = 90) async throws -> [TorrentRelease] {
        // 8000 (Other): trackers like RuTor return no categories, Prowlarr files them under Other.
        // Title, year and size checks in `filter` drop anything that is not this title.
        let categories = kind == .movie ? ["2000", "8000"] : ["5000", "8000"]
        var items = [URLQueryItem(name: "query", value: query), URLQueryItem(name: "type", value: type),
                     URLQueryItem(name: "limit", value: "100")]
        items += categories.map { URLQueryItem(name: "categories", value: $0) }
        if let indexer { items.append(URLQueryItem(name: "indexerIds", value: String(indexer))) }
        var req = URLRequest(url: try LocalHTTP.url(address, path: "api/v1/search", query: items), timeoutInterval: timeout)
        req.setValue(apiKey, forHTTPHeaderField: "X-Api-Key")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, http) = try await self.http.send(req)
        if [401, 403].contains(http.statusCode) { throw TorrentFailure.unauthorized }
        if (300..<400).contains(http.statusCode) { throw TorrentFailure.proxyLogin }
        guard http.statusCode == 200 else { throw TorrentFailure.unavailable }
        return try Self.decode(data)
    }

    struct Indexer: Decodable { let id: Int; let name: String; let enable: Bool; let `protocol`: String? }

    /// Enabled torrent indexers. Searching each one separately lets fast trackers answer in seconds
    /// instead of waiting for the slowest one (a single Prowlarr search waits for every indexer).
    func indexers() async throws -> [Indexer] {
        var req = URLRequest(url: try LocalHTTP.url(address, path: "api/v1/indexer"), timeoutInterval: 8)
        req.setValue(apiKey, forHTTPHeaderField: "X-Api-Key")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, http) = try await self.http.send(req)
        if [401, 403].contains(http.statusCode) { throw TorrentFailure.unauthorized }
        if (300..<400).contains(http.statusCode) { throw TorrentFailure.proxyLogin }
        guard http.statusCode == 200, let list = try? JSONDecoder().decode([Indexer].self, from: data) else { throw TorrentFailure.invalidResponse }
        return list.filter { $0.enable && ($0.protocol ?? "torrent").lowercased() == "torrent" }
    }

    static func decode(_ data: Data) throws -> [TorrentRelease] {
        guard let list = try? JSONDecoder().decode([TorrentRelease].self, from: data) else { throw TorrentFailure.invalidResponse }
        return list.filter { ($0.protocol ?? "torrent").lowercased() == "torrent" }
    }

    /// Keep releases that belong to this title and are watchable.
    static func filter(_ releases: [TorrentRelease], title: Title) -> [TorrentRelease] {
        let names = [title.name, title.originalName].compactMap { $0 }.map(TorrServerMedia.normalize).filter { !$0.isEmpty }
        let imdbNumber = title.imdbID.flatMap { Int($0.dropFirst(2)) }
        var seen = Set<String>()
        return releases.filter { r in
            guard seen.insert(r.id).inserted, r.seedCount > 0 else { return false }
            let info = r.info
            if info.camRip { return false }
            if title.kind == .movie, let size = r.size, size < 300_000_000 { return false }
            if let imdbNumber, r.imdbId == imdbNumber { return true }
            let normalized = TorrServerMedia.normalize(r.title)
            guard names.contains(where: { normalized.contains($0) }) else { return false }
            if title.kind == .movie, let year = title.year {
                let years = ReleaseInfo.years(in: r.title)
                if !years.isEmpty && !years.contains(where: { abs($0 - year) <= 1 }) { return false }
            }
            return true
        }
    }

    struct Progress: Equatable {
        var answered: Int
        var total: Int
        var complete = false
    }

    struct SearchOutcome {
        let releases: [TorrentRelease]
        let complete: Bool
    }

    private struct IndexerStatus: Decodable {
        let indexerId: Int
        let disabledTill: String?
    }

    private actor StatusCache {
        static let shared = StatusCache()
        private var value: (key: String, expires: Date, healthy: Bool)?
        private var pending: Task<Bool, Never>?
        private var pendingKey: String?
        func healthy(_ search: ProwlarrSearch) async -> Bool {
            let revision = UserDefaults.standard.integer(forKey: ServerCredentials.revisionKey)
            let key = "\(revision):\(search.address)"
            if let value, value.key == key, value.expires > .now { return value.healthy }
            if pendingKey == key, let pending { return await pending.value }
            let task = Task { (try? await search.indexerStatusHealthy()) ?? false }
            pending = task
            pendingKey = key
            let result = await task.value
            if pendingKey == key {
                value = (key, .now.addingTimeInterval(300), result)
                pending = nil
                pendingKey = nil
            }
            return result
        }
    }

    private func indexerStatusHealthy() async throws -> Bool {
        var req = URLRequest(url: try LocalHTTP.url(address, path: "api/v1/indexerstatus"), timeoutInterval: 8)
        req.setValue(apiKey, forHTTPHeaderField: "X-Api-Key")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await http.send(req)
        guard response.statusCode == 200 else { throw TorrentFailure.unavailable }
        let statuses = try JSONDecoder().decode([IndexerStatus].self, from: data)
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let normal = ISO8601DateFormatter()
        return statuses.allSatisfy { status in
            guard let raw = status.disabledTill, !raw.isEmpty else { return true }
            guard let date = fractional.date(from: raw) ?? normal.date(from: raw) else { return false }
            return date <= .now
        }
    }

    /// Every query on every indexer in parallel; results and progress are delivered as each tracker answers.
    func releases(for title: Title, language: AppLanguage,
                  update: @MainActor @escaping ([TorrentRelease], Progress) -> Void) async throws -> [TorrentRelease] {
        try await releasesWithEvidence(for: title, language: language, update: update).releases
    }

    func releasesWithEvidence(for title: Title, language: AppLanguage, timeout: TimeInterval = 90,
                              update: @MainActor @escaping ([TorrentRelease], Progress) -> Void) async throws -> SearchOutcome {
        let queries = Self.queries(for: title, language: language)
        let indexers: [Int?]
        var identified = false
        do {
            let list = try await self.indexers()
            indexers = list.isEmpty ? [nil] : list.map(\.id)
            identified = !list.isEmpty
        } catch let error as TorrentFailure where error == .unauthorized || error == .proxyLogin {
            throw error
        } catch {
            indexers = [nil]   // Older Prowlarr or a proxy that hides /indexer: one combined search.
        }
        var pending = Dictionary(uniqueKeysWithValues: indexers.map { ($0 ?? -1, queries.count) })
        var progress = Progress(answered: 0, total: indexers.count)
        var all: [TorrentRelease] = []
        var errors: [Error] = []
        await update([], progress)
        await withTaskGroup(of: (Int, Result<[TorrentRelease], Error>).self) { group in
            for indexer in indexers {
                for q in queries {
                    group.addTask {
                        do { return (indexer ?? -1, .success(try await search(q.query, type: q.type, kind: title.kind, indexer: indexer, timeout: timeout))) }
                        catch { return (indexer ?? -1, .failure(error)) }
                    }
                }
            }
            for await (indexer, result) in group {
                switch result {
                case .success(let list): all += list
                case .failure(let error): errors.append(error)
                }
                pending[indexer, default: 1] -= 1
                if pending[indexer] == 0 { progress.answered += 1 }
                let current = ReleaseRanking.sorted(Self.filter(all, title: title), info: \.info, seeders: \.seedCount, language: language)
                await update(current, progress)
            }
        }
        let final = ReleaseRanking.sorted(Self.filter(all, title: title), info: \.info, seeders: \.seedCount, language: language)
        if final.isEmpty, all.isEmpty, errors.count == indexers.count * queries.count, let first = errors.first { throw first }
        try Task.checkCancellation()
        let healthy = await StatusCache.shared.healthy(self)
        try Task.checkCancellation()
        let complete = identified && !queries.isEmpty && errors.isEmpty && healthy && !Task.isCancelled
        progress.complete = complete
        await update(final, progress)
        return SearchOutcome(releases: final, complete: complete)
    }

    /// Prowlarr's `/{id}/download` lives outside `/api`; sign-in proxies often guard it.
    /// The same endpoint is also served under `/api/v1/indexer/{id}/download`.
    static func apiDownloadURL(_ raw: String) -> URL? {
        guard var c = URLComponents(string: raw),
              let match = c.path.range(of: "^/(\\d+)/download$", options: .regularExpression) else { return nil }
        let id = c.path[match].split(separator: "/").first.map(String.init) ?? ""
        c.path = "/api/v1/indexer/\(id)/download"
        return c.url
    }

    enum Link: Equatable { case magnet(String), torrent(Data) }

    /// A .torrent file is preferred: TorrServer knows the file list at once, while a magnet
    /// first has to fetch metadata from peers (often 10–40 s). Magnets are the fallback.
    func link(for release: TorrentRelease) async throws -> Link {
        var magnet: String?
        if let m = release.magnetUrl, m.hasPrefix("magnet:") { magnet = m }
        else if let hash = release.infoHash, hash.count == 40 {
            magnet = "magnet:?xt=urn:btih:\(hash)&dn=" + (release.title.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "")
        }
        let candidates = [release.downloadUrl, release.magnetUrl].compactMap { $0 }.filter { !$0.isEmpty && !$0.hasPrefix("magnet:") }
        guard !candidates.isEmpty || magnet != nil else { throw TorrentFailure.noLink }
        var sawProxy = false
        for raw in candidates {
            let urls = [Self.apiDownloadURL(raw), URL(string: raw)].compactMap { $0 }
            for url in urls {
                var req = URLRequest(url: url, timeoutInterval: magnet == nil ? 30 : 12)
                req.setValue(apiKey, forHTTPHeaderField: "X-Api-Key")
                guard let (data, http) = try? await self.http.send(req) else { continue }
                if (300..<400).contains(http.statusCode), let location = http.value(forHTTPHeaderField: "Location") {
                    if location.hasPrefix("magnet:") { return .magnet(location) }
                    sawProxy = true
                    continue
                }
                if http.statusCode == 200, data.first == UInt8(ascii: "d"), data.count > 64 { return .torrent(data) }
            }
        }
        if let magnet { return .magnet(magnet) }
        throw sawProxy ? TorrentFailure.proxyLogin : TorrentFailure.noLink
    }
}

// MARK: - TorrServer

struct TorrServerStatus: Decodable {
    let hash: String?
    let title: String?
    let stat: Int?
    let stat_string: String?
    let active_peers: Int?
    let total_peers: Int?
    let connected_seeders: Int?
    let download_speed: Double?
    let preloaded_bytes: Int64?
    let preload_size: Int64?
    let loaded_size: Int64?
    let file_stats: [TorrServerMedia.File]?
}

struct TorrServerStream {
    let address: String
    let username: String
    let password: String
    var http = LocalHTTP.shared

    static var configured: TorrServerStream? {
        let c = ServerCredentials(kind: .torrserver)
        guard c.status == .connected, !c.address.isEmpty else { return nil }
        return TorrServerStream(address: c.address, username: c.username, password: c.password)
    }

    var authorization: String? {
        guard !username.isEmpty || !password.isEmpty else { return nil }
        return "Basic " + Data("\(username):\(password)".utf8).base64EncodedString()
    }

    private func post(_ body: [String: Any]) async throws -> Data {
        var req = URLRequest(url: try LocalHTTP.url(address, path: "torrents"), timeoutInterval: 20)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let authorization { req.setValue(authorization, forHTTPHeaderField: "Authorization") }
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, http) = try await self.http.send(req)
        if [401, 403].contains(http.statusCode) { throw TorrentFailure.unauthorized }
        guard http.statusCode == 200 else { throw TorrentFailure.unavailable }
        return data
    }

    static func metadata(_ title: Title) -> String {
        let object: [String: Any] = ["cine": ["tmdb": title.tmdbID, "type": title.kind.rawValue]]
        return (try? JSONSerialization.data(withJSONObject: object)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
    }

    func add(_ link: ProwlarrSearch.Link, title: Title) async throws -> String {
        let data: Data
        switch link {
        case .magnet(let magnet):
            data = try await post(["action": "add", "link": magnet, "title": title.name,
                                   "poster": title.posterURL?.absoluteString ?? "", "data": Self.metadata(title), "save_to_db": true])
        case .torrent(let file):
            data = try await upload(file, title: title)
        }
        guard let status = try? JSONDecoder().decode(TorrServerStatus.self, from: data),
              let hash = status.hash, !hash.isEmpty else { throw TorrentFailure.invalidResponse }
        return hash
    }

    private func upload(_ file: Data, title: Title) async throws -> Data {
        let boundary = "cine-" + UUID().uuidString
        var body = Data()
        func field(_ name: String, _ value: String) {
            body += Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8)
        }
        field("save", "true")
        field("title", title.name)
        field("poster", title.posterURL?.absoluteString ?? "")
        field("data", Self.metadata(title))
        body += Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"release.torrent\"\r\nContent-Type: application/x-bittorrent\r\n\r\n".utf8)
        body += file
        body += Data("\r\n--\(boundary)--\r\n".utf8)
        var req = URLRequest(url: try LocalHTTP.url(address, path: "torrent/upload"), timeoutInterval: 30)
        req.httpMethod = "POST"
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        if let authorization { req.setValue(authorization, forHTTPHeaderField: "Authorization") }
        req.httpBody = body
        let (data, http) = try await self.http.send(req)
        if [401, 403].contains(http.statusCode) { throw TorrentFailure.unauthorized }
        guard http.statusCode == 200 else { throw TorrentFailure.unavailable }
        return data
    }

    func status(_ hash: String) async throws -> TorrServerStatus {
        let data = try await post(["action": "get", "hash": hash])
        guard let status = try? JSONDecoder().decode(TorrServerStatus.self, from: data) else { throw TorrentFailure.invalidResponse }
        return status
    }

    func remove(_ hash: String) async {
        _ = try? await post(["action": "rem", "hash": hash])
    }

    /// Picks the movie file, or the requested episode of a series.
    static func pickFile(_ files: [TorrServerMedia.File], kind: TitleKind, season: Int?, episode: Int?) -> TorrServerMedia.File? {
        let videos = files.filter(\.isVideo)
        guard !videos.isEmpty else { return nil }
        if kind == .tv, let episode {
            let matches = videos.filter { file in
                let info = ReleaseInfo(file.filename)
                return info.episode == episode && (season == nil || info.season == nil || info.season == season)
            }
            if let best = matches.max(by: { $0.length < $1.length }) { return best }
            let ordered = videos.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
            if episode >= 1 && episode <= ordered.count { return ordered[episode - 1] }
        }
        return videos.max(by: { $0.length < $1.length })
    }

    func streamURL(hash: String, file: TorrServerMedia.File) throws -> URL {
        let name = (file.filename.isEmpty ? "video" : file.filename)
        let url = try LocalHTTP.url(address, path: "stream/" + name, query: [
            URLQueryItem(name: "link", value: hash), URLQueryItem(name: "index", value: String(file.id)),
            URLQueryItem(name: "play", value: nil)])
        return url
    }

    /// Asks TorrServer to fill its cache for this file (PreloadCache % of the cache size).
    func preloadURL(hash: String, file: TorrServerMedia.File) throws -> URL {
        let name = (file.filename.isEmpty ? "video" : file.filename)
        return try LocalHTTP.url(address, path: "stream/" + name, query: [
            URLQueryItem(name: "link", value: hash), URLQueryItem(name: "index", value: String(file.id)),
            URLQueryItem(name: "preload", value: nil)])
    }
}

/// Remembers the release chosen for a title so the next "Play" starts it without searching.
enum LastRelease {
    private static func key(_ title: Title) -> String { "cine.torrent.last." + title.id }
    static func hash(for title: Title, defaults: UserDefaults = .standard) -> String? {
        defaults.string(forKey: key(title))
    }
    static func fileID(for title: Title, defaults: UserDefaults = .standard) -> Int? {
        defaults.object(forKey: key(title) + ".file") as? Int
    }
    static func save(_ hash: String, fileID: Int? = nil, for title: Title, defaults: UserDefaults = .standard) {
        defaults.set(hash, forKey: key(title))
        if let fileID { defaults.set(fileID, forKey: key(title) + ".file") }
        else { defaults.removeObject(forKey: key(title) + ".file") }
    }
    static func forget(_ title: Title, defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: key(title))
        defaults.removeObject(forKey: key(title) + ".file")
    }

    struct FocusTarget: Equatable {
        let hash: String
        let fileID: Int?
    }

    /// Prefer the last played server entry and exact file, then an existing
    /// playable entry, then an idle server entry whose metadata is not loaded.
    static func focusTarget(in entries: [TorrServerMedia], title: Title,
                            savedHash: String?, savedID: Int?) -> FocusTarget? {
        guard let entry = entries.first(where: { $0.hash == savedHash })
            ?? entries.first(where: { !$0.videos.isEmpty }) ?? entries.first else { return nil }
        let preferredID = entry.hash == savedHash ? savedID : nil
        let chosen = file(in: entry, title: title, savedID: preferredID)
            ?? file(in: entry, title: title, savedID: nil) ?? entry.videos.first
        return FocusTarget(hash: entry.hash, fileID: chosen?.id)
    }

    static func file(in entry: TorrServerMedia, title: Title, savedID: Int?) -> TorrServerMedia.File? {
        if let savedID { return entry.videos.first { $0.id == savedID } }
        if title.kind == .movie { return entry.videos.max { $0.length < $1.length } }
        return entry.videos.count == 1 ? entry.videos.first : nil
    }
}
