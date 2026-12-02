import Foundation
import Observation
import Security
import SwiftUI
import UIKit

@Observable @MainActor
final class Kinopub {
    struct DeviceCode: Decodable {
        let code: String
        let user_code: String
        let verification_uri: URL?
        let expires_in: Int
        let interval: Int

        var verificationURL: URL {
            if let url = verification_uri, url.scheme == "https",
               ["kino.pub", "www.kino.pub", "kino.watch", "www.kino.watch"].contains(url.host ?? "") { return url }
            return URL(string: "https://kino.watch/device")!
        }
    }
    private struct Credentials: Codable { let id: String; let secret: String }
    private struct Token: Decodable { let access_token: String; let refresh_token: String; let expires_in: Int }
    private struct OAuthError: Decodable { let error: String }
    private struct DeviceUpdate: Decodable { let status: Int }

    private struct Session: Codable {
        let access: String
        let refresh: String
        let expires: Date

        init(_ token: Token) {
            access = token.access_token
            refresh = token.refresh_token
            expires = Date().addingTimeInterval(Double(token.expires_in))
        }
    }

    enum Failure: LocalizedError, Equatable {
        case unavailable, denied, invalidClient, expired, credentials, notConnected, noStream, notConfigured
        var errorDescription: String? {
            switch self {
            case .unavailable: L("Kinopub is unavailable. Check your connection.")
            case .denied: L("Kinopub denied sign-in.")
            case .invalidClient: L("Kinopub rejected the app keys")
            case .expired: L("The code has expired.")
            case .credentials: L("Could not save Kinopub credentials.")
            case .notConnected: L("Sign in to Kinopub again.")
            case .noStream: L("Kinopub did not return a secure stream.")
            case .notConfigured: L("Kinopub is not configured in this build.")
            }
        }
    }

    private(set) var connected = false
    private(set) var connecting = false
    private(set) var deviceCode: DeviceCode?
    private(set) var error: String?
    private(set) var shelves: [KinopubShelf] = []
    private(set) var isLoading = false
    private(set) var catalogError = false

    private var session: Session?
    private var login: Task<Void, Never>?
    private var refresh: Task<Session, Error>?
    @ObservationIgnored private var syncingDevice = false
    @ObservationIgnored private var deviceSynced = false
    private var generation = UUID()
    private(set) var account: KinopubAccount?
    private(set) var failureState: Failure?
    private(set) var expiresAt: Date?
    private let mirrors: KinopubMirrors
    private let keychain: any KinopubSessionStore
    private let clientID: String?
    private let clientSecret: String?
    private let sleep: (Int) async throws -> Void
    private let mock: Bool
    private let mockUnavailable: Bool

    init(network: URLSession? = nil, defaults: UserDefaults = .standard,
         keychain: (any KinopubSessionStore)? = nil,
         clientID: String? = AppSecrets.kinopubClientID,
         clientSecret: String? = AppSecrets.kinopubClientSecret,
         sleep: @escaping (Int) async throws -> Void = { try await Task.sleep(for: .seconds($0)) },
         arguments: [String] = ProcessInfo.processInfo.arguments) {
        self.clientID = clientID
        self.clientSecret = clientSecret
        self.sleep = sleep
        #if DEBUG
        mock = arguments.contains("-UITestFixtures") && arguments.contains("-UITestKinopubMock")
        #else
        mock = false
        #endif
        mockUnavailable = mock && arguments.contains("-UITestKinopubUnavailable")
        self.keychain = keychain ?? KinopubKeychain()
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 4
        config.timeoutIntervalForResource = 4
        mirrors = KinopubMirrors(network: network ?? URLSession(configuration: config, delegate: KinopubRedirectPolicy(), delegateQueue: nil), defaults: defaults)
        if mock {
            connected = arguments.contains("-UITestKinopubConnected")
            if connected { account = KinopubAccount(username: "cine_tester", days: 42, active: true) }
        } else if !arguments.contains("-UITestFixtures") {
            session = self.keychain.read().flatMap { try? JSONDecoder().decode(Session.self, from: $0) }
            connected = session != nil
        }
    }

    var settingsStatus: ServerStatus {
        if failureState == .unavailable { return .unreachable }
        if connected { return .connected }
        return .unconfigured
    }
    var settingsTitle: String {
        if failureState == .unavailable { return L("Unavailable") }
        if connected { return L("Connected") }
        return L("Not connected")
    }

    func connect() {
        cancel()
        guard !connected else { return }
        error = nil
        failureState = nil
        if mock {
            if mockUnavailable { setFailure(.unavailable); return }
            connecting = true
            deviceCode = DeviceCode(code: "fixture", user_code: "K7Q2M", verification_uri: URL(string: "https://kino.watch/device"), expires_in: 300, interval: 5)
            expiresAt = Date().addingTimeInterval(300)
            login = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(300)); try Task.checkCancellation() }
                catch { return }
                self?.cancel()
                self?.setFailure(.expired)
            }
            return
        }
        guard let id = clientID, !id.isEmpty, let secret = clientSecret, !secret.isEmpty else {
            setFailure(.notConfigured)
            return
        }
        connecting = true
        login = Task { [weak self] in
            await self?.link(client: Credentials(id: id, secret: secret))
        }
    }

    func cancel() {
        login?.cancel()
        login = nil
        connecting = false
        deviceCode = nil
        expiresAt = nil
        error = nil
        failureState = nil
    }

    func disconnect() {
        guard mock || keychain.delete() else { setFailure(.credentials); return }
        cancel()
        refresh?.cancel()
        refresh = nil
        generation = UUID()
        session = nil
        syncingDevice = false
        deviceSynced = false
        connected = false
        account = nil
        shelves = []
        catalogError = false
        isLoading = false
    }

    private func setFailure(_ failure: Failure) {
        failureState = failure
        error = failure.localizedDescription
    }

    func syncDevice() async {
        guard connected, !mock, !deviceSynced, !syncingDevice else { return }
        let initial = generation
        syncingDevice = true
        defer { if generation == initial { syncingDevice = false } }

        let request = formRequest([
            "title": "CINÉ",
            "hardware": "Apple TV",
            "software": "tvOS " + UIDevice.current.systemVersion
        ])
        do {
            let data = try await authorized("/v1/device/notify", request: request)
            let response = try JSONDecoder().decode(DeviceUpdate.self, from: data)
            if generation == initial, !Task.isCancelled { deviceSynced = response.status == 200 }
        } catch {
            // Metadata can be retried from Settings without interrupting a valid sign-in.
        }
    }

    func loadAccount() async {
        guard connected, !mock else { return }
        let initial = generation
        do {
            let response: KinopubAccountEnvelope = try await get("/v1/user", query: [])
            guard generation == initial, !Task.isCancelled else { return }
            account = response.user
            error = nil
            failureState = nil
        } catch {
            guard generation == initial, !Task.isCancelled else { return }
            setFailure(error as? Failure ?? .unavailable)
        }
    }

    func loadCatalog() async {
        guard connected, !isLoading else { return }
        let initialGeneration = generation
        isLoading = true
        catalogError = false
        async let movies = shelf(id: "movie", title: L("Popular Movies"))
        async let series = shelf(id: "serial", title: L("Popular Series"))
        async let shows = shelf(id: "tvshow", title: L("Popular TV Shows"))
        let results = await [movies, series, shows]
        guard generation == initialGeneration else { return }
        isLoading = false
        guard !Task.isCancelled else { return }
        shelves = results.compactMap { $0 }.filter { !$0.items.isEmpty }
        catalogError = results.contains(where: { $0 == nil })
    }

    func item(id: Int) async throws -> KinopubItem {
        let response: KinopubItemEnvelope = try await get("/v1/items/\(id)", query: [URLQueryItem(name: "nolinks", value: "1")])
        return response.item
    }

    /// Finds the Kinopub entry for a catalog title: IMDb id first, then name + year.
    func find(_ title: Title) async throws -> KinopubItem? {
        guard connected, !mock else { throw Failure.notConnected }
        let imdb = title.imdbID.flatMap { Int($0.dropFirst(2)) }
        var names: [String] = []
        for name in [title.name, title.originalName].compactMap({ $0 }) where !name.isEmpty && !names.contains(name) { names.append(name) }
        for name in names {
            let result: KinopubItems = try await get("/v1/items/search", query: [URLQueryItem(name: "q", value: name), URLQueryItem(name: "perpage", value: "20")])
            if let imdb, let hit = result.items.first(where: { $0.imdb == imdb }) { return hit }
            let wanted = TorrServerMedia.normalize(name)
            if let year = title.year, let hit = result.items.first(where: {
                ($0.year.map { abs($0 - year) <= 1 } ?? false) && TorrServerMedia.normalize($0.title).contains(wanted)
            }) { return hit }
        }
        return nil
    }

    /// Direct stream for a movie, or S1E1 of a series.
    func stream(for title: Title) async throws -> URL {
        guard let found = try await find(title) else { throw Failure.noStream }
        let full = try await item(id: found.id)
        if let season = full.seasons?.sorted(by: { $0.number < $1.number }).first, let episode = season.episodes.first {
            return try await source(for: episode, itemID: found.id, season: season.number)
        }
        guard let video = full.videos?.first else { throw Failure.noStream }
        return try await source(for: video, itemID: found.id, season: nil)
    }

    /// Keep the provider's episode identity with the stream so the player can
    /// navigate confirmed neighbors, including across season boundaries.
    func playback(for title: Title) async throws -> PlaybackItem {
        guard let found = try await find(title) else { throw Failure.noStream }
        let full = try await item(id: found.id)
        if title.kind == .tv {
            let episodes = (full.seasons ?? []).sorted { $0.number < $1.number }.flatMap { season in
                season.episodes.compactMap { video -> (PlaybackEpisode, KinopubVideo)? in
                    guard let number = video.number, season.number > 0, number > 0 else { return nil }
                    return (PlaybackEpisode(season: season.number, number: number, name: video.title), video)
                }.sorted { $0.0.number < $1.0.number }
            }
            if !episodes.isEmpty { return try await episodePlayback(title: title, itemID: found.id, episodes: episodes, index: 0) }
        }
        // Preserve the existing first-episode behavior if numbers are absent.
        if let season = full.seasons?.sorted(by: { $0.number < $1.number }).first, let video = season.episodes.first {
            let url = try await source(for: video, itemID: found.id, season: season.number)
            return PlaybackItem(url: url, label: "Kinopub", film: title)
        }
        guard let video = full.videos?.first else { throw Failure.noStream }
        return PlaybackItem(url: try await source(for: video, itemID: found.id, season: nil), label: "Kinopub", film: title)
    }

    private func episodePlayback(title: Title, itemID: Int, episodes: [(PlaybackEpisode, KinopubVideo)], index: Int) async throws -> PlaybackItem {
        let (episode, video) = episodes[index]
        let url = try await source(for: video, itemID: itemID, season: episode.season)
        var item = PlaybackItem(url: url, label: "Kinopub", film: title)
        item.episode = episode
        if index > 0 {
            item.previousEpisode = { [self] in try await episodePlayback(title: title, itemID: itemID, episodes: episodes, index: index - 1) }
        }
        if index + 1 < episodes.count {
            item.nextEpisode = { [self] in try await episodePlayback(title: title, itemID: itemID, episodes: episodes, index: index + 1) }
        }
        return item
    }

    func source(for video: KinopubVideo, itemID: Int, season: Int?) async throws -> URL {
        let links: [KinopubStream]
        if let id = video.id {
            let response: KinopubStreams = try await get("/v1/items/media-links", query: [URLQueryItem(name: "mid", value: String(id))])
            links = response.files
        } else {
            let response: KinopubItemEnvelope = try await get("/v1/items/\(itemID)", query: [URLQueryItem(name: "nolinks", value: "0")])
            let entries = season.flatMap { number in response.item.seasons?.first { $0.number == number }?.episodes }
                ?? response.item.videos ?? []
            links = entries.first { $0.number == video.number }?.files ?? []
        }
        guard let url = links.sorted(by: { ($0.w ?? 0) > ($1.w ?? 0) }).compactMap(\.secureURL).first else {
            throw Failure.noStream
        }
        return url
    }

    private func shelf(id: String, title: String) async -> KinopubShelf? {
        let query = [URLQueryItem(name: "type", value: id), URLQueryItem(name: "perpage", value: "24")]
        let result: KinopubItems? = try? await get("/v1/items/popular", query: query)
        return result.map { response in
            var seen = Set<Int>()
            return KinopubShelf(id: id, title: title, items: response.items.filter { seen.insert($0.id).inserted })
        }
    }

    private func link(client: Credentials) async {
        do {
            let (data, status) = try await oauth("/oauth2/device", client: client, fields: ["grant_type": "device_code"])
            guard status == 200 else { throw failure(data, status) }
            let code = try JSONDecoder().decode(DeviceCode.self, from: data)
            try Task.checkCancellation()
            deviceCode = code
            expiresAt = Date().addingTimeInterval(Double(code.expires_in))
            let clock = ContinuousClock()
            let deadline = clock.now.advanced(by: .seconds(max(0, code.expires_in)))
            var interval = max(1, code.interval)
            while clock.now < deadline {
                try await sleep(min(interval, max(1, Int(ceil(Date().distance(to: expiresAt ?? Date()))))))
                try Task.checkCancellation()
                guard clock.now < deadline else { break }
                let (data, status) = try await oauth("/oauth2/device", client: client, fields: [
                    "grant_type": "device_token", "code": code.code
                ])
                try Task.checkCancellation()
                if status == 200 {
                    let connection = Session(try JSONDecoder().decode(Token.self, from: data))
                    try persist(connection)
                    session = connection
                    connected = true
                    deviceCode = nil
                    expiresAt = nil
                    connecting = false
                    async let deviceUpdate: Void = syncDevice()
                    await loadAccount()
                    await deviceUpdate
                    break
                }
                let reply = (try? JSONDecoder().decode(OAuthError.self, from: data))?.error
                if reply == "slow_down" { interval += 5 }
                else if reply != "authorization_pending" { throw failure(data, status) }
            }
            if !connected { throw Failure.expired }
        } catch {
            guard !Task.isCancelled else { return }
            setFailure(error as? Failure ?? .unavailable)
        }
        guard !Task.isCancelled else { return }
        deviceCode = nil
        expiresAt = nil
        connecting = false
        login = nil
    }

    private func access(reject: String? = nil) async throws -> String {
        guard let session else { throw Failure.notConnected }
        if session.access != reject, session.expires.timeIntervalSinceNow > 30 { return session.access }
        let initialGeneration = generation
        if let refresh {
            let value = try await refresh.value
            guard generation == initialGeneration else { throw CancellationError() }
            return value.access
        }
        guard let id = clientID, let secret = clientSecret else { throw Failure.notConfigured }
        let task = Task {
            let (data, status) = try await oauth("/oauth2/token", client: Credentials(id: id, secret: secret), fields: [
                "grant_type": "refresh_token", "refresh_token": session.refresh
            ])
            guard status == 200 else { throw failure(data, status) }
            return Session(try JSONDecoder().decode(Token.self, from: data))
        }
        refresh = task
        defer { if generation == initialGeneration { refresh = nil } }
        let refreshed = try await task.value
        guard generation == initialGeneration else { throw CancellationError() }
        self.session = refreshed
        try persist(refreshed)
        return refreshed.access
    }

    private func get<T: Decodable>(_ path: String, query: [URLQueryItem]) async throws -> T {
        let request = URLRequest(url: URL(string: "https://placeholder.invalid")!)
        let data = try await authorized(path, query: query, request: request)
        return try JSONDecoder().decode(T.self, from: data)
    }

    private func authorized(_ path: String, query: [URLQueryItem] = [], request: URLRequest) async throws -> Data {
        let initial = generation
        let token = try await access()
        try Task.checkCancellation()
        guard generation == initial else { throw CancellationError() }
        var request = request
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        var (data, status) = try await mirrors.perform(path, query: query, request: request)
        if status == 401 {
            request.setValue("Bearer " + (try await access(reject: token)), forHTTPHeaderField: "Authorization")
            (data, status) = try await mirrors.perform(path, query: query, request: request)
        }
        guard generation == initial else { throw CancellationError() }
        guard status == 200 else { throw failure(data, status) }
        return data
    }

    private func oauth(_ path: String, client: Credentials, fields: [String: String]) async throws -> (Data, Int) {
        let payload = fields.merging(["client_id": client.id, "client_secret": client.secret]) { first, _ in first }
        return try await mirrors.perform(path, query: [], request: formRequest(payload))
    }

    private func formRequest(_ fields: [String: String]) -> URLRequest {
        var request = URLRequest(url: URL(string: "https://placeholder.invalid")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        request.httpBody = Data(fields.map { field, value in
            field + "=" + (value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")
        }.joined(separator: "&").utf8)
        return request
    }

    private func failure(_ data: Data, _ status: Int) -> Failure {
        switch (try? JSONDecoder().decode(OAuthError.self, from: data))?.error {
        case "invalid_client", "incorrect_client_credentials": .invalidClient
        case "invalid_grant", "invalid_token": .notConnected
        case "expired_token": .expired
        case "access_denied": .denied
        default: status == 401 || status == 403 ? .notConnected : .unavailable
        }
    }

    private func persist(_ session: Session) throws {
        guard keychain.write(try JSONEncoder().encode(session)) else { throw Failure.credentials }
    }
}

private final class KinopubRedirectPolicy: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

protocol KinopubSessionStore {
    func read() -> Data?
    func write(_ value: Data) -> Bool
    func delete() -> Bool
}

private struct KinopubKeychain: KinopubSessionStore {
    private let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: AppIdentity.bundleID + ".kinopub",
        kSecAttrAccount as String: "session"
    ]
    func read() -> Data? {
        var options = query
        options[kSecReturnData as String] = true
        var value: CFTypeRef?
        return SecItemCopyMatching(options as CFDictionary, &value) == errSecSuccess ? value as? Data : nil
    }
    func write(_ value: Data) -> Bool {
        let attributes = [kSecValueData as String: value]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        guard status == errSecItemNotFound else { return status == errSecSuccess }
        var options = query
        options[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        options[kSecValueData as String] = value
        return SecItemAdd(options as CFDictionary, nil) == errSecSuccess
    }
    func delete() -> Bool {
        let status = SecItemDelete(query as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }
}

struct KinopubShelf: Identifiable {
    let id: String
    let title: String
    let items: [KinopubItem]
}
private struct KinopubItems: Decodable { let items: [KinopubItem] }
private struct KinopubItemEnvelope: Decodable { let item: KinopubItem }
private struct KinopubStreams: Decodable { let files: [KinopubStream] }

struct KinopubItem: Decodable, Identifiable {
    struct Posters: Decodable {
        let medium: URL?
        let big: URL?
    }
    let id: Int
    let title: String
    let plot: String?
    var imdb: Int? = nil
    var year: Int? = nil
    let posters: Posters?
    let videos: [KinopubVideo]?
    let seasons: [KinopubSeason]?
    var poster: URL? { [posters?.big, posters?.medium].compactMap { $0 }.first { $0.scheme == "https" } }
}

struct KinopubSeason: Decodable {
    let number: Int
    let title: String?
    let episodes: [KinopubVideo]
}
struct KinopubVideo: Decodable {
    let id: Int?
    let number: Int?
    let title: String?
    let files: [KinopubStream]?
}
struct KinopubStream: Decodable {
    struct Variants: Decodable { let hls: URL?; let hls2: URL?; let hls4: URL?; let http: URL? }
    let w: Int?
    let url: Variants?
    let urls: Variants?
    var secureURL: URL? {
        guard let variants = urls ?? url else { return nil }
        return [variants.hls4, variants.hls, variants.hls2, variants.http].compactMap { $0 }.first { $0.scheme == "https" }
    }
}

struct KinopubAccount: Decodable, Equatable {
    let username: String
    let days: Int
    let active: Bool?
    init(username: String, days: Int, active: Bool?) {
        self.username = username
        self.days = days
        self.active = active
    }
    private enum CodingKeys: String, CodingKey { case username, subscription }
    private struct Subscription: Decodable { let days: Int?; let active: Bool? }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        username = try c.decode(String.self, forKey: .username)
        let subscription = try c.decodeIfPresent(Subscription.self, forKey: .subscription)
        days = subscription?.days ?? 0
        active = subscription?.active
    }
}
struct KinopubAccountEnvelope: Decodable { let user: KinopubAccount }
