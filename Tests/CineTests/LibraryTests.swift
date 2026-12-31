import XCTest
@testable import CineShowcase

final class LibraryTests: XCTestCase {
    func testLidarrDownloadUsesTotalTracksForUnmonitoredAlbums() {
        func album(_ files: Int) -> MusicObject {
            ["id": 42, "monitored": false, "statistics": ["trackCount": 0, "totalTrackCount": 8, "trackFileCount": files]]
        }
        let active: MusicObject = ["albumId": 42, "size": 378694220, "sizeleft": 2375680]
        XCTAssertEqual(MusicLibraryManager.downloadState(album: album(0), queue: [active]), .downloading(99))
        XCTAssertEqual(MusicLibraryManager.downloadState(album: album(0), queue: [["albumId": 42]]), .queued)
        XCTAssertEqual(MusicLibraryManager.downloadState(album: album(0), queue: [["albumId": 43]]), .absent)
        XCTAssertEqual(MusicLibraryManager.downloadState(album: album(7), queue: []), .absent)
        let completed: MusicObject = ["albumId": 42, "size": 378694220, "sizeleft": 0, "trackedDownloadState": "importPending"]
        XCTAssertEqual(MusicLibraryManager.downloadState(album: album(0), queue: [completed]), .importing)
        XCTAssertEqual(MusicLibraryManager.downloadState(album: album(8), queue: [completed]), .available)
        XCTAssertEqual(MusicLibraryManager.downloadState(album: album(8), queue: [active]), .available)
    }

    private func musicRelease(_ id: String, _ reason: String? = nil) throws -> ManagedRelease {
        try XCTUnwrap(ManagedRelease(["guid": id, "indexerId": 1, "title": "Fixture", "protocol": "torrent",
                                      "approved": reason == nil, "rejections": reason.map { [$0] } ?? []]))
    }

    func testLidarrWaitsForDurationAndRetriesOnlySearch() async throws {
        let wrong = try musicRelease("1", "Wrong album")
        let pending = try musicRelease("2", "Album duration is missing, unable to validate size until it is available")
        let ok = try musicRelease("3")
        var reads = 0, searches = 0
        let result = try await LidarrReleaseSearch.load(duration: nil, readDuration: {
            reads += 1
            return reads == 2 ? 1826691 : 0
        }, search: {
            searches += 1
            return searches == 1 ? [wrong, pending] : [wrong, ok]
        }, pause: {})
        XCTAssertEqual(searches, 2)
        XCTAssertEqual(reads, 2)
        XCTAssertEqual(result.filter(\.approved).map(\.guid), ["3"])
        XCTAssertFalse(LidarrReleaseSearch.needsDuration([pending, ok]))
        XCTAssertFalse(LidarrReleaseSearch.needsDuration([wrong]))
        XCTAssertFalse(LidarrReleaseSearch.message([wrong, pending]).contains("Wrong album"))
    }

    func testLidarrDurationWaitIsBoundedAndCancellable() async throws {
        let pending = try musicRelease("1", "Album duration unavailable")
        var reads = 0, searches = 0
        _ = try await LidarrReleaseSearch.load(duration: 0, readDuration: { reads += 1; return 0 },
                                               search: { searches += 1; return [pending] }, pause: {})
        XCTAssertEqual(reads, 8)
        XCTAssertEqual(searches, 1)
        do {
            _ = try await LidarrReleaseSearch.load(duration: 0, readDuration: { 0 },
                                                   search: { XCTFail(); return [] }, pause: { throw CancellationError() })
            XCTFail("Expected cancellation")
        } catch is CancellationError {}
    }

    func testCocoonResolvesAlbumAndSingleSeparately() {
        let album = UUID(), single = UUID()
        let credits = [["name": "Morphine"]]
        let a: MusicObject = ["title": "Cocoon", "artist-credit": credits, "primary-type": "Album", "id": album.uuidString]
        let b: MusicObject = ["title": "Cocoon", "artist-credit": credits, "primary-type": "Single", "id": single.uuidString]
        func match(_ rows: [MusicObject], _ kind: MusicItemKind) -> UUID? {
            MusicArtistInfoService.matchingGroup(rows, title: "Cocoon", artist: "Morphine", kind: kind)
        }
        XCTAssertEqual(match([b, a], .album), album)
        XCTAssertEqual(match([a, b], .single), single)
        XCTAssertNil(match([b], .album))
        XCTAssertNil(match([a, b], .song))
        var another = a
        another["id"] = UUID().uuidString
        XCTAssertNil(match([a, another], .album))
        another["artist-credit"] = [["name": "Aviino"]]
        XCTAssertEqual(match([another, a], .album), album)
        let editions: [MusicObject] = [b, a, a].map { ["release-group": $0, "artist-credit": credits] }
        XCTAssertEqual(match(editions, .album), album)
        XCTAssertNil(MusicLibraryManager.preferred([["albumType": "Single"]], kind: .album))
        let rows = [["albumType": "Single"], ["albumType": "Album"]]
        XCTAssertEqual(MusicLibraryManager.preferred(rows, kind: .album)?["albumType"] as? String, "Album")
    }

    func testRadarrRepairPreservesEndpointAndRejectsUnsafeHosts() {
        let source = "http://media.local:9696"
        let old = "http://192.168.1.7:7878/radarr"
        XCTAssertEqual(LibraryAutoConnect.repairCandidate(.radarr, saved: old, prowlarr: source), "http://media.local:7878/radarr")
        for value in ["http://other.local:7878", "http://203.0.113.1", "https://192.168.1.1",
                      "http://user@192.168.1.7", old + "?q=1", old + "#fragment"] {
            XCTAssertNil(LibraryAutoConnect.repairCandidate(.radarr, saved: value, prowlarr: source))
        }
        XCTAssertNil(LibraryAutoConnect.repairCandidate(.radarr, saved: old, prowlarr: "http://example.org"))
    }

    func testLidarrRepairKeepsItsOwnPortAndSeparatesIndexerTimeout() {
        let old = "http://192.168.1.7:8686"
        let source = "http://media.local:9696"
        XCTAssertEqual(LibraryAutoConnect.repairCandidate(.lidarr, saved: old, prowlarr: source), "http://media.local:8686")
        XCTAssertNil(LibraryAutoConnect.repairCandidate(.lidarr, saved: old, prowlarr: "http://example.org"))
        XCTAssertNil(LibraryAutoConnect.repairCandidate(.sonarr, saved: old, prowlarr: source))
        let client = ArrClient(kind: .lidarr, address: old, apiKey: "")
        XCTAssertEqual(client.timeout(for: "api/v1/rootfolder", method: "GET"), 5)
        XCTAssertEqual(client.timeout(for: "api/v1/release", method: "GET"), 90)
        XCTAssertEqual(client.timeout(for: "api/v1/release", method: "POST"), 20)
    }

    func testRadarrSeparatesLibraryRequestsFromIndexerSearch() {
        let client = ArrClient(kind: .radarr, address: "http://media.local:7878", apiKey: "")
        XCTAssertEqual(client.timeout(for: "api/v3/rootfolder", method: "GET"), 5)
        XCTAssertEqual(client.timeout(for: "api/v3/movie", method: "GET"), 5)
        XCTAssertEqual(client.timeout(for: "api/v3/release", method: "GET"), 90)
        XCTAssertEqual(client.timeout(for: "api/v3/release", method: "POST"), 20)
        XCTAssertFalse(LibraryState.registered.canAdd)
        XCTAssertNotEqual(LibraryState.registered, .available)
    }

    func testRadarrStorageRejectionOutranksMoreFrequentReasons() {
        let other = ["English Language", "Not enough seeders", "CAM is not wanted in profile"]
        XCTAssertFalse(ManagedRelease.blockedByStorage(other))
        XCTAssertTrue(ManagedRelease.blockedByStorage(other + ["Importing after download will exceed available disk space"]))
    }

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
