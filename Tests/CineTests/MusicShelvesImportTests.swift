import XCTest
@testable import CineShowcase

final class MusicShelvesImportTests: XCTestCase {
    func testShelfConfigDefaultsMigrationAndMove() {
        XCTAssertEqual(MusicShelfStore.decode(Data()), MusicShelfStore.defaults)
        XCTAssertFalse(MusicShelfStore.defaults.first { $0.kind == .charts }!.enabled)
        var saved = [MusicShelfConfig.builtIn(.moods), MusicShelfConfig.builtIn(.likes, enabled: false),
                     MusicShelfStore.custom(query: "experimental electronic", tracksOnly: false)!]
        let decoded = MusicShelfStore.decode(MusicShelfStore.encode(saved))
        // Saved order first, then built-ins missing from the saved list.
        XCTAssertEqual(Array(decoded.prefix(3)), saved)
        XCTAssertEqual(decoded.count, MusicShelfStore.defaults.count + 1)
        XCTAssertEqual(decoded[2].title, "Experimental electronic")
        MusicShelfStore.move(&saved, id: "likes", by: -1)
        XCTAssertEqual(saved.map(\.id).prefix(2), ["likes", "moods"])
        MusicShelfStore.move(&saved, id: "likes", by: -1)
        XCTAssertEqual(saved.first?.id, "likes")
        XCTAssertNil(MusicShelfStore.custom(query: "   ", tracksOnly: true))
    }

    func testReleaseLedgerKeepsOnlyThisWeek() {
        let defaults = UserDefaults(suiteName: "MusicShelvesImportTests.ledger")!
        defaults.removePersistentDomain(forName: "MusicShelvesImportTests.ledger")
        let profile = UUID()
        func item(_ id: String) -> MusicItem {
            MusicItem(id: id, kind: .album, title: id, subtitle: "", artists: [], album: nil, thumbnail: nil,
                      duration: nil, explicit: false, playlistId: nil)
        }
        let old = (0..<8).map { item("old\($0)") }
        let start = Date(timeIntervalSince1970: 1_000_000)
        XCTAssertEqual(MusicReleaseLedger.filter(old, profileID: profile, now: start, defaults: defaults).count, 8)
        let fresh = (0..<6).map { item("new\($0)") }
        let later = start.addingTimeInterval(10 * 86_400)
        XCTAssertEqual(MusicReleaseLedger.filter(old + fresh, profileID: profile, now: later, defaults: defaults).map(\.id),
                       fresh.map(\.id))
    }

    func testExportifyAndTuneMyMusicCSV() {
        let exportify = #"""
        "Track URI","Track Name","Artist Name(s)","Album Name","Duration (ms)"
        "spotify:track:1","Song, With Comma","Artist A, Artist B","Album ""One""","215000"
        "spotify:track:2","Second","Solo","Two","180500"
        """#
        let collections = MusicImportCSV.parse(exportify, fallbackName: "Liked Songs")
        XCTAssertEqual(collections.count, 1)
        XCTAssertNil(collections[0].name, "Liked Songs go to favourites")
        XCTAssertEqual(collections[0].tracks[0], MusicImportTrack(title: "Song, With Comma", artist: "Artist A", album: "Album \"One\"", duration: 215))
        XCTAssertEqual(collections[0].tracks[1].duration ?? 0, 180.5, accuracy: 0.001)

        let tuneMyMusic = "Track name;Artist name;Album;Playlist name;Type\r\nA;X;;Road trip;Playlist\r\nB;Y feat. Z;;Road trip;Playlist\r\nC;W;;Chill;Playlist\r\n"
        let groups = MusicImportCSV.parse(tuneMyMusic)
        XCTAssertEqual(groups.map(\.name), ["Road trip", "Chill"])
        XCTAssertEqual(groups[0].tracks.map(\.artist), ["X", "Y"])
        XCTAssertTrue(MusicImportCSV.parse("foo,bar\n1,2").isEmpty)
    }

    func testSpotifyEmbedParsing() {
        XCTAssertEqual(SpotifyEmbed.playlistID("https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M?si=abc"), "37i9dQZF1DXcBWIGoYBM5M")
        XCTAssertEqual(SpotifyEmbed.playlistID("spotify:playlist:abc123"), "abc123")
        XCTAssertNil(SpotifyEmbed.playlistID("https://example.com/playlist/abc"))
        let html = """
        <html><script id="__NEXT_DATA__" type="application/json">{"props":{"pageProps":{"state":{"data":{"entity":{"name":"Road trip","trackList":[{"title":"First","subtitle":"Artist A, Artist B","duration":200000},{"title":"Second","subtitle":"Solo","duration":181000}]}}}}}}</script></html>
        """
        let collection = SpotifyEmbed.parse(html: html)
        XCTAssertEqual(collection?.name, "Road trip")
        XCTAssertEqual(collection?.tracks.map(\.artist), ["Artist A", "Solo"])
        XCTAssertEqual(collection?.tracks.first?.duration ?? 0, 200, accuracy: 0.001)
        XCTAssertNil(SpotifyEmbed.parse(html: "<html></html>"))
    }

    func testMatcherPrefersSameDuration() {
        func song(_ id: String, _ title: String, _ artist: String, _ duration: TimeInterval) -> MusicItem {
            MusicItem(id: id, kind: .song, title: title, subtitle: artist, artists: [MusicArtistRef(id: "UC1", name: artist)],
                      album: MusicAlbumRef(id: "MPRE1", title: "Album"),
                      thumbnail: URL(string: "https://lh3.googleusercontent.com/x=w120-h120"),
                      duration: duration, explicit: false, playlistId: nil)
        }
        let track = MusicImportTrack(title: "Example", artist: "Artist", duration: 200)
        let results = [song("live", "Example", "Artist", 320), song("studio", "Example", "Artist", 201), song("other", "Example", "Someone", 200)]
        XCTAssertEqual(MusicImportMatcher.best(track, results: results)?.id, "studio")
        XCTAssertNil(MusicImportMatcher.best(track, results: [song("other", "Example", "Someone", 200)]))
        let remaster = MusicImportTrack(title: "Example - 2011 Remaster", artist: "Artist", duration: 201)
        XCTAssertEqual(MusicImportMatcher.best(remaster, results: results)?.id, "studio")
    }

    func testGenreShelvesAreBuiltInAndOffByDefault() {
        let genres = MusicShelfStore.defaults.filter { $0.genreID != nil }
        XCTAssertEqual(genres.count, MusicGenre.all.count)
        XCTAssertTrue(genres.allSatisfy { !$0.enabled && !$0.isCustom })
        XCTAssertEqual(genres.first?.id, "genre.electronic")
        // A list saved before genres existed gets them appended, still off.
        let old = MusicShelfStore.encode([.builtIn(.likes), .builtIn(.moods)])
        let decoded = MusicShelfStore.decode(old)
        XCTAssertEqual(Array(decoded.prefix(2).map(\.id)), ["likes", "moods"])
        XCTAssertFalse(decoded.first { $0.id == "genre.jazz" }?.enabled ?? true)
        var enabled = decoded
        if let index = enabled.firstIndex(where: { $0.id == "genre.jazz" }) { enabled[index].enabled = true }
        XCTAssertTrue(MusicShelfStore.decode(MusicShelfStore.encode(enabled)).first { $0.id == "genre.jazz" }?.enabled ?? false)
    }
}
