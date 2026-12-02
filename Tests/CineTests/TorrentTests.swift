import XCTest
@testable import CineShowcase

final class TorrentTests: XCTestCase {
    func testAvailabilityExactAndFallbacks() {
        func verdict(_ names: [String], complete: Bool = true) -> Playability {
            let selected = TorrentPreferences.filter(names.map(ReleaseInfo.init), info: { $0 }, seeders: { _ in 10 },
                languages: [.ru], qualities: [.hd1080, .uhd2160])
            return Playability.decide(configured: true, exactMatch: !TorrentPreferences.strictSelection(selected).isEmpty,
                                      complete: complete)
        }
        XCTAssertEqual(verdict(["Movie 2024 RUS 1080p"]), .playable(via: "prowlarr"))
        XCTAssertEqual(verdict(["Movie 2024 1080p"]), .unplayable)
        XCTAssertEqual(verdict(["Movie 2024 RUS 720p"]), .unplayable)
        XCTAssertEqual(verdict([]), .unplayable)
        XCTAssertEqual(verdict([], complete: false), .unknown)
        XCTAssertEqual(verdict(["Movie 2024 1080p"], complete: false), .unknown)
        XCTAssertEqual(verdict(["Movie 2024 RUS 1080p"], complete: false), .playable(via: "prowlarr"))
        XCTAssertEqual(Playability.decide(configured: false, exactMatch: false, complete: true), .unknown)
    }

    func testRussianRelease() {
        let i = ReleaseInfo("Дюна: Часть вторая / Dune: Part Two (2024) WEB-DL 1080p | D, P, A | Лицензия")
        XCTAssertEqual(i.resolution, .hd1080)
        XCTAssertEqual(i.source, "WEB-DL")
        XCTAssertTrue(i.languages.contains("ru"))
        XCTAssertTrue(i.dubbed)
        XCTAssertFalse(i.camRip)
    }
    func testFrenchRelease() {
        let i = ReleaseInfo("Dune.Part.Two.2024.MULTi.VFF.2160p.HDR.DV.WEB-DL.H265-GROUP")
        XCTAssertEqual(i.resolution, .uhd2160)
        XCTAssertTrue(i.hdr)
        XCTAssertTrue(i.dolbyVision)
        XCTAssertTrue(i.hevc)
        XCTAssertTrue(i.languages.contains("fr"))
        XCTAssertTrue(i.languages.contains("multi"))
    }
    func testEnglishRemux() {
        let i = ReleaseInfo("Oppenheimer 2023 1080p BluRay REMUX AVC DTS-HD MA 5.1-FGT")
        XCTAssertTrue(i.remux)
        XCTAssertEqual(i.container, "mkv")
        XCTAssertEqual(i.playerCompatible, false)
        XCTAssertTrue(i.languages.contains("en"))
    }
    func testCam() {
        XCTAssertTrue(ReleaseInfo("Some.Movie.2024.HDCAM.x264").camRip)
        XCTAssertTrue(ReleaseInfo("Фильм (2024) CAMRip").camRip)
        XCTAssertTrue(ReleaseInfo("Фильм / Movie (2024) TS 720p | Экранка").camRip)
        XCTAssertFalse(ReleaseInfo("Movie.2024.1080p.WEB-DL.DDP5.1.H.264").camRip)
    }
    func testEpisodes() {
        let e = ReleaseInfo("The.Bear.S03E04.1080p.WEB.h264")
        XCTAssertEqual(e.season, 3)
        XCTAssertEqual(e.episode, 4)
        let s = ReleaseInfo("Медведь / The Bear / Сезон: 3 / Серии: 1-10 из 10 (2024) WEB-DL 1080p")
        XCTAssertEqual(s.season, 3)
        XCTAssertTrue(s.wholeSeason)
    }
    func testYears() {
        XCTAssertTrue(ReleaseInfo.years(in: "Blade Runner 2049 (2017) 2160p").contains(2017))
        XCTAssertEqual(ReleaseInfo.years(in: "Movie.2024.1080p"), [2024])
    }
    func testRankingPrefersProfileLanguage() {
        let ru = ReleaseInfo("Фильм / Movie (2024) WEB-DL 720p | Дубляж")
        let en = ReleaseInfo("Movie.2024.2160p.WEB-DL")
        let sorted = ReleaseRanking.sorted([en, ru], info: { $0 }, seeders: { _ in 10 }, language: .ru)
        XCTAssertEqual(sorted.first, ru)
        let sortedEN = ReleaseRanking.sorted([ru, en], info: { $0 }, seeders: { _ in 10 }, language: .en)
        XCTAssertEqual(sortedEN.first, en)
    }
    func testRankingSortsBySeedersWithinLanguage() {
        let a = ReleaseInfo("Фильм / Movie (2024) 2160p | Дубляж")
        let b = ReleaseInfo("Фильм / Movie (2024) 2160p HDR | MVO")
        let sorted = ReleaseRanking.sorted([(a, 40), (b, 900)], info: { $0.0 }, seeders: { $0.1 }, language: .ru)
        XCTAssertEqual(sorted.first?.0, b)
    }
    func testPreferencesFilter() {
        let ru4k = ReleaseInfo("Фильм / Movie (2024) 2160p | Дубляж")
        let ru1080 = ReleaseInfo("Фильм / Movie (2024) 1080p | Дубляж")
        let ru720 = ReleaseInfo("Фильм / Movie (2024) 720p | Дубляж")
        let fr4k = ReleaseInfo("Movie.2024.VFF.2160p")
        let en4k = ReleaseInfo("Movie.2024.2160p.WEB-DL")
        let items = [(ru720, 900), (ru1080, 300), (ru4k, 40), (fr4k, 500), (en4k, 700)]
        let r = TorrentPreferences.filter(items, info: { $0.0 }, seeders: { $0.1 }, languages: [.ru], qualities: [.uhd2160, .hd1080])
        XCTAssertEqual(r.0, .none)
        XCTAssertEqual(r.1.map(\.0), [ru1080, ru4k])
        let only4k = TorrentPreferences.filter(items, info: { $0.0 }, seeders: { $0.1 }, languages: [.ru], qualities: [.uhd2160])
        XCTAssertEqual(only4k.1.map(\.0), [ru4k])
        let de = TorrentPreferences.filter(items, info: { $0.0 }, seeders: { $0.1 }, languages: [.de], qualities: [.uhd2160])
        XCTAssertEqual(de.0, .original)
        XCTAssertEqual(de.1.map(\.0), [en4k])
    }
    func testUkrainianIsNotRussian() {
        let uk = ReleaseInfo("Комариний кубок / The Mosquito Bowl (2026) WEB-DL 1080p | UKR | Дубляж")
        XCTAssertTrue(uk.languages.contains("uk"))
        XCTAssertFalse(uk.languages.contains("ru"))
        let ru = ReleaseInfo("Комариный кубок / The Mosquito Bowl (2026) WEB-DL 1080p | Дубляж")
        XCTAssertTrue(ru.languages.contains("ru"))
        XCTAssertFalse(ru.languages.contains("uk"))
        let sorted = ReleaseRanking.sorted([(uk, 2000), (ru, 50)], info: { $0.0 }, seeders: { $0.1 }, language: .ru)
        XCTAssertEqual(sorted.first?.0, ru)
    }
    func testOtherProfileLanguages() {
        XCTAssertTrue(ReleaseInfo("Movie.2024.1080p.WEB-DL.Dual.Audio.Portuguese.Dublado").languages.contains("pt"))
        XCTAssertTrue(ReleaseInfo("Movie.2024.1080p.WEB-DL.Castellano").languages.contains("es"))
        XCTAssertTrue(ReleaseInfo("Movie.2024.German.DL.2160p.WEB").languages.contains("de"))
        XCTAssertTrue(ReleaseInfo("Movie.2024.iTA-ENG.1080p").languages.contains("it"))
        XCTAssertTrue(ReleaseInfo("Movie.2024.PL.Lektor.1080p").languages.contains("pl"))
        XCTAssertTrue(ReleaseInfo("Movie.2024.Turkish.1080p").languages.contains("tr"))
        let pt = ReleaseInfo("Movie.2024.1080p.Dublado.PT-BR")
        let en = ReleaseInfo("Movie.2024.1080p.WEB-DL")
        XCTAssertEqual(ReleaseRanking.sorted([(en, 500), (pt, 20)], info: { $0.0 }, seeders: { $0.1 }, language: .pt).first?.0, pt)
    }
    func testProwlarrDecodeAndFilter() throws {
        let json = """
        [{"guid":"a","title":"Dune Part Two 2024 1080p WEB-DL","size":8000000000,"seeders":120,"indexer":"X","magnetUrl":"magnet:?xt=urn:btih:abc","infoHash":"0123456789abcdef0123456789abcdef01234567","protocol":"torrent"},
         {"guid":"b","title":"Dune Part Two 2024 HDCAM","size":2000000000,"seeders":500,"protocol":"torrent"},
         {"guid":"c","title":"Dune 1984 1080p BluRay","size":9000000000,"seeders":80,"protocol":"torrent"},
         {"guid":"d","title":"Dune Part Two 2024 1080p","size":8000000000,"seeders":0,"protocol":"torrent"},
         {"guid":"e","title":"Dune Part Two 2024 1080p NZB","size":8000000000,"seeders":10,"protocol":"usenet"}]
        """
        let list = try ProwlarrSearch.decode(Data(json.utf8))
        XCTAssertEqual(list.count, 4)
        let title = Title(tmdbID: 693134, kind: .movie, name: "Dune: Part Two", originalName: "Dune: Part Two", overview: "", year: 2024, voteAverage: 8)
        let kept = ProwlarrSearch.filter(list, title: title)
        XCTAssertEqual(kept.map(\.guid), ["a"])
    }
    func testQueries() {
        let title = Title(tmdbID: 1, kind: .movie, name: "Дюна: Часть вторая", originalName: "Dune: Part Two", overview: "", year: 2024, imdbID: "tt15239678", voteAverage: 8)
        let q = ProwlarrSearch.queries(for: title, language: .ru)
        XCTAssertEqual(q.first?.query, "{ImdbId:tt15239678}")
        XCTAssertTrue(q.contains { $0.query == "Dune: Part Two 2024" })
        XCTAssertTrue(q.contains { $0.query == "Дюна: Часть вторая 2024" })
    }
    func testApiDownloadRewrite() {
        let url = ProwlarrSearch.apiDownloadURL("http://host:9696/12/download?apikey=k&link=abc&file=Movie")
        XCTAssertEqual(url?.absoluteString, "http://host:9696/api/v1/indexer/12/download?apikey=k&link=abc&file=Movie")
        XCTAssertNil(ProwlarrSearch.apiDownloadURL("magnet:?xt=urn:btih:abc"))
    }
    func testPickFileAndStreamURL() throws {
        let files = [TorrServerMedia.File(id: 1, path: "Show/Show.S01E02.mkv", length: 900),
                     TorrServerMedia.File(id: 2, path: "Show/Show.S01E01.mkv", length: 800),
                     TorrServerMedia.File(id: 3, path: "Show/sample.txt", length: 10)]
        XCTAssertEqual(TorrServerStream.pickFile(files, kind: .tv, season: 1, episode: 1)?.id, 2)
        XCTAssertEqual(TorrServerStream.pickFile(files, kind: .movie, season: nil, episode: nil)?.id, 1)
        let torr = TorrServerStream(address: "http://host:8091", username: "", password: "")
        let url = try torr.streamURL(hash: "abc", file: files[1])
        XCTAssertEqual(url.absoluteString, "http://host:8091/stream/Show.S01E01.mkv?link=abc&index=2&play")
    }
}
