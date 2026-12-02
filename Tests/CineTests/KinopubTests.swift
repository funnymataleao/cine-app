import XCTest
@testable import CineShowcase

private final class MemorySession: KinopubSessionStore {
    var data: Data?
    func read() -> Data? { data }
    func write(_ value: Data) -> Bool { data = value; return true }
    func delete() -> Bool { data = nil; return true }
}

private final class KinopubURLProtocol: URLProtocol {
    static var handler: ((URLRequest) throws -> (Int, Data))?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            let (status, data) = try XCTUnwrap(Self.handler)(request)
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
}

final class KinopubTests: XCTestCase {
    private func network() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [KinopubURLProtocol.self]
        return URLSession(configuration: config)
    }
    private func defaults() -> UserDefaults {
        UserDefaults(suiteName: "cine.kinopub.tests." + UUID().uuidString)!
    }
    private func json(_ string: String) -> Data { Data(string.utf8) }
    private func fixture(_ name: String) throws -> Data {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: name, withExtension: "json", subdirectory: "Fixtures/kinopub"))
        return try Data(contentsOf: url)
    }
    @MainActor private func until(_ condition: () -> Bool) async throws {
        for _ in 0..<200 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out waiting for state")
    }
    @MainActor func testMirrorSelection() async throws {
        let d = defaults()
        let m = KinopubMirrors(network: network(), defaults: d)
        var hosts: [String] = []
        KinopubURLProtocol.handler = { request in
            hosts.append(request.url!.host!)
            if hosts.count == 1 { throw URLError(.notConnectedToInternet) }
            return (400, self.json("{}"))
        }
        let (_, status) = try await m.perform("/oauth2/device", query: [], request: URLRequest(url: URL(string: "https://example.invalid")!))
        XCTAssertEqual(status, 400)
        XCTAssertEqual(hosts, ["api.srvkp.com", "api.srvkp.net"])
        XCTAssertEqual(d.string(forKey: "cine.kinopub.base"), KinopubMirrors.bases[1])
    }
    @MainActor func testSavedMirrorAndFailover() async throws {
        let d = defaults()
        d.set(KinopubMirrors.bases[1], forKey: "cine.kinopub.base")
        let m = KinopubMirrors(network: network(), defaults: d)
        var hosts: [String] = []
        KinopubURLProtocol.handler = { request in
            hosts.append(request.url!.host!)
            return (hosts.count == 2 ? 503 : 200, self.json("{}"))
        }
        let request = URLRequest(url: URL(string: "https://example.invalid")!)
        _ = try await m.perform("/v1/user", query: [], request: request)
        _ = try await m.perform("/v1/user", query: [], request: request)
        XCTAssertEqual(hosts, ["api.srvkp.net", "api.srvkp.net", "api.service-kp.com"])
        XCTAssertEqual(d.string(forKey: "cine.kinopub.base"), KinopubMirrors.bases[2])
    }
    @MainActor func testAllMirrorsUnavailable() async {
        KinopubURLProtocol.handler = { _ in throw URLError(.timedOut) }
        let m = KinopubMirrors(network: network(), defaults: defaults())
        do {
            _ = try await m.perform("/oauth2/device", query: [], request: URLRequest(url: URL(string: "https://example.invalid")!))
            XCTFail("Expected failure")
        } catch { XCTAssertEqual(error as? Kinopub.Failure, .unavailable) }
    }
    @MainActor func testDevicePollingAndSlowDown() async throws {
        let code = try fixture("device")
        let token = try fixture("token")
        let account = try fixture("user")
        var polls = 0
        var waits: [Int] = []
        let keychain = MemorySession()
        KinopubURLProtocol.handler = { request in
            if request.url!.path == "/v1/user" { return (200, account) }
            polls += 1
            switch polls {
            case 1: return (200, code)
            case 2: return (400, self.json("{\"error\":\"authorization_pending\"}"))
            case 3: return (400, self.json("{\"error\":\"slow_down\"}"))
            default: return (200, token)
            }
        }
        let service = Kinopub(network: network(), defaults: defaults(), keychain: keychain, clientID: "test-id", clientSecret: "test-fixture", sleep: { waits.append($0) }, arguments: [])
        let decoded = try JSONDecoder().decode(Kinopub.DeviceCode.self, from: code)
        XCTAssertEqual(decoded.user_code.count, 5)
        XCTAssertEqual(decoded.verificationURL.host, "kino.watch")
        service.connect()
        try await until { service.account != nil }
        XCTAssertTrue(service.connected)
        XCTAssertEqual(waits, [5, 5, 10])
        XCTAssertNotNil(keychain.data)
        XCTAssertEqual(service.account?.username, "cine_tester")
    }
    @MainActor func testInvalidClient() async throws {
        KinopubURLProtocol.handler = { _ in (400, self.json("{\"error\":\"incorrect_client_credentials\"}")) }
        let service = Kinopub(network: network(), defaults: defaults(), keychain: MemorySession(), clientID: "test-id", clientSecret: "test-fixture", arguments: [])
        service.connect()
        try await until { service.failureState != nil }
        XCTAssertEqual(service.failureState, .invalidClient)
    }
    func testUserParsing() throws {
        let account = try JSONDecoder().decode(KinopubAccountEnvelope.self, from: fixture("user")).user
        XCTAssertEqual(account, KinopubAccount(username: "cine_tester", days: 42, active: true))
        let noSubscription = try JSONDecoder().decode(KinopubAccountEnvelope.self, from: json("{\"user\":{\"username\":\"fixture\"}}")).user
        XCTAssertEqual(noSubscription.days, 0)
    }
    @MainActor func testRefreshOnUnauthorized() async throws {
        let keychain = MemorySession()
        keychain.data = try JSONEncoder().encode(StoredFixture(access: "old", refresh: "refresh", expires: Date().addingTimeInterval(3600)))
        let token = try fixture("token")
        let account = try fixture("user")
        var requests: [String] = []
        KinopubURLProtocol.handler = { request in
            if request.url!.path == "/oauth2/token" {
                requests.append("refresh")
                return (200, token)
            }
            let auth = request.value(forHTTPHeaderField: "Authorization") ?? ""
            requests.append(auth)
            return auth == "Bearer old" ? (401, self.json("{\"error\":\"invalid_token\"}")) : (200, account)
        }
        let service = Kinopub(network: network(), defaults: defaults(), keychain: keychain, clientID: "test-id", clientSecret: "test-fixture", arguments: [])
        await service.loadAccount()
        XCTAssertEqual(requests, ["Bearer old", "refresh", "Bearer fixture-access"])
        XCTAssertEqual(service.account?.days, 42)
    }
    private struct StoredFixture: Codable { let access: String; let refresh: String; let expires: Date }
}
