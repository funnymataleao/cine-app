import XCTest
import UIKit
import SwiftUI
@testable import CineShowcase

final class TitleDetailsTests: XCTestCase {
    func testShelfContentFrameConversion() {
        let frame = CGRect(x: 440, y: 10, width: 260, height: 390)
        XCTAssertEqual(DetailsFrames.globalFrame(frame, offset: 320, origin: CGPoint(x: 90, y: 140)),
                       CGRect(x: 210, y: 150, width: 260, height: 390))
    }

    @MainActor func testMarqueeWidthCacheUsesTextAndFont() {
        let cache = MarqueeWidthCache()
        let small = UIFont.systemFont(ofSize: 21, weight: .medium)
        let large = UIFont.systemFont(ofSize: 25, weight: .semibold)
        let first = cache.width("A long caption", font: small)
        XCTAssertEqual(cache.width("A long caption", font: small), first)
        XCTAssertEqual(cache.count, 1)
        XCTAssertGreaterThan(cache.width("A long caption", font: large), first)
        XCTAssertEqual(cache.count, 2)
    }

    @MainActor func testShelfRenderKeyIgnoresHeaderChanges() {
        let shelf = HomeShelf(id: "test", titleKey: "Test", style: .poster, source: "test")
        let focus = FocusState<HomeFocus?>().projectedValue
        let frames = DetailsFrames()
        let logos = ShelfHeaders()
        let a = ShelfSection(shelf: shelf, items: [], header: ShelfHeaderModel(), focusedKey: nil,
                             locked: false, isFirstShelf: false, language: .en, fixtures: true,
                             allowsPreview: false, hiddenForDetails: false, focus: focus,
                             detailFrames: frames, logos: logos, select: { _ in }, seeAll: {})
        let b = ShelfSection(shelf: shelf, items: [], header: ShelfHeaderModel(title: Title(tmdbID: 1, kind: .movie, name: "Header", overview: "", voteAverage: 0)), focusedKey: nil,
                             locked: false, isFirstShelf: false, language: .en, fixtures: true,
                             allowsPreview: false, hiddenForDetails: false, focus: focus,
                             detailFrames: frames, logos: logos, select: { _ in }, seeAll: {})
        XCTAssertEqual(a, b)
    }

    private func fixture<T: Decodable>(_ name: String, as type: T.Type) throws -> T {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: name, withExtension: "json", subdirectory: "Fixtures"))
        return try JSONDecoder().decode(type, from: Data(contentsOf: url))
    }
    func testGridReturnOffsetDoesNotCenterVisibleRows() {
        let viewport = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        XCTAssertEqual(DetailsGridRow.nearestOffset(current: 440, frame: CGRect(x: 80, y: 300, width: 260, height: 390), viewport: viewport), 440)
        XCTAssertEqual(DetailsGridRow.nearestOffset(current: 440, frame: CGRect(x: 80, y: 900, width: 260, height: 390), viewport: viewport), 650)
        XCTAssertEqual(DetailsGridRow.nearestOffset(current: 440, frame: CGRect(x: 80, y: -100, width: 260, height: 390), viewport: viewport), 340)
        XCTAssertEqual(DetailsGridRow.nearestOffset(current: 20, frame: CGRect(x: 80, y: -100, width: 260, height: 390), viewport: viewport), 0)
    }

    func testGridTransitionKeepsOnlySelectedRow() {
        XCTAssertEqual(DetailsGridRow.indices(selectedIndex: 0, count: 20, columns: 6), 0..<6)
        XCTAssertEqual(DetailsGridRow.indices(selectedIndex: 5, count: 20, columns: 6), 0..<6)
        XCTAssertEqual(DetailsGridRow.indices(selectedIndex: 6, count: 20, columns: 6), 6..<12)
        XCTAssertEqual(DetailsGridRow.indices(selectedIndex: 19, count: 20, columns: 6), 18..<20)
        XCTAssertEqual(DetailsGridRow.indices(selectedIndex: 4, count: 20, columns: 3), 3..<6)
        XCTAssertEqual(DetailsGridRow.indices(selectedIndex: 6, count: 20, columns: 3), 6..<9)
        XCTAssertEqual(DetailsGridRow.indices(selectedIndex: 20, count: 20, columns: 6), 0..<0)
        XCTAssertEqual(DetailsGridRow.indices(selectedIndex: 1, count: 20, columns: 0), 0..<0)
    }

    func testMovieDetailsAndSimilarFallback() throws {
        let record = try fixture("c5-movie", as: TMDBFullRecord.self)
        let title = try XCTUnwrap(record.record.asTitle(kind: .movie, language: .en))
        let details = record.details(for: title, language: .en)
        XCTAssertEqual(details.cast.count, 10)
        XCTAssertEqual(details.crew.first?.role, "Director")
        XCTAssertEqual(details.videos.count, 3)
        XCTAssertGreaterThanOrEqual(details.related.count, 6)
        XCTAssertEqual(Set(details.related.map(\.id)).count, details.related.count)
        XCTAssertEqual(details.countries, ["Portugal"])
        XCTAssertEqual(details.spokenLanguages, ["English"])
        XCTAssertEqual(details.title.certification, "PG-13")
    }
    func testSeriesDetailsAndSeason() throws {
        let record = try fixture("c5-tv", as: TMDBFullRecord.self)
        let title = try XCTUnwrap(record.record.asTitle(kind: .tv, language: .en))
        let details = record.details(for: title, language: .en)
        XCTAssertEqual(details.seasons.map(\.number), [1,2])
        XCTAssertEqual(details.episodesCount, 12)
        XCTAssertEqual(details.title.certification, "TV-14")
        let episodes = try fixture("c5-season-2", as: TMDBSeasonRecord.self).episodes.map(\.domain)
        XCTAssertEqual(episodes.count, 6)
        XCTAssertEqual(episodes.first?.name, "Season 2, Episode 1")
        XCTAssertEqual(episodes.first?.runtime, 52)
    }
    @MainActor func testFixtureStoreCachesTitleAndSeason() async throws {
        let title = try XCTUnwrap(HomeFixtures.titles(language: .en).first)
        let store = TitleDetailsStore(language: .en, fixtures: true)
        await store.load(title)
        await store.load(title)
        XCTAssertEqual(store.loadCount, 1)
        XCTAssertEqual(store.details[title.id]?.videos.count, 3)
        XCTAssertTrue(store.details[title.id]?.videos.allSatisfy { $0.url?.isFileURL == true } == true)
    }
    func testPagerBoundsAndPagination() {
        XCTAssertNil(DetailsPagerPosition.next(from: 0, step: -1, count: 10))
        XCTAssertNil(DetailsPagerPosition.next(from: 9, step: 1, count: 10))
        XCTAssertEqual(DetailsPagerPosition.next(from: 0, step: 1, count: 10), 1)
        XCTAssertEqual(DetailsPagerPosition.next(from: 9, step: -1, count: 10), 8)
        XCTAssertFalse(DetailsPagerPosition.shouldLoadMore(index: 6, count: 10))
        XCTAssertTrue(DetailsPagerPosition.shouldLoadMore(index: 7, count: 10))
    }
    func testLandscapeTrailersRejectVerticalAndSquare() {
        XCTAssertTrue(TrailerResolver.landscapeManifest("#EXT-X-STREAM-INF:RESOLUTION=1920x1080"))
        XCTAssertFalse(TrailerResolver.landscapeManifest("#EXT-X-STREAM-INF:RESOLUTION=1080x1920"))
        XCTAssertFalse(TrailerResolver.landscapeManifest("#EXT-X-STREAM-INF:RESOLUTION=1080x1080"))
    }
    func testMaximumQualityOnly() {
        let base = URL(string: "https://example.com/master.m3u8")!
        let master = ["#EXTM3U", "#EXT-X-STREAM-INF:BANDWIDTH=200000,RESOLUTION=426x240", "low.m3u8", "#EXT-X-STREAM-INF:BANDWIDTH=2000000,RESOLUTION=1280x720", "hd.m3u8", "#EXT-X-STREAM-INF:BANDWIDTH=4000000,RESOLUTION=1920x1080", "full.m3u8"].joined(separator: "\n")
        let result = HLSQualityFilter.filter(master, base: base, maximumQuality: true)
        XCTAssertTrue(result?.contains("1920x1080") == true)
        XCTAssertFalse(result?.contains("1280x720") == true)
        XCTAssertFalse(result?.contains("426x240") == true)
        XCTAssertFalse(TrailerResolver.landscapeManifest("#EXT-X-STREAM-INF:RESOLUTION=426x240"))
    }
    func testAdaptiveHDKeepsAlternativeVariants() {
        let base = URL(string: "https://example.com/master.m3u8")!
        let master = ["#EXTM3U", "#EXT-X-STREAM-INF:BANDWIDTH=200000,RESOLUTION=426x240", "low.m3u8", "#EXT-X-STREAM-INF:BANDWIDTH=2000000,RESOLUTION=1280x720", "hd.m3u8", "#EXT-X-STREAM-INF:BANDWIDTH=4000000,RESOLUTION=1920x1080", "full.m3u8"].joined(separator: "\n")
        let result = HLSQualityFilter.filter(master, base: base)
        XCTAssertTrue(result?.contains("1920x1080") == true)
        XCTAssertTrue(result?.contains("1280x720") == true)
        XCTAssertFalse(result?.contains("426x240") == true)
    }
}
