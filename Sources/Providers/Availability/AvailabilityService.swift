import Foundation

enum WatchSource: String, Hashable, CaseIterable {
    case kinopub, jellyfin, plex
    var name: String {
        switch self {
        case .kinopub: "KinoPub"
        case .jellyfin: "Jellyfin"
        case .plex: "Plex"
        }
    }
    var letter: String { String(name.prefix(1)) }
}

enum Playability: Equatable, Codable {
    case playable(via: String), unplayable, unknown

    static func decide(configured: Bool, exactMatch: Bool, complete: Bool) -> Self {
        guard configured else { return .unknown }
        if exactMatch { return .playable(via: "prowlarr") }
        return complete ? .unplayable : .unknown
    }
}

actor AvailabilityService {
    static let shared = AvailabilityService()
    private struct Entry: Codable {
        let verdict: Playability
        let date: Date
    }
    private static let diskURL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("cine-playability-v1.json")
    private lazy var verdicts: [String: Entry] = {
        guard let data = try? Data(contentsOf: Self.diskURL),
              let entries = try? JSONDecoder().decode([String: Entry].self, from: data) else { return [:] }
        return entries
    }()
    private var attempted: [String: Date] = [:]
    private var checking = Set<String>()
    private var localChecks = 0
    private var torrentChecks = 0

    static func signature(language: AppLanguage, kinoConnected: Bool) -> String {
        let defaults = UserDefaults.standard
        let revision = defaults.integer(forKey: ServerCredentials.revisionKey)
        let enabled = defaults.object(forKey: "cine.kinopub.enabled") as? Bool ?? true
        let qualities = TorrentPreferences.qualities.map { String($0.rawValue) }.sorted().joined(separator: ",")
        let languages = TorrentPreferences.languages(for: language).map(\.rawValue).sorted().joined(separator: ",")
        return "\(language.rawValue):\(qualities):\(languages):\(revision):\(enabled):\(kinoConnected)"
    }

    private func key(_ title: Title, language: AppLanguage) async -> String {
        title.id + "|" + Self.signature(language: language, kinoConnected: await kinopub?.connected ?? false)
    }

    private func valid(_ entry: Entry) -> Bool {
        let ttl: TimeInterval = entry.verdict == .unplayable ? 43_200 : 86_400
        return entry.verdict != .unknown && Date().timeIntervalSince(entry.date) < ttl
    }

    private func save(_ value: Playability, key: String) {
        guard value != .unknown else { return }
        verdicts[key] = Entry(verdict: value, date: .now)
        verdicts = verdicts.filter { valid($0.value) }
        if let data = try? JSONEncoder().encode(verdicts) {
            try? FileManager.default.createDirectory(at: Self.diskURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: Self.diskURL, options: .atomic)
        }
    }

    func recordPlayable(_ title: Title, language: AppLanguage, via: String) async {
        let cacheKey = await key(title, language: language)
        save(.playable(via: via), key: cacheKey)
    }

    func verdict(for title: Title, language: AppLanguage, evidence: ProwlarrSearch.SearchOutcome? = nil) async -> Playability {
        guard !fixtures, !Task.isCancelled else { return .unknown }
        let cacheKey = await key(title, language: language)
        if evidence == nil, let hit = verdicts[cacheKey], valid(hit) { return hit.verdict }
        while checking.contains(cacheKey) {
            guard evidence != nil else { return .unknown }
            do { try await Task.sleep(for: .milliseconds(50)) } catch { return .unknown }
        }
        if evidence == nil, let last = attempted[cacheKey], Date().timeIntervalSince(last) < 600 { return .unknown }
        checking.insert(cacheKey)
        defer { checking.remove(cacheKey) }
        let start = Date()
        let result = await evaluate(title, language: language, evidence: evidence)
        guard !Task.isCancelled, cacheKey == (await key(title, language: language)) else { return .unknown }
        // A successful playback may have been recorded while this check was in flight.
        if let hit = verdicts[cacheKey], hit.date > start, valid(hit) { return hit.verdict }
        attempted[cacheKey] = .now
        save(result, key: cacheKey)
        let via: String
        switch result {
        case .playable(let source): via = source
        default: via = "-"
        }
        print("AVAIL id=\(title.id) verdict=\(result) via=\(via) ms=\(Int(Date().timeIntervalSince(start) * 1000))")
        return result
    }

    private func localVerdict(_ title: Title) async -> (Playability?, Bool, Bool) {
        while localChecks >= 4 {
            do { try await Task.sleep(for: .milliseconds(50)) } catch { return (nil, false, false) }
        }
        guard !Task.isCancelled else { return (nil, false, false) }
        localChecks += 1
        defer { localChecks -= 1 }
        var configured = false
        var complete = true
        let enabled = UserDefaults.standard.object(forKey: "cine.kinopub.enabled") as? Bool ?? true
        if enabled, let kinopub {
            if await kinopub.connected {
                configured = true
                do { if try await kinopub.find(title) != nil { return (.playable(via: "kinopub"), true, true) } }
                catch { complete = false }
            } else if await kinopub.settingsStatus == .unreachable {
                configured = true
                complete = false
            }
        }
        for kind in [ServerKind.jellyfin, .plex] {
            let c = ServerCredentials(kind: kind)
            guard c.hasConfirmedConnection else { continue }
            configured = true
            guard c.status == .connected,
                  let request = kind == .jellyfin ? Self.jellyfinRequest(c, title: title) : Self.plexRequest(c, title: title) else {
                complete = false
                continue
            }
            do {
                let data = try await Self.data(request)
                if kind == .jellyfin {
                    _ = try JSONDecoder().decode(JellyfinResponse.self, from: data)
                    if Self.matchesJellyfin(data, title: title) { return (.playable(via: "jellyfin"), true, true) }
                } else {
                    _ = try JSONDecoder().decode(PlexResponse.self, from: data)
                    if Self.matchesPlex(data, title: title) { return (.playable(via: "plex"), true, true) }
                }
            } catch { complete = false }
        }
        return (nil, configured, complete)
    }

    private func evaluate(_ title: Title, language: AppLanguage, evidence: ProwlarrSearch.SearchOutcome?) async -> Playability {
        let (local, hasLocal, localComplete) = await localVerdict(title)
        if let local { return local }
        var configured = hasLocal
        var complete = localComplete
        guard !Task.isCancelled else { return .unknown }
        let torrCredentials = ServerCredentials(kind: .torrserver)
        let prowlarrCredentials = ServerCredentials(kind: .prowlarr)
        if torrCredentials.hasConfirmedConnection {
            configured = true
            if let torr = TorrServerStream.configured {
                do {
                    let inventory = try await ServerClient().torrserverInventory(address: torr.address, username: torr.username, password: torr.password)
                    if inventory.contains(where: { $0.matches(title) && !$0.videos.isEmpty }) { return .playable(via: "torrserver") }
                } catch { complete = false }
            } else { complete = false }
        }
        if prowlarrCredentials.hasConfirmedConnection && torrCredentials.hasConfirmedConnection {
            guard let prowlarr = ProwlarrSearch.configured, TorrServerStream.configured != nil else { return .unknown }
            var candidate = title
            if candidate.imdbID == nil {
                candidate.imdbID = try? await TMDBClient(language: language).externalIMDbID(title)
            }
            while torrentChecks >= 2 {
                do { try await Task.sleep(for: .milliseconds(50)) } catch { return .unknown }
            }
            guard !Task.isCancelled else { return .unknown }
            torrentChecks += 1
            defer { torrentChecks -= 1 }
            do {
                let outcome: ProwlarrSearch.SearchOutcome
                if let evidence { outcome = evidence }
                else {
                    outcome = try await Self.searchWithDeadline(prowlarr, title: candidate, language: language)
                }
                let filtered = TorrentPreferences.filter(outcome.releases, info: \.info, seeders: \.seedCount,
                    languages: TorrentPreferences.languages(for: language), qualities: TorrentPreferences.qualities)
                return Playability.decide(configured: true, exactMatch: !TorrentPreferences.strictSelection(filtered).isEmpty,
                                          complete: complete && outcome.complete)
            } catch { return .unknown }
        }
        return Playability.decide(configured: configured, exactMatch: false, complete: complete)
    }

    private static func searchWithDeadline(_ prowlarr: ProwlarrSearch, title: Title, language: AppLanguage) async throws -> ProwlarrSearch.SearchOutcome {
        try await withThrowingTaskGroup(of: ProwlarrSearch.SearchOutcome.self) { group in
            group.addTask {
                try await prowlarr.releasesWithEvidence(for: title, language: language, timeout: 30) { _, _ in }
            }
            group.addTask {
                try await Task.sleep(for: .seconds(30))
                throw TorrentFailure.slow
            }
            defer { group.cancelAll() }
            guard let result = try await group.next() else { throw TorrentFailure.unavailable }
            return result
        }
    }

    private var cache: [String: Set<WatchSource>] = [:]
    private var inFlight = Set<String>()
    private var revision: Int?
    private var kinoEnabled: Bool?
    private var kinoConnected: Bool?
    private var kinopub: Kinopub?
    private var fixtures = false

    func configure(kinopub: Kinopub, fixtures: Bool) {
        self.kinopub = kinopub
        self.fixtures = fixtures
    }

    func sources(for title: Title) async -> Set<WatchSource> {
        guard !fixtures, !Task.isCancelled else { return [] }
        let currentRevision = UserDefaults.standard.integer(forKey: ServerCredentials.revisionKey)
        let enabled = UserDefaults.standard.object(forKey: "cine.kinopub.enabled") as? Bool ?? true
        let connected = await kinopub?.connected ?? false
        if revision != currentRevision || kinoEnabled != enabled || kinoConnected != connected {
            cache.removeAll()
            revision = currentRevision
            kinoEnabled = enabled
            kinoConnected = connected
        }
        while inFlight.count >= 4 || inFlight.contains(title.id) {
            if let hit = cache[title.id] { return hit }
            do { try await Task.sleep(for: .milliseconds(50)) } catch { return [] }
        }
        guard !Task.isCancelled else { return [] }
        if let hit = cache[title.id] { return hit }
        inFlight.insert(title.id)
        defer { inFlight.remove(title.id) }
        let jellyfin = ServerCredentials(kind: .jellyfin)
        let plex = ServerCredentials(kind: .plex)
        let kinopub = self.kinopub
        let sources = await withTaskGroup(of: WatchSource?.self, returning: Set<WatchSource>.self) { group in
            if enabled, connected, let kinopub {
                group.addTask {
                    await Self.limited(.kinopub) { (try await kinopub.find(title)) != nil }
                }
            }
            if jellyfin.status == .connected, let request = Self.jellyfinRequest(jellyfin, title: title) {
                group.addTask {
                    await Self.limited(.jellyfin) {
                        Self.matchesJellyfin(try await Self.data(request), title: title)
                    }
                }
            }
            if plex.status == .connected, let request = Self.plexRequest(plex, title: title) {
                group.addTask {
                    await Self.limited(.plex) {
                        Self.matchesPlex(try await Self.data(request), title: title)
                    }
                }
            }
            var result: Set<WatchSource> = []
            for await source in group { if let source { result.insert(source) } }
            return result
        }
        guard !Task.isCancelled else { return [] }
        if revision == currentRevision, kinoEnabled == enabled, kinoConnected == connected {
            cache[title.id] = sources
        }
        return sources
    }

    private static func limited(_ source: WatchSource, operation: @escaping @Sendable () async throws -> Bool) async -> WatchSource? {
        await withTaskGroup(of: Bool.self) { group in
            group.addTask { (try? await operation()) ?? false }
            group.addTask {
                try? await Task.sleep(for: .seconds(4))
                return false
            }
            let found = await group.next() ?? false
            group.cancelAll()
            return found ? source : nil
        }
    }

    private static func data(_ request: URLRequest) async throws -> Data {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 4
        config.timeoutIntervalForResource = 4
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw HTTPFailure.invalidResponse
        }
        return data
    }

    private static func request(_ address: String, path: String, query: [URLQueryItem]) -> URLRequest? {
        guard var url = URLComponents(string: address),
              ["http", "https"].contains(url.scheme ?? ""), url.host != nil,
              url.user == nil, url.password == nil else { return nil }
        url.path = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")).isEmpty
            ? path : "/" + url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + path
        url.queryItems = query
        guard let resolved = url.url else { return nil }
        return URLRequest(url: resolved, timeoutInterval: 4)
    }

    private static func jellyfinRequest(_ c: ServerCredentials, title: Title) -> URLRequest? {
        let token = c.token, user = c.userID
        guard !token.isEmpty, !user.isEmpty, var request = request(c.address, path: "/Users/\(user)/Items", query: [
            .init(name: "searchTerm", value: title.name), .init(name: "IncludeItemTypes", value: "Movie,Series"),
            .init(name: "Recursive", value: "true"), .init(name: "Fields", value: "ProviderIds"),
            .init(name: "Limit", value: "20")
        ]) else { return nil }
        request.setValue(JellyfinAuthorization.token(token), forHTTPHeaderField: "Authorization")
        return request
    }

    private static func plexRequest(_ c: ServerCredentials, title: Title) -> URLRequest? {
        let token = c.token
        guard !token.isEmpty, var request = request(c.address, path: "/hubs/search", query: [
            .init(name: "query", value: title.name), .init(name: "limit", value: "10"),
            .init(name: "includeGuids", value: "1")
        ]) else { return nil }
        request.setValue(token, forHTTPHeaderField: "X-Plex-Token")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    private static func nameMatches(_ name: String?, year: Int?, title: Title) -> Bool {
        guard let name, let year, let targetYear = title.year, abs(year - targetYear) <= 1 else { return false }
        let normalized = TorrServerMedia.normalize(name)
        return !normalized.isEmpty && [title.name, title.originalName].compactMap { $0 }
            .contains { TorrServerMedia.normalize($0) == normalized }
    }

    private struct JellyfinResponse: Decodable {
        struct Item: Decodable {
            let Name: String?
            let OriginalTitle: String?
            let ProductionYear: Int?
            let `Type`: String?
            let ProviderIds: [String: String]?
        }
        let Items: [Item]
    }

    static func matchesJellyfin(_ data: Data, title: Title) -> Bool {
        guard let response = try? JSONDecoder().decode(JellyfinResponse.self, from: data) else { return false }
        return response.Items.contains { item in
            if let type = item.`Type`, type != (title.kind == .movie ? "Movie" : "Series") { return false }
            if let id = item.ProviderIds?["Tmdb"], id == String(title.tmdbID) { return true }
            return nameMatches(item.Name, year: item.ProductionYear, title: title)
                || nameMatches(item.OriginalTitle, year: item.ProductionYear, title: title)
        }
    }

    private struct PlexResponse: Decodable {
        struct Container: Decodable {
            struct Hub: Decodable {
                let Metadata: [Item]?
            }
            struct Item: Decodable {
                struct GUID: Decodable { let id: String }
                let title: String?
                let originalTitle: String?
                let year: Int?
                let type: String?
                let Guid: [GUID]?
            }
            let Hub: [Hub]?
            let Metadata: [Item]?
        }
        let MediaContainer: Container
    }

    static func matchesPlex(_ data: Data, title: Title) -> Bool {
        guard let response = try? JSONDecoder().decode(PlexResponse.self, from: data) else { return false }
        let items = (response.MediaContainer.Metadata ?? []) + (response.MediaContainer.Hub ?? []).flatMap { $0.Metadata ?? [] }
        return items.contains { item in
            if let type = item.type, type != (title.kind == .movie ? "movie" : "show") { return false }
            if item.Guid?.contains(where: { $0.id == "tmdb://\(title.tmdbID)" }) == true { return true }
            return nameMatches(item.title, year: item.year, title: title)
                || nameMatches(item.originalTitle, year: item.year, title: title)
        }
    }
}
