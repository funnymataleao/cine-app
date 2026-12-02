import XCTest
@testable import CineShowcase

final class LyricsTests: XCTestCase {
    func testLRCMultipleTimestampsPausesAndOffset() {
        let raw = "[ar:Example]\n[offset:+250]\n[00:01.20]First\n[00:03.5][00:05.001]Second\n[00:07.00]\n[01:02]End"
        let lines = LRCParser.parse(raw)
        XCTAssertEqual(lines.map(\.text), ["First", "Second", "Second", "", "End"])
        for (line, expected) in zip(lines, [1.45, 3.75, 5.251, 7.25, 62.25]) {
            XCTAssertEqual(line.time, expected, accuracy: 0.0001)
        }
        XCTAssertEqual(LRCParser.activeIndex(lines, at: 0), -1)
        XCTAssertEqual(LRCParser.activeIndex(lines, at: 3.75), 1)
        XCTAssertEqual(LRCParser.activeIndex(lines, at: 100), 4)
    }

    func testNegativeOffsetAndOrdering() {
        let lines = LRCParser.parse("[00:05.00]Later\n[00:00.20]Earlier\n[offset:-500]")
        XCTAssertEqual(lines.map(\.time), [0, 4.5])
        XCTAssertEqual(lines.map(\.text), ["Earlier", "Later"])
        XCTAssertTrue(LRCParser.parse("[ar:Metadata only]").isEmpty)
    }

    func testDurationMatchingRejectsOtherRecording() {
        func record(_ artist: String, _ title: String, _ duration: Double, _ album: String = "Record") -> LRCLIBRecord {
            LRCLIBRecord(trackName: title, artistName: artist, albumName: album, duration: duration,
                         instrumental: false, plainLyrics: "Original test phrase", syncedLyrics: nil)
        }
        let records = [record("Other", "Example", 180), record("Artist", "Wrong", 180),
                       record("Artist", "Example", 184), record("Artist", "Example", 177),
                       record("Artist", "Example", 181, "Other"), record("Artist", "Example", 181)]
        let match = LyricsMatch.best(records, artist: "Artist", title: "Example (feat. Guest)", album: "Record", duration: 180)
        XCTAssertEqual(match?.duration, 181)
        XCTAssertEqual(match?.albumName, "Record")
        XCTAssertNil(LyricsMatch.best([records[2]], artist: "Artist", title: "Example", album: nil, duration: 180))
        XCTAssertEqual(LyricsMatch.best([records[3]], artist: "Artist", title: "Example", album: nil, duration: 180)?.duration, 177)
    }

    func testModesAndWordWeights() {
        let plain = LRCLIBRecord(trackName: nil, artistName: nil, albumName: nil, duration: nil, instrumental: false,
                                plainLyrics: "Original sample", syncedLyrics: nil)
        XCTAssertEqual(plain.lyrics, .plain("Original sample"))
        let instrumental = LRCLIBRecord(trackName: nil, artistName: nil, albumName: nil, duration: nil, instrumental: true,
                                       plainLyrics: "Ignored", syncedLyrics: "[00:01]Ignored")
        XCTAssertEqual(instrumental.lyrics, .unavailable)
        let timeline = LyricsTimeline(lines: LRCParser.parse("[00:01]A longer\n[00:08]\n[00:12]End"))
        XCTAssertEqual(timeline.position(at: 1, duration: 15).word, 0)
        XCTAssertEqual(timeline.position(at: 2.1, duration: 15).word, 1)
        XCTAssertEqual(timeline.position(at: 10, duration: 15).pauseStep, 6)
    }
    func testYouTubeLyricsTabAndSource() {
        let next: MusicObject = ["tabs": [
            ["tabRenderer": ["endpoint": ["browseEndpoint": ["browseId": "MPRadio"]]]],
            ["tabRenderer": ["title": "Lyrics", "endpoint": ["browseEndpoint": ["browseId": "MPLYtFixture"]]]]
        ]]
        XCTAssertEqual(YouTubeLyricsParser.browseID(next), "MPLYtFixture")
        XCTAssertNil(YouTubeLyricsParser.browseID(["tabs": []]))
        let root: MusicObject = ["musicDescriptionShelfRenderer": [
            "description": ["runs": [["text": "Original fixture phrase"], ["text": "\nAnother fixture phrase"]]],
            "footer": ["runs": [["text": "Source: Example provider"]]]
        ]]
        XCTAssertEqual(YouTubeLyricsParser.parse(root), .youtube("Original fixture phrase\nAnother fixture phrase", source: "Example provider"))
        XCTAssertEqual(YouTubeLyricsParser.parse(["musicDescriptionShelfRenderer": ["description": ["runs": []]]]), .unavailable)
    }

    func testProviderPriorityAndWordProgress() {
        let synced = TrackLyrics.synced([LyricLine(time: 1, text: "A longer")])
        let plain = TrackLyrics.plain("Original fixture phrase")
        let youtube = TrackLyrics.youtube("Another fixture phrase", source: "Example")
        XCTAssertEqual(LyricsSourcePriority.choose(lrc: synced, youtube: youtube), synced)
        XCTAssertEqual(LyricsSourcePriority.choose(lrc: plain, youtube: youtube), youtube)
        XCTAssertEqual(LyricsSourcePriority.choose(lrc: plain, youtube: .unavailable), plain)
        XCTAssertEqual(LyricsSourcePriority.choose(lrc: .unavailable, youtube: .unavailable), .unavailable)
        let timeline = LyricsTimeline(lines: LRCParser.parse("[00:01]A longer\n[00:08]End"))
        // "A longer" (7 characters) is sung over 1.2 s, not over the 7 s gap.
        XCTAssertEqual(timeline.position(at: 1.06, duration: 10).word, 0)
        XCTAssertEqual(timeline.position(at: 1.06, duration: 10).wordProgress, 0.35, accuracy: 0.001)
        XCTAssertEqual(timeline.position(at: 5, duration: 10).word, 1)
        XCTAssertEqual(timeline.position(at: 5, duration: 10).wordProgress, 1, accuracy: 0.0001)
    }

    func testEnhancedWordTimes() {
        let lines = LRCParser.parse("[00:10.00]<00:10.00>Hello <00:10.50>bright <00:11.20>world\n[00:14.00]Plain line")
        XCTAssertEqual(lines[0].text, "Hello bright world")
        for (value, expected) in zip(lines[0].wordTimes ?? [], [10, 10.5, 11.2]) { XCTAssertEqual(value, expected, accuracy: 0.001) }
        XCTAssertEqual(lines[0].wordTimes?.count, 3)
        XCTAssertNil(lines[1].wordTimes)
        let timeline = LyricsTimeline(lines: lines)
        XCTAssertTrue(timeline.isWordTimed(0))
        XCTAssertFalse(timeline.isWordTimed(1))
        XCTAssertEqual(timeline.position(at: 10.25, duration: 20).word, 0)
        XCTAssertEqual(timeline.position(at: 10.25, duration: 20).wordProgress, 0.5, accuracy: 0.001)
        XCTAssertEqual(timeline.position(at: 10.6, duration: 20).word, 1)
    }

    func testLooserNameMatchingAndEstimatedTimeline() {
        func record(_ artist: String, _ title: String) -> LRCLIBRecord {
            LRCLIBRecord(trackName: title, artistName: artist, albumName: nil, duration: 200,
                         instrumental: false, plainLyrics: nil, syncedLyrics: "[00:01]Line")
        }
        XCTAssertNotNil(LyricsMatch.best([record("Artist & Guest", "Example")], artist: "Artist", title: "Example", album: nil, duration: 200))
        XCTAssertNotNil(LyricsMatch.best([record("Artist", "Example")], artist: "Artist", title: "Example (2011 Remaster)", album: nil, duration: 200))
        XCTAssertNotNil(LyricsMatch.best([record("Artist", "Example - Radio Edit")], artist: "Artist", title: "Example", album: nil, duration: 200))
        XCTAssertNil(LyricsMatch.best([record("Artistic", "Example")], artist: "Artist", title: "Example", album: nil, duration: 200))
        let estimated = LyricsTimeline.estimated("First line\n\nSecond line\nThird", duration: 100)
        XCTAssertEqual(estimated.lines.map(\.text), ["First line", "Second line", "Third"])
        XCTAssertEqual(estimated.lines[0].time, 7, accuracy: 0.001)
        XCTAssertTrue(estimated.lines[1].time > estimated.lines[0].time && estimated.lines[2].time < 93)
    }
}
