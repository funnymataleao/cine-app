import XCTest
@testable import CineShowcase

final class LibraryTests: XCTestCase {
    func testDockerHostIsReplacedByServerHost() {
        XCTAssertEqual(LibraryAutoConnect.reachable("http://radarr:7878", via: "http://media.local:9696"), "http://media.local:7878")
        XCTAssertEqual(LibraryAutoConnect.reachable("http://localhost:8989/", via: "http://192.168.1.5:9696"), "http://192.168.1.5:8989")
        XCTAssertEqual(LibraryAutoConnect.reachable("http://192.168.1.7:7878", via: "http://media.local:9696"), "http://192.168.1.7:7878")
        XCTAssertEqual(LibraryAutoConnect.reachable("http://nas.local:7878/radarr", via: "http://media.local:9696"), "http://nas.local:7878/radarr")
    }
    func testAlternativesForContainerIP() {
        XCTAssertEqual(LibraryAutoConnect.alternatives("http://10.21.21.5:7878", base: "http://media.local:9696", kind: .radarr),
                       ["http://10.21.21.5:7878", "http://media.local:7878"])
        XCTAssertEqual(LibraryAutoConnect.alternatives("http://10.21.21.5:80/", base: "http://media.local:9696", kind: .sonarr),
                       ["http://10.21.21.5:80/", "http://media.local:80/", "http://media.local:8989"])
    }
    func testProwlarrApplications() {
        let json = """
        [{"implementation":"Radarr","fields":[{"name":"prowlarrUrl","value":"http://prowlarr:9696"},{"name":"baseUrl","value":"http://radarr_web_1:7878"},{"name":"apiKey","value":"0123456789abcdef0123456789abcdef"}]},
         {"implementation":"Sonarr","fields":[{"name":"baseUrl","value":"http://sonarr:8989"},{"name":"apiKey","value":"fedcba9876543210fedcba9876543210"}]},
         {"implementation":"Lidarr","fields":[{"name":"baseUrl","value":"http://lidarr:8686"},{"name":"apiKey","value":"x"}]}]
        """
        let found = LibraryAutoConnect.parseProwlarrApplications(Data(json.utf8), base: "http://media.local:9696")
        XCTAssertEqual(found.map(\.kind), [.radarr, .sonarr, .lidarr])
        XCTAssertEqual(found.first?.address, "http://media.local:7878")
    }
    func testSeerrServers() {
        let json = #"[{"hostname":"radarr","port":7878,"apiKey":"0123456789abcdef0123456789abcdef","useSsl":false,"baseUrl":""}]"#
        let found = LibraryAutoConnect.parseSeerrServers(Data(json.utf8), kind: .radarr, base: "http://10.0.0.2:5055")
        XCTAssertEqual(found.first?.address, "http://10.0.0.2:7878")
    }
    func testLinkedServiceConnectionSafety() {
        let base = "http://media.local:9696"
        XCTAssertTrue(LibraryAutoConnect.usableKey("fixture-key"))
        XCTAssertFalse(LibraryAutoConnect.usableKey("********"))
        XCTAssertFalse(LibraryAutoConnect.usableKey("••••••••"))
        XCTAssertFalse(LibraryAutoConnect.usableKey(" [REDACTED] "))
        XCTAssertFalse(LibraryAutoConnect.usableKey(" "))
        let docker = LibraryAutoConnect.reachable("http://lidarr_server_1:8686", via: base)
        XCTAssertEqual(docker, "http://media.local:8686")
        XCTAssertEqual(LibraryAutoConnect.sameHostCandidates(docker ?? "", base: base, kind: .lidarr), ["http://media.local:8686"])
        XCTAssertTrue(LibraryAutoConnect.sameHostCandidates("http://other.local:8686", base: base, kind: .lidarr).isEmpty)
        XCTAssertTrue(LibraryAutoConnect.sameHostCandidates("http://media.local:8686", base: "https://media.local", kind: .lidarr).isEmpty)
        XCTAssertTrue(LibraryAutoConnect.sameHostCandidates("http://media.local:8686/?q=1", base: base, kind: .lidarr).isEmpty)
    }

    func testLinkedApplicationWithMaskedOrMissingKeyIsReported() {
        let json = #"[{"implementation":"Lidarr","fields":[{"name":"baseUrl","value":"http://lidarr_server_1:8686"}]},{"implementation":"Radarr","fields":[{"name":"baseUrl","value":"http://radarr_server_1:7878"},{"name":"apiKey","value":"********"}]}]"#
        let found = LibraryAutoConnect.parseProwlarrApplications(Data(json.utf8), base: "http://media.local:9696")
        XCTAssertEqual(found.map(\.kind), [.lidarr, .radarr])
        XCTAssertTrue(found.allSatisfy { !LibraryAutoConnect.usableKey($0.apiKey) })
    }

    func testSeerrState() {
        XCTAssertEqual(SeerrClient.state(status: 5, requests: 1), .available)
        XCTAssertEqual(SeerrClient.state(status: 2, requests: 1), .requested)
        XCTAssertEqual(SeerrClient.state(status: 3, requests: 1), .queued)
        XCTAssertEqual(SeerrClient.state(status: nil, requests: 0), .absent)
    }
    func testDefaultProfileAndRoot() {
        let profiles = [ArrOption(id: 1, name: "Any"), ArrOption(id: 4, name: "HD-1080p")]
        XCTAssertEqual(ArrClient.defaultProfile(profiles, saved: nil)?.id, 4)
        XCTAssertEqual(ArrClient.defaultProfile(profiles, saved: 1)?.id, 1)
        let roots = [ArrOption(id: 2, name: "/movies · 1 TB free")]
        XCTAssertEqual(ArrClient.rootPath(roots[0]), "/movies")
    }
    func testMusicReleaseFilterAndTorrentIdentity() throws {
        let flac = try XCTUnwrap(ManagedRelease(["guid":"fixture", "indexerId":1, "title":"Public domain recording FLAC", "protocol":"torrent", "size":200_000_000, "approved":true]))
        XCTAssertTrue(MusicReleasePreferences.matches(flac, formats: ["FLAC"], maxMB: 250))
        XCTAssertFalse(MusicReleasePreferences.matches(flac, formats: ["MP3"], maxMB: 0))
        XCTAssertFalse(MusicReleasePreferences.matches(flac, formats: ["FLAC"], maxMB: 100))
        XCTAssertNil(ManagedRelease(["guid":"fixture", "indexerId":1, "title":"Fixture", "protocol":"usenet"]))
        XCTAssertEqual(MusicReleasePreferences.selected("FLAC,MP3"), ["FLAC","MP3"])
    }
}
