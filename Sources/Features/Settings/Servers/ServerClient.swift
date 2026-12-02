import Foundation
import Darwin
import Security
import UIKit

enum ServerKind: String, CaseIterable, Identifiable {
    case kinopub, torrserver, jellyfin, plex, prowlarr, radarr, sonarr, lidarr, overseerr, jellyseerr
    var id: String { rawValue }
    var isManager: Bool { [.prowlarr, .radarr, .sonarr, .lidarr, .overseerr, .jellyseerr].contains(self) }
    static var playback: [Self] { allCases.filter { !$0.isManager } }
    var title: String {
        switch self {
        case .kinopub: "Kinopub"
        case .torrserver: "TorrServer"
        case .jellyfin: "Jellyfin"
        case .plex: "Plex"
        case .prowlarr: "Prowlarr"
        case .radarr: "Radarr"
        case .sonarr: "Sonarr"
        case .lidarr: "Lidarr"
        case .overseerr: "Overseerr"
        case .jellyseerr: "Jellyseerr"
        }
    }
    var symbol: String {
        switch self {
        case .kinopub: "film"
        case .torrserver: "arrow.down.circle"
        case .jellyfin: "play.tv"
        case .plex: "play.rectangle.on.rectangle"
        case .prowlarr: "magnifyingglass"
        case .radarr: "film.stack"
        case .sonarr: "tv"
        case .lidarr: "music.note.list"
        case .overseerr, .jellyseerr: "rectangle.stack.badge.plus"
        }
    }
    var placeholder: String {
        switch self {
        case .torrserver: "http://torrserver.local:8090"
        case .jellyfin: "http://jellyfin.local:8096"
        case .plex: "http://plex.local:32400"
        case .prowlarr: "http://prowlarr.local:9696"
        case .radarr: "http://radarr.local:7878"
        case .sonarr: "http://sonarr.local:8989"
        case .lidarr: "http://lidarr.local:8686"
        case .overseerr: "http://overseerr.local:5055"
        case .jellyseerr: "http://jellyseerr.local:5056"
        case .kinopub: ""
        }
    }
}

enum ServerStatus: String {
    case unconfigured, connected, unreachable
    var title: String {
        switch self {
        case .unconfigured: L("Not configured")
        case .connected: L("Connected")
        case .unreachable: L("Unreachable")
        }
    }
}

enum ServerFailure: Error {
    case invalidAddress, unauthorized, unavailable, invalidResponse, storage, proxyAuthentication, invalidAPIKey
    var message: String {
        switch self {
        case .invalidAddress: L("Enter a valid server address")
        case .unauthorized: L("Incorrect username or password")
        case .unavailable: L("Server is not responding")
        case .invalidResponse: L("Invalid server response")
        case .storage: L("Could not save credentials")
        case .proxyAuthentication: L("Server requires proxy sign-in. Enter its authorized API address.")
        case .invalidAPIKey: L("Invalid API key")
        }
    }
}

struct ServerCredentials {
    static let revisionKey = "cine.server.connectionRevision"
    let kind: ServerKind
    private func notifyConnectionChange() {
        defaults.set(defaults.integer(forKey: Self.revisionKey) + 1, forKey: Self.revisionKey)
    }
    private var prefix: String { "cine.server.\(kind.rawValue)." }
    private var defaults: UserDefaults { .standard }
    var address: String { defaults.string(forKey: prefix + "address") ?? "" }
    var username: String { defaults.string(forKey: prefix + "username") ?? "" }
    var password: String { secret("password") }
    var token: String { secret("token") }
    var userID: String { secret("userID") }
    var name: String { defaults.string(forKey: prefix + "name") ?? "" }
    var hasConfirmedConnection: Bool {
        guard !address.isEmpty else { return false }
        return kind != .torrserver || defaults.bool(forKey: prefix + "explicitConnectionV3")
    }
    func confirmConnection() {
        if kind == .torrserver { defaults.set(true, forKey: prefix + "explicitConnectionV3") }
    }
    var status: ServerStatus {
        guard hasConfirmedConnection else { return .unconfigured }
        return ServerStatus(rawValue: defaults.string(forKey: prefix + "status") ?? "") ?? .unconfigured
    }
    func saveAddress(_ address: String, username: String) {
        defaults.set(address, forKey: prefix + "address")
        defaults.set(username, forKey: prefix + "username")
        if kind == .torrserver { defaults.set(true, forKey: prefix + "confirmedAddressV2") }
    }

    /// Legacy development builds could save auto-discovered addresses as connected.
    /// Do not carry that state forward as an explicit user connection.
    func resetUnconfirmedTorrserverAddress() throws {
        guard kind == .torrserver, !defaults.bool(forKey: prefix + "explicitConnectionV3") else { return }
        if !address.isEmpty { try remove() }
    }
    func saveStatus(_ status: ServerStatus, name: String = "") {
        defaults.set(status.rawValue, forKey: prefix + "status")
        defaults.set(name, forKey: prefix + "name")
        notifyConnectionChange()
    }
    private func query(_ field: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: AppIdentity.bundleID + ".servers",
         kSecAttrAccount as String: kind.rawValue + "." + field]
    }
    private func secret(_ field: String) -> String {
        var q = query(field)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }
    func saveSecret(_ value: String, field: String) throws {
        let q = query(field)
        if value.isEmpty {
            let code = SecItemDelete(q as CFDictionary)
            guard code == errSecSuccess || code == errSecItemNotFound else { throw ServerFailure.storage }
            return
        }
        let data = Data(value.utf8)
        let code = SecItemUpdate(q as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if code == errSecItemNotFound {
            var item = q
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw ServerFailure.storage }
        } else if code != errSecSuccess { throw ServerFailure.storage }
    }
    func remove() throws {
        for field in ["password", "token", "userID"] { try saveSecret("", field: field) }
        for field in ["address", "username", "name", "status", "explicitConnectionV3"] { defaults.removeObject(forKey: prefix + field) }
        notifyConnectionChange()
    }
}

enum JellyfinAuthorization {
    static func token(_ value: String) -> String { "MediaBrowser Token=\"\(value)\"" }
}

struct JellyfinAuthentication: Decodable {
    let accessToken: String
    let user: User
    struct User: Decodable { let id: String; enum CodingKeys: String, CodingKey { case id = "Id" } }
    enum CodingKeys: String, CodingKey { case accessToken = "AccessToken", user = "User" }
}
struct JellyfinServerInfo: Decodable {
    let serverName: String
    enum CodingKeys: String, CodingKey { case serverName = "ServerName" }
}

enum ServerResponse {
    static func echo(_ data: Data) throws -> String {
        guard let value = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty, !value.hasPrefix("<") else { throw ServerFailure.invalidResponse }
        return value
    }
    static func authentication(_ data: Data) throws -> JellyfinAuthentication {
        let result = try JSONDecoder().decode(JellyfinAuthentication.self, from: data)
        guard !result.accessToken.isEmpty, !result.user.id.isEmpty else { throw ServerFailure.invalidResponse }
        return result
    }
    static func jellyfinInfo(_ data: Data) throws -> String {
        let result = try JSONDecoder().decode(JellyfinServerInfo.self, from: data)
        guard !result.serverName.isEmpty else { throw ServerFailure.invalidResponse }
        return result.serverName
    }
    static func plexIdentity(_ data: Data) throws -> String {
        if let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let container = root["MediaContainer"] as? [String: Any] {
            for key in ["friendlyName", "name", "machineIdentifier"] {
                if let name = container[key] as? String, !name.isEmpty { return name }
            }
        }
        let delegate = PlexXML()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        guard parser.parse(), let name = delegate.name else { throw ServerFailure.invalidResponse }
        return name
    }
    private final class PlexXML: NSObject, XMLParserDelegate {
        var name: String?
        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
            if elementName == "MediaContainer" {
                name = ["friendlyName", "name", "machineIdentifier"].compactMap { attributes[$0] }.first { !$0.isEmpty }
            }
        }
    }
}

struct ServerClient {
    private let session: URLSession
    init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 5
        config.timeoutIntervalForResource = 5
        session = URLSession(configuration: config)
    }
    private func request(_ address: String, _ path: String) throws -> URLRequest {
        guard let base = URLComponents(string: address.trimmingCharacters(in: .whitespacesAndNewlines)),
              ["http", "https"].contains(base.scheme?.lowercased() ?? ""), let host = base.host, !host.isEmpty,
              base.user == nil, base.password == nil, base.query == nil, base.fragment == nil,
              let url = base.url else { throw ServerFailure.invalidAddress }
        return URLRequest(url: url.appendingPathComponent(path), timeoutInterval: 5)
    }
    private func send(_ request: URLRequest) async throws -> Data {
        let data: Data
        let response: URLResponse
        do { (data, response) = try await session.data(for: request) }
        catch { throw ServerFailure.unavailable }
        guard let http = response as? HTTPURLResponse else { throw ServerFailure.invalidResponse }
        if [401, 403].contains(http.statusCode) { throw ServerFailure.unauthorized }
        guard (200..<300).contains(http.statusCode) else { throw ServerFailure.unavailable }
        return data
    }
    func torrserver(address: String, username: String, password: String) async throws -> String {
        var req = try request(address, "echo")
        if !username.isEmpty || !password.isEmpty {
            req.setValue("Basic " + Data("\(username):\(password)".utf8).base64EncodedString(), forHTTPHeaderField: "Authorization")
        }
        let version = try ServerResponse.echo(await send(req))
        guard version.lowercased().hasPrefix("matrix.") else { throw ServerFailure.invalidResponse }
        return version
    }
    @MainActor
    func jellyfin(address: String, username: String, password: String) async throws -> (String, JellyfinAuthentication) {
        var req = try request(address, "Users/AuthenticateByName")
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let device = UIDevice.current.identifierForVendor?.uuidString ?? "AppleTV"
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.0"
        req.setValue("MediaBrowser Client=\"CINE\", Device=\"Apple TV\", DeviceId=\"\(device)\", Version=\"\(version)\"", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["Username": username, "Pw": password])

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForResource = 12
        req.timeoutInterval = 12
        let signInSession = URLSession(configuration: config, delegate: HealthRedirectPolicy(), delegateQueue: nil)
        defer { signInSession.invalidateAndCancel() }
        let (data, response): (Data, URLResponse)
        do { (data, response) = try await signInSession.data(for: req) }
        catch is CancellationError { throw CancellationError() }
        catch { throw ServerFailure.unavailable }
        guard let http = response as? HTTPURLResponse else { throw ServerFailure.invalidResponse }
        switch http.statusCode {
        case 200..<300: break
        case 300..<400: throw ServerFailure.proxyAuthentication
        case 401, 403: throw ServerFailure.unauthorized
        case 400..<500: throw ServerFailure.invalidResponse
        default: throw ServerFailure.unavailable
        }

        let auth = try ServerResponse.authentication(data)
        let displayName = try? await ServerResponse.jellyfinInfo(send(request(address, "System/Info/Public")))
        return (displayName ?? req.url?.host ?? ServerKind.jellyfin.title, auth)
    }
    func plex(address: String, token: String) async throws -> String {
        var req = try request(address, "identity")
        req.setValue(token, forHTTPHeaderField: "X-Plex-Token")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        let identity = try ServerResponse.plexIdentity(await send(req))
        var root = try request(address, "")
        root.setValue(token, forHTTPHeaderField: "X-Plex-Token")
        root.setValue("application/json", forHTTPHeaderField: "Accept")
        if let data = try? await send(root), let name = try? ServerResponse.plexIdentity(data) { return name }
        return identity
    }
}

extension ServerClient {
    static func torrserverCandidates(_ address: String) -> [String] {
        let input = address.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidate = input.isEmpty ? ServerKind.torrserver.placeholder : (input.contains("://") ? input : "http://" + input)
        guard var components = URLComponents(string: candidate),
              ["http", "https"].contains(components.scheme ?? ""), let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil, components.query == nil, components.fragment == nil else { return [] }
        var result = [candidate]
        for port in [8090, 8091] {
            components.port = port
            if let value = components.string, !result.contains(value) { result.append(value) }
        }
        return result
    }

    /// Discover only on the current private IPv4 LAN, with a bounded set
    /// of endpoints and a read-only service identity check.
    static func localHostCandidates(ip: UInt32, netmask: UInt32) -> [String] {
        let privateAddress = ip >> 24 == 10 || ip >> 20 == 0xAC1 || ip >> 16 == 0xC0A8
        guard privateAddress, netmask != 0 else { return [] }
        let mask = max(netmask, 0xFFFFFF00)
        let network = ip & mask
        let broadcast = network | ~mask
        guard broadcast > network + 1 else { return [] }
        return ((network + 1)..<broadcast).filter { $0 != ip }.map { address in
            ipv4Address(address)
        }
    }

    private static func ipv4Address(_ address: UInt32) -> String {
        [24, 16, 8, 0].map { String((address >> $0) & 255) }.joined(separator: ".")
    }

    private static func localIPv4Interfaces() -> [(ip: UInt32, mask: UInt32)] {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0, let first else { return [] }
        defer { freeifaddrs(first) }
        var result: [(UInt32, UInt32)] = []
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let current = cursor {
            let item = current.pointee
            cursor = item.ifa_next
            guard let address = item.ifa_addr, let mask = item.ifa_netmask,
                  address.pointee.sa_family == UInt8(AF_INET),
                  String(cString: item.ifa_name).hasPrefix("en"),
                  item.ifa_flags & UInt32(IFF_UP) != 0 else { continue }
            let ip = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            let bits = mask.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            result.append((ip, bits))
        }
        return result
    }

    private static func localLANHosts() -> [String] {
        let hosts = localIPv4Interfaces().flatMap { localHostCandidates(ip: $0.ip, netmask: $0.mask) }
        var seen = Set<String>()
        return Array(hosts.filter { seen.insert($0).inserted }.prefix(254))
    }

    func discoverTorrserver(address: String) async throws -> (String, String) {
        let candidates = Self.torrserverCandidates(address)
        guard !candidates.isEmpty else { throw ServerFailure.invalidAddress }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 1.2
        config.timeoutIntervalForResource = 2
        config.waitsForConnectivity = false
        config.httpMaximumConnectionsPerHost = 2
        let discovery = URLSession(configuration: config)
        defer { discovery.invalidateAndCancel() }
        func probe(_ candidate: String) async -> (String, String)? {
            guard !Task.isCancelled,
                  var req = try? request(candidate, "echo") else { return nil }
            req.timeoutInterval = 1.2
            guard let (data, response) = try? await discovery.data(for: req),
                  let http = response as? HTTPURLResponse, http.statusCode == 200,
                  response.url == req.url, data.count < 128,
                  let version = try? ServerResponse.echo(data),
                  version.lowercased().hasPrefix("matrix.") else { return nil }
            return (candidate, version)
        }
        func firstMatch(_ addresses: [String]) async -> (String, String)? {
            await withTaskGroup(of: (String, String)?.self) { group in
                for candidate in addresses { group.addTask { await probe(candidate) } }
                for await found in group {
                    if let found { group.cancelAll(); return found }
                }
                return nil
            }
        }
        // Never send credentials during discovery.
        if let found = await firstMatch(candidates) { return found }
        let lan = Self.localLANHosts().flatMap { host in [8090, 8091].map { "http://\(host):\($0)" } }
        for start in stride(from: 0, to: lan.count, by: 32) {
            try Task.checkCancellation()
            if let found = await firstMatch(Array(lan[start..<min(start + 32, lan.count)])) { return found }
        }
        throw ServerFailure.unavailable
    }

    static func existingMediaURL(address: String, hash: String, file: TorrServerMedia.File) throws -> URL {
        guard hash.count == 40, hash.allSatisfy({ $0.isHexDigit }), file.isVideo, file.id >= 0,
              let base = URLComponents(string: address), ["http", "https"].contains(base.scheme ?? ""),
              base.user == nil, base.password == nil, base.query == nil, base.fragment == nil,
              let host = base.host, !host.isEmpty, let root = base.url else { throw ServerFailure.invalidAddress }
        return root.appendingPathComponent("play").appendingPathComponent(hash).appendingPathComponent(String(file.id))
    }

    func torrserverInventory(address: String, username: String, password: String) async throws -> [TorrServerMedia] {
        var req = try request(address, "torrents")
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !username.isEmpty || !password.isEmpty {
            req.setValue("Basic " + Data("\(username):\(password)".utf8).base64EncodedString(), forHTTPHeaderField: "Authorization")
        }
        req.httpBody = try JSONSerialization.data(withJSONObject: ["action": "list"])
        return try JSONDecoder().decode([TorrServerMedia].self, from: await send(req))
    }
}

/// Existing server inventory only. CINÉ never searches for or adds downloads.
struct TorrServerMedia: Decodable, Identifiable {
    let hash: String
    let title: String?
    let name: String?
    var file_stats: [File]?
    var data: String? = nil
    var id: String { hash }
    var displayName: String { [title, name].compactMap { $0 }.first { !$0.isEmpty } ?? hash }
    struct File: Decodable, Identifiable {
        let id: Int
        let path: String
        let length: Int64
        var isVideo: Bool { ["mp4", "m4v", "mov", "mkv", "webm", "ts"].contains((path as NSString).pathExtension.lowercased()) }
        var filename: String { (path as NSString).lastPathComponent }
    }
    var videos: [File] { (file_stats ?? []).filter(\.isVideo) }
    private struct Metadata: Decodable {
        struct Identity: Decodable { let tmdb: Int; let type: String }
        let cine: Identity
    }
    static func normalize(_ value: String) -> String {
        value.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            .components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.joined(separator: " ")
    }
    func matches(_ title: Title) -> Bool {
        if let data, let bytes = data.data(using: .utf8),
           let metadata = try? JSONDecoder().decode(Metadata.self, from: bytes) {
            return metadata.cine.tmdb == title.tmdbID && metadata.cine.type == title.kind.rawValue
        }
        let names = [title.name, title.originalName].compactMap { $0 }.filter { !$0.isEmpty }
        let accepted = Set(names.flatMap { value in [Self.normalize(value)] + (title.year.map { [Self.normalize(value + " " + String($0))] } ?? []) })
        return [self.title, name].compactMap { $0 }.contains { accepted.contains(Self.normalize($0)) }
    }
}

/// Resolve only services voluntarily advertised through Bonjour.
/// No credentials are sent while discovering a media server.
@MainActor
private final class MediaBonjourBrowser: NSObject, NetServiceBrowserDelegate, NetServiceDelegate {
    private var browsers: [NetServiceBrowser] = []
    private var services: [NetService] = []
    private var addresses = Set<String>()
    private let kind: ServerKind?
    init(kind: ServerKind? = nil) { self.kind = kind }

    func browse() async -> [String] {
        let types: [String]
        switch kind {
        case .jellyfin: types = ["_jellyfin._tcp.", "_http._tcp.", "_https._tcp."]
        case .plex: types = ["_plexmediasvr._tcp.", "_http._tcp.", "_https._tcp."]
        case .prowlarr, .radarr, .sonarr, .lidarr, .overseerr, .jellyseerr: types = ["_http._tcp.", "_https._tcp."]
        case nil: types = ["_http._tcp.", "_https._tcp.", "_jellyfin._tcp.", "_plexmediasvr._tcp."]
        default: return []
        }
        for type in types {
            let browser = NetServiceBrowser()
            browser.delegate = self
            browsers.append(browser)
            browser.searchForServices(ofType: type, inDomain: "local.")
        }
        try? await Task.sleep(for: .seconds(4))
        for browser in browsers { browser.stop(); browser.delegate = nil }
        for service in services { service.stop(); service.delegate = nil }
        return addresses.sorted()
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        let generic = service.type == "_http._tcp." || service.type == "_https._tcp."
        if let kind, generic && !service.name.localizedCaseInsensitiveContains(kind.title) { return }
        guard !services.contains(where: { $0.name == service.name && $0.type == service.type && $0.domain == service.domain }) else { return }
        services.append(service)
        service.delegate = self
        service.resolve(withTimeout: 2)
    }

    func netServiceDidResolveAddress(_ sender: NetService) {
        guard let host = sender.hostName, sender.port > 0 else { return }
        var components = URLComponents()
        components.scheme = sender.type == "_https._tcp." ? "https" : "http"
        components.host = host.hasSuffix(".") ? String(host.dropLast()) : host
        components.port = sender.port
        if let address = components.string { addresses.insert(address) }
    }
}

extension ServerClient {
    @MainActor
    func discoverAdvertisedMedia(_ kind: ServerKind, address: String) async throws -> [(address: String, version: String)] {
        guard kind == .jellyfin || kind == .plex else { return [] }
        async let advertised = MediaBonjourBrowser().browse()
        async let native = Self.nativeMediaAddresses(kind)
        let input = address.trimmingCharacters(in: .whitespacesAndNewlines)
        let entered = !input.isEmpty && !input.contains("://") ? "http://" + input : input
        let known = ServerKind.allCases.map { ServerCredentials(kind: $0).address }
        let (bonjour, discovered) = await (advertised, native)
        try Task.checkCancellation()

        let hosts = (bonjour + known + [entered]).compactMap { URLComponents(string: $0)?.host }
        let standard = hosts.flatMap { Self.mediaAddresses(kind, host: $0) }
        let candidates = [entered] + discovered + bonjour + standard
        let session = Self.discoverySession()
        defer { session.invalidateAndCancel() }
        let quick = try await Self.probeMedia(kind, addresses: candidates, session: session)
        if !quick.isEmpty { return quick }

        // Bridge-mode containers may answer HTTP and still miss broadcasts.
        // Probe only the selected service's standard port on the private LAN.
        let attempted = Set(candidates)
        let fallback = Self.localLANHosts().flatMap { Self.mediaAddresses(kind, host: $0) }
            .filter { !attempted.contains($0) }
        return try await Self.probeMedia(kind, addresses: fallback, session: session)
    }

    private static func discoverySession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 1.25
        config.timeoutIntervalForResource = 1.5
        config.waitsForConnectivity = false
        return URLSession(configuration: config, delegate: HealthRedirectPolicy(), delegateQueue: nil)
    }

    private static func mediaAddresses(_ kind: ServerKind, host: String) -> [String] {
        kind.standardPorts.compactMap { mediaAddress(host: host, port: $0) }
    }

    private static func mediaAddress(host: String, port: Int) -> String? {
        guard !host.isEmpty, (1...65535).contains(port) else { return nil }
        var components = URLComponents()
        components.scheme = "http"
        components.host = host
        components.port = port
        return components.url?.absoluteString
    }

    private static func probeMedia(_ kind: ServerKind, addresses: [String], session: URLSession) async throws -> [(address: String, version: String)] {
        let client = Self()
        let candidates = Array(Set(addresses.filter { !$0.isEmpty })).sorted()
        var results: [(address: String, version: String)] = []
        for start in stride(from: 0, to: candidates.count, by: 32) {
            try Task.checkCancellation()
            let batch = candidates[start..<min(start + 32, candidates.count)]
            await withTaskGroup(of: (String, String)?.self) { group in
                for address in batch {
                    group.addTask {
                        guard var request = try? client.request(address, kind.publicIdentityPath) else { return nil }
                        request.timeoutInterval = 1.25
                        guard let (data, response) = try? await session.data(for: request),
                              let http = response as? HTTPURLResponse,
                              let name = Self.suggestedIdentity(kind, status: http.statusCode, data: data) else { return nil }
                        return (address, name)
                    }
                }
                for await found in group { if let found { results.append(found) } }
            }
        }
        try Task.checkCancellation()
        return results.sorted { $0.address < $1.address }
    }

    private static func nativeMediaAddresses(_ kind: ServerKind) async -> [String] {
        let worker = Task.detached(priority: .utility) { discoverMediaDatagrams(kind) }
        return await withTaskCancellationHandler {
            await worker.value
        } onCancel: {
            worker.cancel()
        }
    }

    private static func discoverMediaDatagrams(_ kind: ServerKind) -> [String] {
        let jellyfin = kind == .jellyfin
        let port = jellyfin ? 7359 : 32414
        let probe = Array((jellyfin ? "Who is JellyfinServer?" : "M-SEARCH * HTTP/1.0\r\n\r\n").utf8)
        let socket = Darwin.socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard socket >= 0 else { return [] }
        defer { Darwin.close(socket) }
        var enabled: Int32 = 1
        guard setsockopt(socket, SOL_SOCKET, SO_BROADCAST, &enabled, socklen_t(MemoryLayout<Int32>.size)) == 0 else { return [] }

        var targets: Set<String> = ["255.255.255.255"]
        for interface in localIPv4Interfaces() where interface.mask != 0 {
            targets.insert(ipv4Address(interface.ip | ~interface.mask))
        }
        if !jellyfin { targets.insert("239.0.0.250") }

        for host in targets {
            var destination = sockaddr_in()
            destination.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            destination.sin_family = sa_family_t(AF_INET)
            destination.sin_port = UInt16(port).bigEndian
            guard inet_pton(AF_INET, host, &destination.sin_addr) == 1 else { continue }
            withUnsafePointer(to: &destination) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { address in
                    _ = probe.withUnsafeBytes {
                        sendto(socket, $0.baseAddress, $0.count, 0, address, socklen_t(MemoryLayout<sockaddr_in>.size))
                    }
                }
            }
        }

        var candidates = Set<String>()
        var pollState = pollfd(fd: socket, events: Int16(POLLIN), revents: 0)
        let clock = ContinuousClock()
        let deadline = clock.now + .milliseconds(1200)
        var buffer = [UInt8](repeating: 0, count: 8192)
        while !Task.isCancelled, clock.now < deadline, candidates.count < 32 {
            let available = poll(&pollState, 1, 100)
            if available < 0 { break }
            guard available > 0, pollState.revents & Int16(POLLIN) != 0 else { continue }
            var sender = sockaddr_in()
            var size = socklen_t(MemoryLayout<sockaddr_in>.size)
            let count = withUnsafeMutablePointer(to: &sender) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { address in
                    buffer.withUnsafeMutableBytes { recvfrom(socket, $0.baseAddress, $0.count, 0, address, &size) }
                }
            }
            guard count > 0, sender.sin_family == sa_family_t(AF_INET) else { continue }
            let data = Data(buffer.prefix(count))
            let servicePort: Int?
            if jellyfin {
                guard let identity = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let raw = identity["Address"] as? String, identity["Id"] is String else { continue }
                servicePort = URLComponents(string: raw)?.port ?? 8096
            } else {
                let lines = String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline)
                guard lines.first?.hasPrefix("HTTP/1.0 200") == true else { continue }
                servicePort = lines.first { $0.lowercased().hasPrefix("port:") }
                    .flatMap { Int($0.dropFirst(5).trimmingCharacters(in: .whitespaces)) }
            }
            // The sender is reachable on the LAN. The advertised host can be
            // the private address of a container and must not replace it.
            let host = ipv4Address(UInt32(bigEndian: sender.sin_addr.s_addr))
            if let servicePort, let address = mediaAddress(host: host, port: servicePort) { candidates.insert(address) }
        }
        return candidates.sorted()
    }
}

extension ServerClient {
    private final class HealthRedirectPolicy: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    static func managementIdentity(_ kind: ServerKind, data: Data) throws -> String {
        guard kind.isManager,
              let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let app = json["appName"] as? String,
              app.caseInsensitiveCompare(kind.title) == .orderedSame else { throw ServerFailure.invalidResponse }
        return (json["instanceName"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? app
    }

    /// Verify a user-selected service using only its read-only system status.
    /// No search, indexer, download, or configuration operations.
    func checkManagementService(_ kind: ServerKind, address: String, token: String) async throws -> String {
        guard kind.isManager, !token.isEmpty else { throw ServerFailure.invalidAPIKey }
        let path = [.prowlarr, .lidarr].contains(kind) ? "api/v1/system/status" : kind == .overseerr || kind == .jellyseerr ? "api/v1/auth/me" : "api/v3/system/status"
        var req = try request(address, path)
        req.setValue(token, forHTTPHeaderField: "X-Api-Key")
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForResource = 5
        let session = URLSession(configuration: config, delegate: HealthRedirectPolicy(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else { throw ServerFailure.invalidResponse }
        if (300..<400).contains(http.statusCode) { throw ServerFailure.proxyAuthentication }
        if [401, 403].contains(http.statusCode) { throw ServerFailure.invalidAPIKey }
        guard http.statusCode == 200 else { throw ServerFailure.unavailable }
        if kind == .overseerr || kind == .jellyseerr {
            guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  object["id"] != nil else { throw ServerFailure.invalidResponse }
            return kind.title
        }
        return try Self.managementIdentity(kind, data: data)
    }
}

struct LocalServiceSuggestion: Identifiable {
    let kind: ServerKind
    let address: String
    let label: String
    var id: String { kind.rawValue + "|" + address }
}

extension ServerKind {
    var standardPorts: [Int] {
        switch self {
        case .torrserver: [8090, 8091]
        case .jellyfin: [8096]
        case .plex: [32400]
        case .prowlarr: [9696]
        case .radarr: [7878]
        case .sonarr: [8989]
        case .lidarr: [8686]
        case .overseerr: [5055]
        case .jellyseerr: [5056]
        case .kinopub: []
        }
    }

    var publicIdentityPath: String {
        switch self {
        case .torrserver: "echo"
        case .jellyfin: "System/Info/Public"
        case .plex: "identity"
        case .prowlarr, .lidarr: "api/v1/system/status"
        case .radarr, .sonarr: "api/v3/system/status"
        case .overseerr, .jellyseerr: "api/v1/status"
        case .kinopub: ""
        }
    }
}

extension ServerClient {
    static func suggestedIdentity(_ kind: ServerKind, status: Int, data: Data) -> String? {
        // A protected endpoint is a suggestion, not proof of identity.
        if (300..<400).contains(status), kind.isManager { return L("Proxy sign-in required") }
        if [401, 403].contains(status), kind.isManager { return L("API Key") }
        guard status == 200 else { return nil }
        switch kind {
        case .torrserver:
            guard let version = try? ServerResponse.echo(data), version.lowercased().hasPrefix("matrix.") else { return nil }
            return version
        case .jellyfin:
            guard let info = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  (info["ProductName"] as? String)?.localizedCaseInsensitiveContains("Jellyfin") == true else { return nil }
            return try? ServerResponse.jellyfinInfo(data)
        case .plex: return try? ServerResponse.plexIdentity(data)
        case .prowlarr, .radarr, .sonarr, .lidarr: return try? managementIdentity(kind, data: data)
        case .overseerr, .jellyseerr:
            guard let info = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let version = info["version"] as? String, !version.isEmpty else { return nil }
            return L("API Key")
        case .kinopub: return nil
        }
    }

    /// Check only known, voluntarily advertised or user-configured media hosts.
    /// No credentials are transmitted during discovery.
    @MainActor
    func discoverKnownServices() async throws -> [LocalServiceSuggestion] {
        async let bonjour = MediaBonjourBrowser().browse()
        async let jellyfin = Self.nativeMediaAddresses(.jellyfin)
        async let plex = Self.nativeMediaAddresses(.plex)
        let advertised = await bonjour
        let nativeMedia = await (jellyfin, plex)
        try Task.checkCancellation()
        let configured = ServerKind.allCases.compactMap { kind -> (ServerKind, String)? in
            let address = ServerCredentials(kind: kind).address
            return kind == .kinopub || address.isEmpty ? nil : (kind, address)
        }
        let known = configured.map { $0.1 }
        let hosts = Set((advertised + known + nativeMedia.0 + nativeMedia.1).compactMap { URLComponents(string: $0)?.host })
        let session = Self.discoverySession()
        defer { session.invalidateAndCancel() }
        var candidates: [(ServerKind, String)] = configured
        candidates += nativeMedia.0.map { (.jellyfin, $0) }
        candidates += nativeMedia.1.map { (.plex, $0) }
        for address in advertised {
            guard let port = URLComponents(string: address)?.port else { continue }
            for kind in ServerKind.allCases where kind.standardPorts.contains(port) {
                candidates.append((kind, address))
            }
        }
        for host in hosts.sorted() {
            for kind in ServerKind.allCases {
                for port in kind.standardPorts {
                    var components = URLComponents()
                    components.scheme = "http"
                    components.host = host
                    components.port = port
                    if let address = components.string { candidates.append((kind, address)) }
                }
            }
        }
        var seen = Set<String>()
        candidates = candidates.filter { seen.insert($0.0.rawValue + "|" + $0.1).inserted }
        var results: [LocalServiceSuggestion] = []
        for start in stride(from: 0, to: candidates.count, by: 16) {
            try Task.checkCancellation()
            await withTaskGroup(of: LocalServiceSuggestion?.self) { group in
                for (kind, address) in candidates[start..<min(start + 16, candidates.count)] {
                    group.addTask {
                        guard var req = try? request(address, kind.publicIdentityPath) else { return nil }
                        req.timeoutInterval = 1.25
                        guard let (data, response) = try? await session.data(for: req),
                              let http = response as? HTTPURLResponse,
                              let label = Self.suggestedIdentity(kind, status: http.statusCode, data: data) else { return nil }
                        return LocalServiceSuggestion(kind: kind, address: address, label: label)
                    }
                }
                for await result in group { if let result { results.append(result) } }
            }
        }
        return results.sorted { ($0.kind.rawValue, $0.address) < ($1.kind.rawValue, $1.address) }
    }
}
