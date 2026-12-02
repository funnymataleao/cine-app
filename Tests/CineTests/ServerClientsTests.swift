import XCTest
@testable import CineShowcase

final class ServerClientsTests: XCTestCase {
    private func fixture(_ name: String) throws -> Data {
        let bundle = Bundle(for: Self.self)
        let url = try XCTUnwrap(bundle.url(forResource: name, withExtension: nil, subdirectory: "Fixtures/servers"))
        return try Data(contentsOf: url)
    }
    func testTorrServerEcho() throws {
        XCTAssertEqual(try ServerResponse.echo(fixture("echo.txt")), "MatriX.135")
        XCTAssertThrowsError(try ServerResponse.echo(Data()))
    }
    func testJellyfinAuthentication() throws {
        let auth = try ServerResponse.authentication(fixture("authenticate.json"))
        XCTAssertEqual(auth.accessToken, "fixture-token")
        XCTAssertEqual(auth.user.id, "fixture-user")
        XCTAssertThrowsError(try ServerResponse.authentication(Data("{}".utf8)))
    }
    func testJellyfinPublicInfo() throws {
        XCTAssertEqual(try ServerResponse.jellyfinInfo(fixture("public-info.json")), "Fixture Jellyfin")
    }
    func testPlexIdentity() throws {
        XCTAssertEqual(try ServerResponse.plexIdentity(fixture("identity.xml")), "Fixture Plex")
        XCTAssertEqual(try ServerResponse.plexIdentity(fixture("identity.json")), "Fixture Plex")
        XCTAssertThrowsError(try ServerResponse.plexIdentity(Data("{}".utf8)))
    }
    func testTorrServerDiscoveryCandidates() {
        XCTAssertEqual(ServerClient.torrserverCandidates("server.local"), ["http://server.local", "http://server.local:8090", "http://server.local:8091"])
        XCTAssertEqual(ServerClient.torrserverCandidates("http://server.local:8091"), ["http://server.local:8091", "http://server.local:8090"])
        XCTAssertTrue(ServerClient.torrserverCandidates("file:///tmp/server").isEmpty)
        XCTAssertTrue(ServerClient.torrserverCandidates("http://user:pass@server.local").isEmpty)
    }
    func testExistingServerMedia() throws {
        let title = Title(tmdbID: 1, kind: .movie, name: "Open Film", originalName: nil, overview: "", year: 2020, voteAverage: 0)
        let hash = String(repeating: "a", count: 40)
        let item = TorrServerMedia(hash: hash, title: "Open Film (2020)", name: nil, file_stats: [.init(id: 1, path: "Open Film.mp4", length: 42), .init(id: 2, path: "notes.txt", length: 1)])
        XCTAssertTrue(item.matches(title))
        XCTAssertEqual(item.videos.count, 1)
        XCTAssertEqual(try ServerClient.existingMediaURL(address: "http://server.local:8091", hash: hash, file: item.videos[0]).path, "/play/" + hash + "/1")
        XCTAssertThrowsError(try ServerClient.existingMediaURL(address: "http://server.local:8091", hash: "invalid", file: item.videos[0]))
    }
    func testDefaultServerAddresses() {
        XCTAssertEqual(ServerKind.torrserver.placeholder, "http://torrserver.local:8090")
        XCTAssertEqual(ServerKind.jellyfin.placeholder, "http://jellyfin.local:8096")
        XCTAssertEqual(ServerKind.plex.placeholder, "http://plex.local:32400")
        XCTAssertEqual(ServerClient.torrserverCandidates("").first, ServerKind.torrserver.placeholder)
    }
    func testLocalDiscoveryScope() {
        let hosts = ServerClient.localHostCandidates(ip: 0xC0A82A64, netmask: 0xFFFF0000)
        XCTAssertEqual(hosts.count, 253)
        XCTAssertEqual(hosts.first, "192.168.42.1")
        XCTAssertEqual(hosts.last, "192.168.42.254")
        XCTAssertFalse(hosts.contains("192.168.42.100"))
        XCTAssertTrue(ServerClient.localHostCandidates(ip: 0x08080808, netmask: 0xFFFFFF00).isEmpty)
        XCTAssertEqual(ServerClient.localHostCandidates(ip: 0x0A000005, netmask: 0xFFFFFFFC), ["10.0.0.6"])
    }
    func testManagementIdentity() throws {
        XCTAssertEqual(try ServerClient.managementIdentity(.radarr, data: Data(#"{"appName":"Radarr","instanceName":"Test"}"#.utf8)), "Test")
        XCTAssertThrowsError(try ServerClient.managementIdentity(.sonarr, data: Data(#"{"appName":"Radarr"}"#.utf8)))
        XCTAssertFalse(ServerKind.playback.contains(.prowlarr))
        XCTAssertEqual(ServerKind.prowlarr.placeholder, "http://prowlarr.local:9696")
    }
    func testKnownServiceIdentity() {
        XCTAssertEqual(ServerClient.suggestedIdentity(.torrserver, status: 200, data: Data("MatriX.145".utf8)), "MatriX.145")
        XCTAssertNil(ServerClient.suggestedIdentity(.torrserver, status: 200, data: Data("hello".utf8)))
        XCTAssertNotNil(ServerClient.suggestedIdentity(.prowlarr, status: 302, data: Data()))
        XCTAssertNotNil(ServerClient.suggestedIdentity(.radarr, status: 401, data: Data()))
        XCTAssertNotNil(ServerClient.suggestedIdentity(.overseerr, status: 200, data: Data(#"{"version":"1.0"}"#.utf8)))
        XCTAssertFalse(ServerKind.playback.contains(.jellyseerr))
    }
    func testStoredMediaIdentityAndExactFile() throws {
        let title = Title(tmdbID: 42, kind: .movie, name: "Localized name", overview: "", voteAverage: 0)
        let data = Data(#"{"hash":"saved","title":"Original name","file_stats":[{"id":1,"path":"main.mkv","length":300},{"id":2,"path":"alternate.mkv","length":100}],"data":"{\"cine\":{\"tmdb\":42,\"type\":\"movie\"}}"}"#.utf8)
        let entry = try JSONDecoder().decode(TorrServerMedia.self, from: data)
        XCTAssertTrue(entry.matches(title))
        XCTAssertEqual(LastRelease.file(in: entry, title: title, savedID: 2)?.id, 2)
        XCTAssertNil(LastRelease.file(in: entry, title: title, savedID: 99))
        XCTAssertEqual(LastRelease.file(in: entry, title: title, savedID: nil)?.id, 1)
        let suite = "cine.lastrelease.tests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        LastRelease.save("saved", fileID: 2, for: title, defaults: defaults)
        XCTAssertEqual(LastRelease.hash(for: title, defaults: defaults), "saved")
        XCTAssertEqual(LastRelease.fileID(for: title, defaults: defaults), 2)
    }
    func testStoredReleaseFocusPrefersLastPlayedExactFile() {
        let title = Title(tmdbID: 42, kind: .movie, name: "Fixture", overview: "", voteAverage: 0)
        let idle = TorrServerMedia(hash: "idle", title: "Fixture", name: nil, file_stats: nil)
        let first = TorrServerMedia(hash: "first", title: "Fixture", name: nil,
                                    file_stats: [.init(id: 1, path: "first.mkv", length: 300)])
        let saved = TorrServerMedia(hash: "saved", title: "Fixture", name: nil,
                                    file_stats: [.init(id: 1, path: "large.mkv", length: 500),
                                                 .init(id: 2, path: "chosen.mkv", length: 300)])
        let entries = [idle, first, saved]
        XCTAssertEqual(LastRelease.focusTarget(in: entries, title: title, savedHash: "saved", savedID: 2),
                       .init(hash: "saved", fileID: 2))
        XCTAssertEqual(LastRelease.focusTarget(in: entries, title: title, savedHash: "saved", savedID: 99),
                       .init(hash: "saved", fileID: 1))
        XCTAssertEqual(LastRelease.focusTarget(in: entries, title: title, savedHash: nil, savedID: nil),
                       .init(hash: "first", fileID: 1))
        XCTAssertEqual(LastRelease.focusTarget(in: entries, title: title, savedHash: "idle", savedID: nil),
                       .init(hash: "idle", fileID: nil))
        XCTAssertNil(LastRelease.focusTarget(in: [], title: title, savedHash: "saved", savedID: 2))
    }
}
