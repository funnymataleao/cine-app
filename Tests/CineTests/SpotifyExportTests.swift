import XCTest
import Compression
@testable import CineShowcase

final class SpotifyExportTests: XCTestCase {
    private let playlists = #"{"playlists":[{"name":"Road trip","lastModifiedDate":"2024-01-01","items":[{"track":{"trackName":"Song A","artistName":"Artist One, Guest","albumName":"Album","trackUri":"spotify:track:1"},"episode":null},{"track":null,"episode":{"episodeName":"Pod"}},{"track":{"trackName":"Song B","artistName":"Artist Two","albumName":"","trackUri":"spotify:track:2"}}]},{"name":"Empty","items":[]}]}"#
    private let library = #"{"tracks":[{"artist":"Artist Three","album":"X","track":"Liked one","uri":"spotify:track:3"}],"albums":[],"shows":[]}"#

    func testParsesZipWithStoredAndDeflatedEntries() throws {
        let zip = Self.zip([
            ("Spotify Account Data/Playlist1.json", Data(playlists.utf8), true),
            ("Spotify Account Data/YourLibrary.json", Data(library.utf8), false),
            ("Spotify Account Data/StreamingHistory_music_0.json", Data("[]".utf8), true),
            ("__MACOSX/Spotify Account Data/._Playlist1.json", Data([0, 1, 2]), false)
        ])
        let collections = try SpotifyExport.collections(from: zip)
        XCTAssertEqual(collections.count, 2)
        XCTAssertNil(collections[0].name)
        XCTAssertEqual(collections[0].tracks, [MusicImportTrack(title: "Liked one", artist: "Artist Three", album: "X")])
        XCTAssertEqual(collections[1].name, "Road trip")
        XCTAssertEqual(collections[1].tracks.map(\.title), ["Song A", "Song B"])
        XCTAssertEqual(collections[1].tracks.first?.artist, "Artist One")
    }

    func testSingleJSONAndRejectsOtherFiles() throws {
        XCTAssertEqual(try SpotifyExport.collections(from: Data(playlists.utf8)).first?.name, "Road trip")
        XCTAssertThrowsError(try SpotifyExport.collections(from: Data("{}".utf8)))
    }

    func testCompressedLibraryRoundTripAndLegacyJSON() throws {
        var library = MusicLocalLibrary()
        library.playlists = [MusicLocalPlaylist(name: "P", tracks: [])]
        let packed = library.data
        XCTAssertNotEqual(packed.first, UInt8(ascii: "{"))
        XCTAssertEqual(MusicLocalLibrary(data: packed).playlists.first?.name, "P")
        let legacy = try JSONEncoder().encode(library)
        XCTAssertEqual(MusicLocalLibrary(data: legacy).playlists.first?.name, "P")
    }

    /// Builds a zip in memory (method 0 or raw deflate).
    static func zip(_ files: [(String, Data, Bool)]) -> Data {
        var out = Data(), central = Data()
        func le16(_ v: Int) -> Data { Data([UInt8(v & 0xFF), UInt8(v >> 8 & 0xFF)]) }
        func le32(_ v: Int) -> Data { le16(v & 0xFFFF) + le16(v >> 16 & 0xFFFF) }
        for (name, content, deflate) in files {
            var payload = content
            if deflate {
                var buffer = [UInt8](repeating: 0, count: content.count + 1024)
                let written = content.withUnsafeBytes { source in
                    compression_encode_buffer(&buffer, buffer.count, source.bindMemory(to: UInt8.self).baseAddress!, content.count, nil, COMPRESSION_ZLIB)
                }
                payload = Data(buffer.prefix(written))
            }
            let nameData = Data(name.utf8), offset = out.count, method = deflate ? 8 : 0
            out += le32(0x04034B50) + le16(20) + le16(0) + le16(method) + le32(0) + le32(0)
            out += le32(payload.count) + le32(content.count) + le16(nameData.count) + le16(0) + nameData + payload
            central += le32(0x02014B50) + le16(20) + le16(20) + le16(0) + le16(method) + le32(0) + le32(0)
            central += le32(payload.count) + le32(content.count) + le16(nameData.count) + le16(0) + le16(0)
            central += le16(0) + le16(0) + le32(0) + le32(offset) + nameData
        }
        let start = out.count
        out += central
        out += le32(0x06054B50) + le16(0) + le16(0) + le16(files.count) + le16(files.count) + le32(central.count) + le32(start) + le16(0)
        return out
    }
}
