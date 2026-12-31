import class AVFoundation.AVAudioFile
import class AVFoundation.AVAudioPCMBuffer
import class AVFoundation.AVAudioFormat
import XCTest
import CryptoKit
@testable import CineShowcase

final class YTMusicTests: XCTestCase {
    private func browserFixture() -> BrowserMusicPayload {
        let song = MusicItem(id: "fixture-song", kind: .song, title: "Test music", subtitle: "Test artist",
                             artists: [], album: nil, thumbnail: nil, duration: 180, explicit: false, playlistId: nil)
        let playlist = MusicItem(id: "PLfixture", kind: .playlist, title: "Test playlist", subtitle: "",
                                 artists: [], album: nil, thumbnail: nil, duration: nil, explicit: false, playlistId: "PLfixture")
        return BrowserMusicPayload(version: 1, home: [BrowserMusicShelf(title: "Test home", items: [song, playlist])],
                                   likes: [song], albums: [], playlists: [playlist], history: [song],
                                   playlistTracks: ["PLfixture": [song]], completedPages: ["home", "likes", "playlists", "history"])
    }

    func testBrowserMusicEncryptedMetadataAndProfileIsolation() throws {
        let original = browserFixture()
        XCTAssertTrue(original.isValid)
        let key = SymmetricKey(size: .bits128)
        let plain = try JSONEncoder().encode(original)
        let encrypted = try XCTUnwrap(AES.GCM.seal(plain, using: key,
            authenticating: Data("CINE-MUSIC-IMPORT-v1".utf8)).combined)
        let received = try BrowserMusicPayload.decrypt(encrypted, key: key)
        XCTAssertEqual(received.likes.first?.id, "fixture-song")
        XCTAssertEqual(received.playlistTracks["PLfixture"]?.count, 1)
        XCTAssertThrowsError(try BrowserMusicPayload.decrypt(encrypted, key: SymmetricKey(size: .bits128)))
        let profile = UUID(), other = UUID()
        defer { BrowserMusicSnapshot.clear(profile) }
        try BrowserMusicSnapshot(importedAt: Date(), payload: received).save(profile)
        XCTAssertEqual(BrowserMusicSnapshot.read(profile)?.payload.likes.count, 1)
        XCTAssertNil(BrowserMusicSnapshot.read(other))
        BrowserMusicSnapshot.clear(profile)
        XCTAssertNil(BrowserMusicSnapshot.read(profile))
    }

    func testBrowserMusicRejectsAnonymousAndInvalidArtwork() {
        let empty = BrowserMusicPayload(version: 1, home: browserFixture().home, likes: [], albums: [],
                                        playlists: [], history: [], playlistTracks: [:], completedPages: ["home"])
        XCTAssertFalse(empty.isValid)
        let bad = MusicItem(id: "fixture-song", kind: .song, title: "Test", subtitle: "", artists: [],
                            album: nil, thumbnail: URL(string: "https://example.invalid/track"), duration: 10,
                            explicit: false, playlistId: nil)
        let unsafe = BrowserMusicPayload(version: 1, home: [], likes: [bad], albums: [], playlists: [], history: [],
                                         playlistTracks: [:], completedPages: ["likes"])
        XCTAssertFalse(unsafe.isValid)
    }

    @MainActor func testBrowserMusicLinkReceivesEncryptedLibrary() async throws {
        let profile = UUID()
        let pairing = MusicBrowserPairing()
        defer { pairing.stop(); BrowserMusicSnapshot.clear(profile) }
        pairing.start(profileID: profile)
        for _ in 0..<50 {
            if pairing.link != nil { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        let url = try XCTUnwrap(pairing.link.flatMap(URL.init(string:)), "Local receiver did not start")
        let fragment = try XCTUnwrap(url.fragment)
        var raw = Data()
        var i = fragment.startIndex
        while i < fragment.endIndex {
            let end = fragment.index(i, offsetBy: 2)
            raw.append(try XCTUnwrap(UInt8(fragment[i..<end], radix: 16)))
            i = end
        }
        let key = SymmetricKey(data: raw)
        let plain = try JSONEncoder().encode(browserFixture())
        let encrypted = try XCTUnwrap(AES.GCM.seal(plain, using: key,
            authenticating: Data("CINE-MUSIC-IMPORT-v1".utf8)).combined)
        let port = try XCTUnwrap(url.port)
        let endpoint = try XCTUnwrap(URL(string: "http://127.0.0.1:" + String(port) + "/import"))
        var request = URLRequest(url: endpoint, timeoutInterval: 10)
        request.httpMethod = "POST"
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        request.httpBody = encrypted
        let (_, response) = try await URLSession(configuration: .ephemeral).data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertTrue(pairing.completed)
        XCTAssertEqual(BrowserMusicSnapshot.read(profile)?.payload.playlistTracks["PLfixture"]?.count, 1)
    }

    func testRecommendationPagerContinuesAndDeduplicates() {
        func song(_ id: String) -> MusicItem {
            MusicItem(id: id, kind: .song, title: id, subtitle: "Artist",
                      artists: [.init(id: "UCartist", name: "Artist")], album: nil,
                      thumbnail: URL(string: "https://lh3.googleusercontent.com/cover"),
                      duration: 180, explicit: false, playlistId: nil)
        }
        let liked = song("liked"), existing = song("existing")
        var pager = MusicRecommendationPager(likes: [liked], existing: [existing])
        XCTAssertEqual(pager.takeSources(limit: 4), [.seed("existing"), .seed("liked")])
        XCTAssertEqual(pager.append([liked, existing, song("new"), song("new")], continuation: "next").map(\.id), ["new"])
        XCTAssertTrue(pager.hasMore)
        XCTAssertEqual(pager.takeSources(), [.continuation("next")])
        XCTAssertTrue(pager.append([song("new")], continuation: "next").isEmpty)
        XCTAssertFalse(pager.hasMore)
    }

    func testOfficialMusicVideoIsNotDiscardedForRectangularArtwork() {
        let video = MusicItem(id: "music-video", kind: .video, title: "Track", subtitle: "Artist",
                              artists: [.init(id: "UCartist", name: "Artist")], album: nil,
                              thumbnail: URL(string: "https://i.ytimg.com/vi/music-video/hqdefault.jpg"),
                              duration: 180, explicit: false, playlistId: nil)
        XCTAssertFalse(MusicCatalogMatch.isMusicCover(video))
        XCTAssertTrue(MusicCatalogMatch.isRecommendation(video))
        var pager = MusicRecommendationPager(likes: [], existing: [])
        XCTAssertEqual(pager.append([video], continuation: nil), [video])
        XCTAssertEqual(MusicCatalogMatch.releaseTitle("A Song - Single"), "a song")
    }

    func testTrackNavigationUsesRecordingRelationshipsNotCompilation() {
        let track = MusicItem(id: "recording", kind: .song, title: "Track", subtitle: "Artist",
                              artists: [.init(id: "UCartist", name: "Artist")],
                              album: .init(id: "MPREalbum", title: "Original album"),
                              thumbnail: nil, duration: 180, explicit: false, playlistId: "PLcompilation")
        XCTAssertEqual(MusicTrackLinks.direct(track, target: .album)?.id, "MPREalbum")
        XCTAssertEqual(MusicTrackLinks.direct(track, target: .album)?.kind, .album)
        XCTAssertEqual(MusicTrackLinks.direct(track, target: .artist)?.id, "UCartist")
        let unlinked = MusicItem(id: "unlinked", kind: .video, title: "Track", subtitle: "Artist",
                                 artists: [.init(id: nil, name: "Artist")], album: nil,
                                 thumbnail: nil, duration: 180, explicit: false, playlistId: "PLcompilation")
        XCTAssertNil(MusicTrackLinks.direct(unlinked, target: .album))
        XCTAssertNil(MusicTrackLinks.direct(unlinked, target: .artist))
    }

    func testCoverMatchSurvivesCacheRecreation() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("matches.json")
        let item = MusicItem(id: "fixture-cover", kind: .song, title: "Track", subtitle: "Artist",
                             artists: [], album: nil, thumbnail: URL(string: "https://lh3.googleusercontent.com/cover"),
                             duration: 180, explicit: false, playlistId: nil)
        let cache = MusicCoverCache(file: file)
        XCTAssertNil(cache.lookup(item))
        cache.store(item)
        XCTAssertEqual(MusicCoverCache(file: file).lookup(item), item)
    }

    func testWeeklyReleaseRequiresPastSevenDays() {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        XCTAssertTrue(MusicDiscovery.isWithinWeek(now, now: now))
        XCTAssertTrue(MusicDiscovery.isWithinWeek(now.addingTimeInterval(-7 * 86400), now: now))
        XCTAssertFalse(MusicDiscovery.isWithinWeek(now.addingTimeInterval(-7 * 86400 - 1), now: now))
        XCTAssertFalse(MusicDiscovery.isWithinWeek(now.addingTimeInterval(1), now: now))
    }

    func testMusicDiscoveryDeduplicatesSavedSongsAndBoundsShelf() throws {
        func song(_ index: Int, artist: String = "Artist") -> MusicItem {
            MusicItem(id: "song-\(index)", kind: .song, title: "Song \(index)", subtitle: artist,
                      artists: [MusicArtistRef(id: nil, name: artist)], album: nil, thumbnail: nil,
                      duration: 180, explicit: false, playlistId: nil)
        }
        let all = (1...492).map { song($0) }
        let saved = MusicShelf(id: "FEmusic_liked_videos", title: "Saved songs", subtitle: nil,
                               style: .cards, items: all, moods: [], more: nil)
        XCTAssertTrue(MusicCatalogMatch.deduplicatedLibrary([saved], likes: all).isEmpty)
        let remaining = MusicCatalogMatch.deduplicatedLibrary([saved], likes: Array(all.prefix(490)))
        XCTAssertEqual(remaining.first?.items.map(\.id), ["song-491", "song-492"])
        XCTAssertEqual(Array(all.prefix(MusicCatalogMatch.shelfPreviewLimit)).count, 30)
        XCTAssertEqual(MusicCatalogMatch.gridBatchSize, 60)
        XCTAssertEqual(all.count, 492)
        XCTAssertEqual(MusicDiscovery.seeds([song(1), song(2), song(3, artist: "Other")]).count, 2)
    }

    func testMusicCoverMatchingPreservesOriginalTrackAndRejectsOtherArtists() throws {
        let artwork = URL(string: "https://lh3.googleusercontent.com/cover")
        let original = MusicItem(id: "video-original", kind: .video, title: "Track (Official Video)",
                                 subtitle: "Artist", artists: [.init(id: nil, name: "Artist")], album: nil,
                                 thumbnail: URL(string: "https://i.ytimg.com/vi/video-original/mqdefault.jpg"),
                                 duration: 180, explicit: false, playlistId: nil)
        func candidate(_ id: String, name: String, title: String = "Track") -> MusicItem {
            MusicItem(id: id, kind: .song, title: title, subtitle: name,
                      artists: [.init(id: nil, name: name)], album: .init(id: "MPREalbum", title: "Album"),
                      thumbnail: artwork, duration: 181, explicit: false, playlistId: nil)
        }
        let wrong = candidate("wrong", name: "Other artist")
        let remix = candidate("remix", name: "Artist", title: "Track (Remix)")
        let right = candidate("right", name: "Artist")
        XCTAssertFalse(MusicCatalogMatch.isMusicCover(original))
        XCTAssertNil(MusicCatalogMatch.best(original, candidates: [wrong, remix]))
        let matched = try XCTUnwrap(MusicCatalogMatch.best(original, candidates: [wrong, remix, right]))
        let result = MusicCatalogMatch.metadata(original, cover: matched)
        XCTAssertEqual(result.id, original.id)
        XCTAssertEqual(result.thumbnail, artwork)
        XCTAssertEqual(result.album?.title, "Album")
    }

    func testTVMusicLibraryUsesSelectedTabOnly() throws {
        func tile(_ id: String, _ title: String, _ kind: String) -> MusicObject {
            let command: MusicObject = kind == "TILE_CONTENT_TYPE_PLAYLIST"
                ? ["browseEndpoint": ["browseId": id]]
                : ["watchEndpoint": ["videoId": id]]
            return ["tileRenderer": [
                "contentType": kind,
                "metadata": ["tileMetadataRenderer": ["title": ["simpleText": title]]],
                "onSelectCommand": command
            ]]
        }
        let song = tile("song123", "Test song", "TILE_CONTENT_TYPE_VIDEO")
        let album = tile("VLOLAKtest", "Test album", "TILE_CONTENT_TYPE_PLAYLIST")
        let other = tile("VLPLvideo", "Other tab", "TILE_CONTENT_TYPE_PLAYLIST")
        func tab(_ selected: Bool, _ items: [MusicObject]) -> MusicObject {
            ["tabRenderer": ["selected": selected, "content": ["tvSurfaceContentRenderer": [
                "content": ["gridRenderer": ["items": items]]
            ]]]]
        }
        let root: MusicObject = ["contents": ["tvBrowseRenderer": ["content": ["tvSecondaryNavRenderer": [
            "sections": [["tvSecondaryNavSectionRenderer": ["tabs": [tab(false, [other]), tab(true, [song, album])]]]]
        ]]]]]
        let (items, _) = try TVMusicLibraryParser.library(root)
        XCTAssertEqual(items.map(\.id), ["song123", "OLAKtest"])
        XCTAssertEqual(items.map(\.kind), [.song, .album])
        XCTAssertThrowsError(try TVMusicLibraryParser.library(["contents": [:]]))
    }

    func testTVMusicEmptyLibraryPromoIsNotAnError() throws {
        let promo: MusicObject = ["genericPromoRenderer": ["title": ["content": "Aucun titre"]]]
        let surface: MusicObject = ["tvSurfaceContentRenderer": ["content": promo]]
        let tab: MusicObject = ["tabRenderer": ["selected": true, "content": surface]]
        let root: MusicObject = ["contents": ["tvBrowseRenderer": ["content": ["tvSecondaryNavRenderer": [
            "sections": [["tvSecondaryNavSectionRenderer": ["tabs": [tab]]]]
        ]]]]]
        let (items, next) = try TVMusicLibraryParser.library(root)
        XCTAssertTrue(items.isEmpty)
        XCTAssertNil(next)
        let playlist: MusicObject = ["contents": ["tvBrowseRenderer": ["content": surface]]]
        let (tracks, continuation) = try TVMusicLibraryParser.playlist(playlist)
        XCTAssertTrue(tracks.isEmpty)
        XCTAssertNil(continuation)
        XCTAssertThrowsError(try TVMusicLibraryParser.library(["contents": [:]]))
    }

    func testAccountSnapshotIsScopedToProfileAndRevision() {
        let profile = UUID()
        let other = UUID()
        defer { MusicAccountSnapshot.clear(profileID: profile) }
        let snapshot = MusicAccountSnapshot(revision: 7, fetchedAt: Date(), likes: [], library: [],
                                            home: [], moods: [], partial: true, likesVerifiedByMusic: false)
        snapshot.save(profileID: profile)
        XCTAssertNotNil(MusicAccountSnapshot.read(profileID: profile, revision: 7))
        XCTAssertNil(MusicAccountSnapshot.read(profileID: profile, revision: 8))
        XCTAssertNil(MusicAccountSnapshot.read(profileID: other, revision: 7))
        MusicAccountSnapshot.clear(profileID: profile)
        XCTAssertNil(MusicAccountSnapshot.read(profileID: profile, revision: 7))
    }

    func testPersonalMusicRequiresAuthenticatedResponse() {
        XCTAssertFalse(YouTubeAccount.isAuthenticatedMusicResponse([:]))
        XCTAssertFalse(YouTubeAccount.isAuthenticatedMusicResponse(["responseContext": ["mainAppWebResponseContext": ["loggedOut": true]]]))
        XCTAssertTrue(YouTubeAccount.isAuthenticatedMusicResponse(["responseContext": ["mainAppWebResponseContext": ["loggedOut": false]]]))
        let tracked: MusicObject = ["responseContext": ["serviceTrackingParams": [["params": [["key": "logged_in", "value": "1"]]]]]]
        XCTAssertTrue(YouTubeAccount.isAuthenticatedMusicResponse(tracked))
        var rejected = tracked
        rejected["error"] = ["code": 401]
        XCTAssertFalse(YouTubeAccount.isAuthenticatedMusicResponse(rejected))
        let contradictory: MusicObject = ["responseContext": ["mainAppWebResponseContext": ["loggedOut": true], "serviceTrackingParams": [["params": [["key": "logged_in", "value": "1"]]]]]]
        XCTAssertFalse(YouTubeAccount.isAuthenticatedMusicResponse(contradictory))
    }

    private func fixture(_ name: String) throws -> MusicObject {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: name, withExtension: "json", subdirectory: "Fixtures/ytmusic"))
        let data = try Data(contentsOf: url)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? MusicObject)
    }
    private func assertItems(_ items: [MusicItem], file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(items.isEmpty, file: file, line: line)
        XCTAssertTrue(items.allSatisfy { !$0.id.isEmpty && !$0.title.isEmpty && !$0.kind.rawValue.isEmpty }, file: file, line: line)
    }
    func testLiveFeeds() throws {
        for name in ["home", "home_continuation", "charts", "new_releases", "mood_category"] {
            let feed = MusicParser.feed(try fixture(name), browseID: name == "charts" ? "FEmusic_charts" : "FEmusic_home")
            XCTAssertFalse(feed.shelves.isEmpty, name)
            assertItems(feed.shelves.flatMap(\.items))
            if name == "home" {
                XCTAssertGreaterThanOrEqual(feed.shelves.count, 3)
                XCTAssertNotNil(feed.continuation)
                XCTAssertTrue(feed.shelves.contains { $0.isCountryPopularity })
            }
            if name == "charts" { XCTAssertTrue(feed.shelves.allSatisfy { $0.style == .chart }) }
        }
        let moods = MusicParser.moods(try fixture("moods_and_genres"))
        XCTAssertFalse(moods.isEmpty)
        XCTAssertTrue(moods.allSatisfy { !$0.title.isEmpty && !$0.params.isEmpty })
    }
    func testSearchFiltersAndSuggestions() throws {
        for filter in MusicSearchFilter.allCases {
            let results = MusicParser.search(try fixture("search_" + filter.rawValue), filter: filter)
            assertItems(results)
            switch filter {
            case .all: XCTAssertEqual(results.first?.kind, .artist)
            case .songs: XCTAssertTrue(results.allSatisfy { $0.kind == .song })
            case .videos: XCTAssertTrue(results.allSatisfy { $0.kind == .video })
            case .albums: XCTAssertTrue(results.allSatisfy { $0.kind == .album || $0.kind == .single })
            case .artists: XCTAssertTrue(results.allSatisfy { $0.kind == .artist })
            case .playlists: XCTAssertTrue(results.allSatisfy { $0.kind == .playlist })
            }
        }
        XCTAssertFalse(MusicParser.suggestions(try fixture("suggestions")).isEmpty)
    }
    func testCollectionsArtistAndRadio() throws {
        let album = try MusicParser.collection(fixture("album"), id: "MPREtest", kind: .album)
        assertItems([album.item])
        assertItems(album.tracks)
        XCTAssertNotNil(album.item.thumbnail)
        XCTAssertNotNil(album.year)
        XCTAssertEqual(album.trackCount, album.tracks.count)
        let playlist = try MusicParser.collection(fixture("playlist"), id: "VLPLtest", kind: .playlist)
        assertItems([playlist.item])
        assertItems(playlist.tracks)
        XCTAssertEqual(playlist.item.id, "PLtest")
        let artist = try MusicParser.artist(fixture("artist"), id: "UCtest")
        assertItems([artist.artist])
        assertItems(artist.shelves.flatMap(\.items))
        XCTAssertNotNil(artist.radioPlaylistId)
        XCTAssertNotNil(artist.banner)
        let radio = MusicParser.radio(try fixture("radio"))
        assertItems(radio.tracks)
        XCTAssertNotNil(radio.continuation)
    }
    func testArtistPageVideoShelvesAndBiography() throws {
        let root = try fixture("artist")
        let page = try MusicParser.artist(root, id: "UCtest")
        let albumShelves = page.shelves.filter { !$0.items.isEmpty && $0.items.allSatisfy { $0.kind == .album || $0.kind == .single } }
        XCTAssertFalse(albumShelves.isEmpty)
        XCTAssertTrue(albumShelves.contains { $0.moreParams != nil && $0.sourceBrowseID != nil })
        XCTAssertTrue(page.shelves.contains { $0.style == .songsGrid && $0.moreParams != nil && $0.sourceBrowseID != nil })
        XCTAssertNotNil(page.description)
        let videos = page.shelves.filter { $0.style == .videos }
        XCTAssertFalse(videos.isEmpty)
        XCTAssertTrue(videos.allSatisfy { $0.items.allSatisfy { $0.kind == .song || $0.kind == .video } })
        XCTAssertFalse(MusicParser.feed(root).shelves.contains { $0.style == .videos })
        XCTAssertFalse(page.topTracks.isEmpty)
        XCTAssertTrue(page.topTracks.allSatisfy {
            $0.artists.contains { MusicCatalogMatch.normalize($0.name) == MusicCatalogMatch.normalize(page.artist.title) || $0.id == page.artist.id }
        })
    }

    func testLegacyHeadersAndUnknownRenderer() throws {
        let track: MusicObject = ["musicResponsiveListItemRenderer": [
            "flexColumns": [["musicResponsiveListItemFlexColumnRenderer": ["text": ["runs": [["text": "Test track"]]]]]],
            "playlistItemData": ["videoId": "test-video"],
            "fixedColumns": [["musicResponsiveListItemFixedColumnRenderer": ["text": ["runs": [["text": "3:41"]]]]]],
            "badges": [["musicInlineBadgeRenderer": ["icon": ["iconType": "MUSIC_EXPLICIT_BADGE"]]]]
        ]]
        let legacy: MusicObject = ["header": ["musicDetailHeaderRenderer": ["title": ["runs": [["text": "Test album"]]]]],
                                   "contents": ["musicShelfRenderer": ["contents": [track, ["unknownRenderer": ["title": "ignored"]]]]]]
        let collection = try MusicParser.collection(legacy, id: "MPREtest", kind: .album)
        XCTAssertEqual(collection.item.title, "Test album")
        XCTAssertEqual(collection.tracks.count, 1)
        XCTAssertEqual(collection.tracks.first?.duration, 221)
        XCTAssertEqual(collection.tracks.first?.explicit, true)
        let oldArtist: MusicObject = ["header": ["musicVisualHeaderRenderer": ["title": ["runs": [["text": "Test artist"]]]]],
                                      "contents": ["musicShelfRenderer": ["title": ["runs": [["text": "Songs"]]], "contents": [track, ["unknownRenderer": [:]]]]]]
        let artist = try MusicParser.artist(oldArtist, id: "UCtest")
        XCTAssertEqual(artist.artist.title, "Test artist")
        XCTAssertEqual(artist.shelves.flatMap(\.items).count, 1)
    }
    func testDurationArtistRunsAndArtwork() {
        XCTAssertEqual(MusicParser.duration("3:41"), 221)
        XCTAssertEqual(MusicParser.duration("1:03:41"), 3821)
        XCTAssertNil(MusicParser.duration("3:99"))
        let artist = ["text": "Artist", "navigationEndpoint": ["browseEndpoint": ["browseId": "UCtest"]]] as MusicObject
        XCTAssertEqual(MusicParser.artists([artist, ["text": " • "], artist]), [MusicArtistRef(id: "UCtest", name: "Artist")])
        func item(_ url: String) -> MusicItem {
            MusicItem(id: "test", kind: .song, title: "Test", subtitle: "", artists: [], album: nil, thumbnail: URL(string: url), duration: nil, explicit: false, playlistId: nil)
        }
        for host in ["lh3.googleusercontent.com", "yt3.ggpht.com"] {
            XCTAssertEqual(item("https://\(host)/cover=w120-h120-l90-rj").artwork(size: 600)?.absoluteString, "https://\(host)/cover=w600-h600-l90-rj")
        }
        let video = item("https://i.ytimg.com/vi/test/mqdefault.jpg")
        XCTAssertEqual(video.artwork(size: 480)?.lastPathComponent, "hqdefault.jpg")
        XCTAssertEqual(video.artwork(size: 600)?.lastPathComponent, "maxresdefault.jpg")
    }
    func testStreamSelectionAndErrors() throws {
        XCTAssertNotNil(try MusicStreamResolver.progressiveURL(fixture("player_ok")))
        XCTAssertThrowsError(try MusicStreamResolver.progressiveURL(fixture("player_error"))) {
            guard case MusicError.unplayable = $0 else { return XCTFail("Expected unplayable") }
        }
        func player(_ itags: [Int]) -> MusicObject {
            ["playabilityStatus": ["status": "OK"], "streamingData": ["adaptiveFormats": itags.map { ["itag": $0, "url": "https://example.invalid/\($0)"] as MusicObject }]]
        }
        XCTAssertEqual(try MusicStreamResolver.progressiveURL(player([249, 139, 140]))?.lastPathComponent, "140")
        XCTAssertEqual(try MusicStreamResolver.progressiveURL(player([249, 139]))?.lastPathComponent, "139")
        XCTAssertNil(try MusicStreamResolver.progressiveURL(player([249, 251])))
        let a = "#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"233\",URI=\"233.m3u8\""
        let b = "#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"234\",URI=\"234.m3u8\""
        let base = URL(string: "https://example.invalid/master.m3u8")!
        XCTAssertEqual(MusicStreamResolver.hlsAudioURL(a + "\n" + b, baseURL: base)?.lastPathComponent, "234.m3u8")
        XCTAssertEqual(MusicStreamResolver.hlsAudioURL(a, baseURL: base)?.lastPathComponent, "233.m3u8")
    }
}

private actor FakeMusicCatalog: MusicCatalogProviding {
    let tracks: [MusicItem]
    init(_ tracks: [MusicItem] = []) { self.tracks = tracks }
    func album(_ browseId: String) async throws -> MusicCollectionPage { throw MusicError.notFound }
    func playlist(_ id: String) async throws -> MusicCollectionPage { throw MusicError.notFound }
    func artist(_ channelId: String) async throws -> MusicArtistPage { throw MusicError.notFound }
    func radio(for videoId: String, playlistId: String?) async throws -> (tracks: [MusicItem], continuation: String?) { (tracks, nil) }
    func radioContinuation(_ token: String) async throws -> (tracks: [MusicItem], continuation: String?) { (tracks, nil) }
}

@MainActor private final class FakeMusicEngine: MusicPlaybackEngine {
    var onTick: ((TimeInterval, TimeInterval) -> Void)?
    var onState: ((Bool, Bool) -> Void)?
    var onEnd: ((UUID) -> Void)?
    var onFailure: ((UUID) -> Void)?
    var token: UUID?
    var prepared: UUID?
    var loads: [(URL, TimeInterval)] = []
    var advanced = 0
    var playing = false
    var position = 0.0
    func load(_ url: URL, token: UUID, position: TimeInterval, playing: Bool) {
        self.token = token; self.position = position; self.playing = playing
        loads.append((url, position))
    }
    func enqueue(_ url: URL, token: UUID) -> Bool { prepared = token; return true }
    func advance(to token: UUID, playing: Bool) -> Bool {
        guard token == prepared else { return false }
        self.token = token; prepared = nil; self.playing = playing; advanced += 1
        return true
    }
    func discardPrepared() { prepared = nil }
    func play() { playing = true }
    func pause() { playing = false }
    func seek(to seconds: TimeInterval) { position = seconds }
    func stop() { token = nil; prepared = nil; playing = false }
    func end() { if let token { onEnd?(token) } }
    func fail() { if let token { onFailure?(token) } }
}

extension YTMusicTests {
    private static func track(_ id: String) -> MusicItem {
        MusicItem(id: id, kind: .song, title: id, subtitle: "", artists: [], album: nil, thumbnail: nil, duration: 200, explicit: false, playlistId: nil)
    }
    @MainActor private func makePlayer(_ engine: FakeMusicEngine, radio: [MusicItem] = [], failing: Bool = false) -> MusicPlayer {
        MusicPlayer(engine: engine, catalog: FakeMusicCatalog(radio), resolveAudio: { id in
            if failing { throw MusicError.unplayable("Unavailable") }
            return URL(string: "https://example.invalid/" + id)!
        }, invalidateAudio: { _ in })
    }
    @MainActor private func waitUntil(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0..<100 {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(condition(), "Timed out", file: file, line: line)
    }
    @MainActor func testAlbumEndFallbackAndLateNotification() async throws {
        let engine = FakeMusicEngine(), player = makePlayer(engine, radio: [Self.track("outside")])
        let album = ["a","b","c"].map(Self.track)
        player.play(queue: album, startAt: 0, source: "album", continueWithRadio: false)
        await waitUntil { engine.token != nil }
        let first = try XCTUnwrap(engine.token)
        engine.onState?(true, false)
        XCTAssertTrue(player.actualPlaying)
        engine.onTick?(199.9, 400)
        await waitUntil { engine.prepared != nil }
        engine.onTick?(200, 400)
        XCTAssertEqual(player.current?.id, "b")
        engine.onEnd?(first)
        XCTAssertEqual(player.current?.id, "b")
        engine.onTick?(199.8, 200)
        engine.onState?(false, false)
        XCTAssertFalse(player.actualPlaying)
        try await Task.sleep(for: .milliseconds(1500))
        XCTAssertEqual(player.current?.id, "c")
        engine.end()
        XCTAssertNil(player.current)
        XCTAssertFalse(player.isPlaying)
        player.play(queue: album, startAt: 0, source: "album", continueWithRadio: false)
        await waitUntil { engine.token != nil }
        XCTAssertEqual(player.current?.id, "a")
        XCTAssertTrue(player.isPlaying)
        player.stop()
    }

    @MainActor func testAlbumPauseNearEndDoesNotSkip() async throws {
        let engine = FakeMusicEngine(), player = makePlayer(engine)
        player.autoplay = false
        player.play(queue: ["a","b"].map(Self.track), startAt: 0, source: "album")
        await waitUntil { engine.token != nil }
        engine.onTick?(199.5, 200)
        player.togglePlayPause()
        try await Task.sleep(for: .milliseconds(1500))
        XCTAssertEqual(player.current?.id, "a")
        player.seek(to: 30)
        player.togglePlayPause()
        XCTAssertTrue(engine.playing)
        XCTAssertEqual(engine.position, 30)
        player.stop()
    }

    @MainActor func testNativeQueuePlaysWholeAlbum() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("cine-queue-silence.caf")
        defer { try? FileManager.default.removeItem(at: url) }
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44100))
        buffer.frameLength = 44100
        buffer.floatChannelData?[0].initialize(repeating: 0, count: 44100)
        do {
            let file = try AVAudioFile(forWriting: url, settings: format.settings)
            try file.write(from: buffer)
        }
        let player = MusicPlayer(engine: AVMusicPlaybackEngine(), catalog: FakeMusicCatalog([Self.track("outside")]),
                                 resolveAudio: { _ in url }, invalidateAudio: { _ in })
        defer { player.stop() }
        let album = ["a","b","c"].map(Self.track)
        player.play(queue: album, startAt: 0, source: "album", continueWithRadio: false)
        var heard: [String] = []
        for _ in 0..<240 {
            if let id = player.current?.id, player.actualPlaying, player.clock.elapsed > 0, heard.last != id { heard.append(id) }
            if player.current == nil { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(heard, ["a", "b", "c"])
        XCTAssertNil(player.current)
        XCTAssertFalse(player.isPlaying)
        XCTAssertFalse(player.actualPlaying)
    }

    @MainActor func testPlayerPreviousNextAndShuffle() async {
        let engine = FakeMusicEngine(), player = makePlayer(engine)
        player.autoplay = false
        let tracks = ["a","b","c","d"].map(Self.track)
        player.play(queue: tracks, startAt: 1, source: "test")
        await waitUntil { engine.token != nil }
        XCTAssertEqual(player.current?.id, "b")
        engine.onTick?(4, 200)
        player.previous()
        XCTAssertEqual(player.current?.id, "b")
        XCTAssertEqual(engine.position, 0)
        player.previous()
        XCTAssertEqual(player.current?.id, "a")
        player.next()
        XCTAssertEqual(player.current?.id, "b")
        player.shuffle = true
        XCTAssertEqual(player.current?.id, "b")
        player.shuffle = false
        XCTAssertEqual(player.queue, tracks)
        XCTAssertEqual(player.current?.id, "b")
        player.stop()
        XCTAssertFalse(player.isPlaying)
        XCTAssertNil(player.current)
    }
    @MainActor func testRepeatAndPreparedNext() async {
        let engine = FakeMusicEngine(), player = makePlayer(engine)
        player.autoplay = false
        player.play(queue: ["a","b"].map(Self.track), startAt: 0, source: "test")
        await waitUntil { engine.token != nil }
        engine.onTick?(171, 200)
        await waitUntil { engine.prepared != nil }
        player.next()
        XCTAssertEqual(engine.advanced, 1)
        XCTAssertEqual(player.current?.id, "b")
        player.repeatMode = .one
        engine.end()
        await waitUntil { engine.token != nil }
        XCTAssertEqual(player.current?.id, "b")
        XCTAssertEqual(player.clock.elapsed, 0)
        player.repeatMode = .all
        engine.end()
        XCTAssertEqual(player.current?.id, "a")
        await waitUntil { engine.token != nil }
        player.pauseForVideo()
        XCTAssertFalse(player.isPlaying)
        XCTAssertFalse(engine.playing)
        player.togglePlayPause()
        XCTAssertTrue(engine.playing)
        player.stop()
    }
    @MainActor func testRadioDeduplicatesAndThreeErrorsStop() async {
        let a = Self.track("a"), b = Self.track("b"), c = Self.track("c")
        let engine = FakeMusicEngine(), player = makePlayer(engine, radio: [a, b, b, c])
        player.play(queue: [a], startAt: 0, source: "test")
        await waitUntil { player.queue.count == 3 }
        XCTAssertEqual(player.queue.map(\.id), ["a","b","c"])
        player.stop()
        let failingEngine = FakeMusicEngine(), failing = makePlayer(failingEngine, failing: true)
        failing.autoplay = false
        failing.play(queue: [a,b,c,Self.track("d")], startAt: 0, source: "test")
        await waitUntil { failing.current == nil }
        XCTAssertFalse(failing.isPlaying)
        XCTAssertNotNil(failing.lastError)
    }
    @MainActor func testRetrySamePositionThenSkip() async {
        let engine = FakeMusicEngine(), player = makePlayer(engine)
        player.autoplay = false
        player.play(queue: ["a","b"].map(Self.track), startAt: 0, source: "test")
        await waitUntil { engine.loads.count == 1 }
        engine.onTick?(18, 200)
        engine.fail()
        await waitUntil { engine.loads.count == 2 }
        XCTAssertEqual(engine.loads.last?.1, 18)
        XCTAssertEqual(player.current?.id, "a")
        engine.fail()
        await waitUntil { engine.loads.count == 3 }
        XCTAssertEqual(player.current?.id, "b")
        XCTAssertNotNil(player.lastError)
        player.stop()
    }
}
