import XCTest
@testable import CineShowcase

final class MusicLocalLibraryTests: XCTestCase {
    private func song(_ id: String) -> MusicItem {
        MusicItem(id: id, kind: .song, title: id, subtitle: "", artists: [], album: nil, thumbnail: nil, duration: 200, explicit: false, playlistId: nil)
    }

    func testHiddenItemsPersistAndFilterAlbumTracks() {
        let album = MusicItem(id: "album", kind: .album, title: "Album", subtitle: "", artists: [], album: nil, thumbnail: nil, duration: nil, explicit: false, playlistId: nil)
        let track = MusicItem(id: "track", kind: .song, title: "Track", subtitle: "", artists: [], album: .init(id: album.id, title: album.title), thumbnail: nil, duration: 180, explicit: false, playlistId: nil)
        var library = MusicLocalLibrary()
        library.toggleSaved(album)
        XCTAssertTrue(library.isSaved(album))
        library.hide(album)
        library = MusicLocalLibrary(data: library.data)
        XCTAssertTrue(library.isHidden(album))
        XCTAssertTrue(library.isHidden(track))
        XCTAssertEqual(library.visible([album, track, song("other")]).map(\.id), ["other"])
        XCTAssertFalse(MusicLocalLibrary().isHidden(album))
        XCTAssertTrue(library.isSaved(album), "Hiding must not delete existing favorites")
    }

    func testArtistFavoritePersistsWithoutMixingTracksOrAlbums() {
        let artist = MusicItem(id: "UCtest", kind: .artist, title: "Test artist", subtitle: "", artists: [], album: nil, thumbnail: nil, duration: nil, explicit: false, playlistId: nil)
        var library = MusicLocalLibrary()
        library.toggleSaved(artist)
        library = MusicLocalLibrary(data: library.data)
        XCTAssertTrue(library.isSaved(artist))
        XCTAssertEqual(library.artists, [artist])
        XCTAssertTrue(library.albums.isEmpty)
        XCTAssertTrue(library.favorites.isEmpty)
        library.toggleSaved(artist)
        XCTAssertFalse(library.isSaved(artist))
    }

    func testFavoritesPersistAndToggle() {
        var library = MusicLocalLibrary()
        let item = song("test")
        library.toggleFavorite(item)
        XCTAssertEqual(library.favorites, [item])
        library = MusicLocalLibrary(data: library.data)
        XCTAssertEqual(library.favorites, [item])
        library.toggleFavorite(item)
        XCTAssertTrue(library.favorites.isEmpty)
    }

    func testAddQueueFavoritesIsIdempotent() {
        var library = MusicLocalLibrary()
        library.toggleFavorite(song("a"))
        library.addFavorites([song("a"), song("b"), song("b")])
        XCTAssertEqual(library.favorites.map(\.id), ["b", "a"])
        library.addFavorites([song("a"), song("b")])
        XCTAssertEqual(library.favorites.map(\.id), ["b", "a"])
    }

    func testAlbumFavoriteAndLegacyMigration() throws {
        var library = MusicLocalLibrary(data: Data("{\"favorites\":[],\"playlists\":[]}".utf8))
        let item = MusicItem(id: "album", kind: .album, title: "Album", subtitle: "", artists: [], album: nil, thumbnail: nil, duration: nil, explicit: false, playlistId: nil)
        library.toggleAlbum(item)
        library = MusicLocalLibrary(data: library.data)
        XCTAssertEqual(library.albums, [item])
        library.toggleAlbum(item)
        XCTAssertTrue(library.albums.isEmpty)
    }

    func testPlaylistNameAndDeduplication() throws {
        var library = MusicLocalLibrary()
        XCTAssertNil(library.createPlaylist(" "))
        let id = try XCTUnwrap(library.createPlaylist("  Test  ", track: song("a")))
        library.add(song("a"), to: id)
        library.add(song("b"), to: id)
        library = MusicLocalLibrary(data: library.data)
        XCTAssertEqual(library.playlists.first?.name, "Test")
        XCTAssertEqual(library.playlists.first?.tracks.map(\.id), ["a", "b"])
    }
}
