import XCTest
@testable import CineShowcase

final class MusicCatalogTests: XCTestCase {
    private func fixture() throws -> MusicCatalog.Payload {
        let data = Data("""
        {"albums":[{"id":"a","title":"Example","artist":"Artist","year":2020,"tracks":["t"]}],"tracks":[{"id":"t","title":"Song","artist":"Artist","album":"a","duration":180.5,"number":1,"loved":true}],"playlists":[{"id":"p","name":"Folder / Playlist","tracks":["t"]}]}
        """.utf8)
        return try JSONDecoder().decode(MusicCatalog.Payload.self, from: data)
    }
    func testDecodingAndReferences() throws {
        let payload = try fixture()
        try payload.validate()
        XCTAssertEqual(payload.tracks.first?.duration, 180.5)
        XCTAssertTrue(payload.tracks.first?.loved == true)
        var broken = payload
        broken.playlists[0].tracks = ["missing"]
        XCTAssertThrowsError(try broken.validate())
    }
    @MainActor func testFileRoundTripAndSourceReplacement() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let profile = UUID()
        let store = MusicCatalogStore(profileID: profile, directory: dir)
        let payload = try fixture()
        try store.replace(.init(id: "one", name: "One", payload: payload))
        var duplicate = payload
        duplicate.tracks[0].title = "SONG"
        duplicate.tracks[0].loved = false
        try store.replace(.init(id: "two", name: "Two", payload: duplicate))
        XCTAssertEqual(store.index.tracks.count, 1)
        XCTAssertEqual(store.index.liked.count, 1)
        XCTAssertEqual(store.index.albums.count, 1)
        XCTAssertEqual(store.index.playlists.count, 1)
        let reloaded = MusicCatalogStore(profileID: profile, directory: dir)
        XCTAssertEqual(reloaded.catalog.sources.count, 2)
        try reloaded.replace(.init(id: "one", name: "Updated", payload: payload))
        XCTAssertEqual(reloaded.catalog.sources.count, 2)
        try reloaded.clear(sourceID: "one")
        XCTAssertEqual(reloaded.catalog.sources.map(\.id), ["two"])
        XCTAssertTrue(reloaded.index.liked.isEmpty)
        try reloaded.clear()
        XCTAssertTrue(MusicCatalogStore(profileID: profile, directory: dir).catalog.sources.isEmpty)
    }
    func testOldShelfListAddsAppleLibrary() {
        let old = MusicShelfStore.encode([.builtIn(.likes)])
        let decoded = MusicShelfStore.decode(old)
        XCTAssertEqual(decoded.first?.id, "likes")
        XCTAssertTrue(decoded.first { $0.kind == .appleLibrary }?.enabled == true)
    }
    func testMatchCacheRoundTrip() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("matches.json")
        let cache = MusicCatalogMatches(file: url)
        let item = MusicCatalogIndex.item(id: "match", kind: .album, title: "Example", artist: "Artist")
        await cache.remember(item, for: "catalog:album:one")
        let reloaded = MusicCatalogMatches(file: url)
        let result = await reloaded.cached("catalog:album:one")
        XCTAssertEqual(result, item)
    }
    func testAppleMusicXML() throws {
        let root: [String: Any] = ["Tracks": ["1": ["Track ID": 1, "Name": "Song", "Artist": "Artist", "Album": "Album", "Total Time": 180500, "Track Number": 1, "Loved": true]],
            "Playlists": [["Name": "Music", "Master": true], ["Name": "Playlist", "Playlist Items": [["Track ID": 1]]]]]
        let data = try PropertyListSerialization.data(fromPropertyList: root, format: .xml, options: 0)
        let payload = try AppleMusicFile.decode(data)
        XCTAssertEqual(payload.albums.count, 1)
        XCTAssertEqual(payload.tracks.first?.duration, 180.5)
        XCTAssertEqual(payload.tracks.first?.loved, true)
        XCTAssertEqual(payload.playlists.map(\.name), ["Playlist"])
        XCTAssertEqual(payload.playlists.first?.tracks, ["1"])
    }
    func testAppleMusicDatabaseFragment() throws {
        let data = try XCTUnwrap(Data(base64Encoded: "aGZtYWAAAAAzAQAAAAAAADEuMy4AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA0AAAAAAAAAAAAAAAr+AIU8Xo2fJeVE00T8mtQDm28c8glAy1B3z+H3cvr8z07ZXTz20GXG5kgGJt5l41VAuqTw5z6g+zf6qc5+RxVJBXFM9z72zLflITU/RFLDSCF6EsOrMYBvj+DKtqMa1jI8r3ph3JH+BcWJZGvrxoLUA6BuIpFTsUojLCZZDD7RTO6Uc5sjhXGvRky2TFw2Vj755w7ZGl3L0pVLT3WWYagkY9Z2hp7o5ny6O1Wba7V4SO0FONB1UEFZcVr+h/f8VF2xIohPAH04A3lnB1OhW3pSw4WA=="))
        let payload = try AppleMusicFile.decode(data)
        XCTAssertEqual(payload.albums.first?.title, "Album")
        XCTAssertEqual(payload.tracks.first?.title, "Song")
        XCTAssertEqual(payload.tracks.first?.duration, 180.5)
        XCTAssertEqual(payload.tracks.first?.number, 1)
        XCTAssertEqual(payload.tracks.first?.loved, true)
        XCTAssertEqual(payload.playlists.first?.tracks, payload.tracks.map(\.id))
        XCTAssertThrowsError(try AppleMusicFile.decode(Data(data.dropLast())))
    }
    @MainActor func testAppleMusicUploadPageHasUnrestrictedFilePicker() {
        let html = MusicImportReceiver.page(catalogOnly: true)
        XCTAssertTrue(html.contains(#"id="am" type="file""#))
        XCTAssertFalse(html.contains("accept="))
        XCTAssertFalse(html.contains(#"id="send""#))
        XCTAssertFalse(html.contains("sendFile"))
        XCTAssertTrue(html.contains("/library"))
        XCTAssertTrue(html.contains("aria-live"))
        let other = MusicImportReceiver.page()
        XCTAssertTrue(other.contains(#"id="send""#))
        XCTAssertTrue(other.contains(#"id="am" type="file""#))
        XCTAssertFalse(other.contains("accept="))
    }
    func testExplicitAddAndReplaceIndependentOfFilenameAndService() throws {
        let payload = try fixture()
        var catalog = MusicCatalog()
        try catalog.importPayload(payload, name: "same", service: .appleMusic, target: .add)
        try catalog.importPayload(payload, name: "same", service: .appleMusic, target: .add)
        try catalog.importPayload(payload, name: "same", service: .spotify, target: .add)
        XCTAssertEqual(catalog.sources.count, 3)
        let first = catalog.sources[0].id, second = catalog.sources[1].id, spotify = catalog.sources[2].id
        var changed = payload
        changed.tracks[0].title = "Updated"
        try catalog.importPayload(changed, name: "new filename", service: .appleMusic, target: .replace(first))
        XCTAssertEqual(catalog.sources.count, 3)
        XCTAssertEqual(catalog.sources.first { $0.id == first }?.tracks.first?.title, "Updated")
        XCTAssertEqual(catalog.sources.first { $0.id == second }?.tracks.first?.title, "Song")
        XCTAssertThrowsError(try catalog.importPayload(changed, name: "wrong", service: .appleMusic, target: .replace(spotify)))
        XCTAssertEqual(catalog.sources.first { $0.id == spotify }?.tracks.first?.title, "Song")
        let data = try JSONEncoder().encode(catalog)
        XCTAssertEqual(try JSONDecoder().decode(MusicCatalog.self, from: data), catalog)
    }
    func testSpotifyMetadataPayloadKeepsAlbumAndLikedReferences() throws {
        let song = MusicImportTrack(title: "Song", artist: "Artist", album: "Album", duration: 123)
        let payload = MusicImportSession.catalogPayload([.init(name: "List", tracks: [song]), .init(name: nil, tracks: [song])])
        try payload.validate()
        XCTAssertEqual(payload.tracks.count, 1)
        XCTAssertEqual(payload.albums.count, 1)
        XCTAssertTrue(payload.tracks[0].loved)
        XCTAssertEqual(payload.playlists[0].tracks, [payload.tracks[0].id])
    }
    func testArtworkCacheRoundTrip() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = try XCTUnwrap(URL(string: "https://example.invalid/art.jpg"))
        let cache = MusicCatalogArtwork(directory: dir)
        await cache.remember(url, id: "album")
        let restored = await MusicCatalogArtwork(directory: dir).cached("album")
        XCTAssertEqual(restored, url)
    }

    func testExcludedArtistAcrossSourcesDoesNotMatchSubstrings() throws {
        let wanted = MusicCatalogIndex.item(id: "wanted", kind: .song, title: "Song", artist: "Other Artist")
        let unwanted = MusicCatalogIndex.item(id: "yt", kind: .song, title: "Song", artist: "Blocked Artist")
        let album = MusicCatalogIndex.item(id: "album", kind: .album, title: "Release", artist: "Blocked Artist")
        let artist = MusicCatalogIndex.item(id: "artist", kind: .artist, title: "Blocked Artist", artist: "")
        let similar = MusicCatalogIndex.item(id: "similar", kind: .song, title: "Song", artist: "Blocked Artist Quartet")
        var local = MusicLocalLibrary()
        local.excludedArtists = [MusicCatalogMatch.normalize("Blocked Artist")]
        XCTAssertEqual(local.visible([wanted, unwanted, album, artist, similar]), [wanted, similar])
        let index = MusicUnifiedIndex(catalog: .init(), local: local, account: [artist, album], accountLikes: [wanted, unwanted], accountTracks: [:], disk: .init())
        XCTAssertFalse(index.artists.contains { $0.title == artist.title })
        XCTAssertFalse(index.albums.contains(album))
        XCTAssertEqual(index.liked, [wanted])
    }
    func testPersonalRecommendationCacheProfileAndTasteIsolation() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let profile = UUID()
        let item = MusicCatalogIndex.item(id: "one", kind: .song, title: "Song", artist: "Artist")
        let key = MusicPersonalShelfCache.key(sources: [], accountRevision: 0, browserRevision: 0, language: .en)
        let changed = MusicPersonalShelfCache.key(sources: [], accountRevision: 0, browserRevision: 0, language: .en, excluded: ["artist"])
        MusicPersonalShelfCache.save([item], profileID: profile, key: key, directory: dir)
        XCTAssertEqual(MusicPersonalShelfCache.read(profile, key: key, directory: dir)?.items, [item])
        XCTAssertNil(MusicPersonalShelfCache.read(profile, key: changed, directory: dir))
        XCTAssertNil(MusicPersonalShelfCache.read(UUID(), key: key, directory: dir))
        MusicPersonalShelfCache.save([], profileID: profile, key: key, directory: dir)
        XCTAssertEqual(MusicPersonalShelfCache.read(profile, key: key, directory: dir)?.items, [item])
    }

}
