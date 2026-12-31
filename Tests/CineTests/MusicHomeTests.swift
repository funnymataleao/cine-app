import XCTest
@testable import CineShowcase

final class MusicHomeTests: XCTestCase {
    private func fixture(_ name: String) throws -> Any {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: name, withExtension: "json", subdirectory: "Fixtures/music-home"))
        return try JSONSerialization.jsonObject(with: Data(contentsOf: url))
    }

    // MARK: YouTube Music home

    func testChipsKeepTitleParamsAndSelection() throws {
        let chips = MusicHomeParser.chips(try fixture("home"))
        XCTAssertEqual(chips.map(\.title), ["Relax", "Workout"])
        XCTAssertEqual(chips.map(\.params), ["P_RELAX", "P_WORKOUT"])
        XCTAssertEqual(chips.map(\.selected), [false, true])
    }

    func testCarouselCardsDropVideosPodcastsAndCoverless() throws {
        let page = MusicHomeParser.page(try fixture("home"))
        XCTAssertEqual(page.continuation, "HOME_CONT_1")
        // YouTube's order, the video-only shelf is gone.
        XCTAssertEqual(page.shelves.map(\.title), ["Similar to Artist A", "Quick picks", "Fresh songs"])
        let cards = page.shelves[0]
        XCTAssertEqual(cards.layout, .cards)
        XCTAssertEqual(cards.source, .youtube)
        XCTAssertEqual(cards.strapline, "Listen again")
        XCTAssertEqual(cards.avatar?.absoluteString, "https://yt3.ggpht.com/avatarA=s88")
        XCTAssertEqual(cards.items.map(\.title), ["Album One", "Morning Mix", "Album Three"])
        XCTAssertEqual(cards.items.map(\.kind), [.album, .playlist, .album])
        XCTAssertTrue(cards.items.allSatisfy { $0.thumbnail != nil })
        XCTAssertFalse(cards.hiddenByDefault)
        XCTAssertEqual(cards.key, "youtube:cards:similartoartista")
    }

    func testListItemSongsKeepRowsAndQuickPicksIsHiddenByDefault() throws {
        let page = MusicHomeParser.page(try fixture("home"))
        let quick = page.shelves[1]
        XCTAssertEqual(quick.layout, .songs)
        XCTAssertEqual(quick.rows, 4)
        XCTAssertEqual(quick.items.count, 7)
        XCTAssertTrue(quick.items.allSatisfy { $0.kind == .song })
        XCTAssertEqual(quick.items.first?.id, "song0000001")
        XCTAssertTrue(quick.hiddenByDefault)
        let fresh = page.shelves[2]
        XCTAssertEqual(fresh.rows, 2)
        XCTAssertEqual(fresh.items.count, 3)
        XCTAssertFalse(fresh.hiddenByDefault)
    }

    func testShelfKeysAreStableAndUnique() {
        XCTAssertEqual(MusicHomeParser.key(title: "Быстрый выбор!", layout: .songs, source: .youtube), "youtube:songs:быстрыивыбор")
        let shelf = MusicHomeShelf(key: "youtube:cards:x", title: "X", strapline: nil, avatar: nil, layout: .cards, rows: 4,
                                   items: [], source: .youtube, hiddenByDefault: false)
        XCTAssertEqual(MusicHomeParser.uniqueKeys([shelf, shelf, shelf]).map(\.key),
                       ["youtube:cards:x", "youtube:cards:x#2", "youtube:cards:x#3"])
        XCTAssertEqual(MusicHomeParser.renumbered(MusicHomeParser.uniqueKeys([shelf, shelf]) + [shelf]).map(\.key),
                       ["youtube:cards:x", "youtube:cards:x#2", "youtube:cards:x#3"])
    }

    // MARK: FEtopics_music (TVHTML5)

    func testTopicsShelvesTilesAndPageContinuation() throws {
        let result = MusicHomeParser.topics(try fixture("topics"))
        XCTAssertEqual(result.continuation, "TOPICS_PAGE_2")
        XCTAssertEqual(result.shelves.map(\.title), ["Послушать ещё раз", "Недавно прослушанные", ""])
        XCTAssertTrue(result.shelves.allSatisfy { $0.source == .personal })

        let again = result.shelves[0]
        XCTAssertEqual(again.layout, .cards)
        XCTAssertEqual(again.items.map(\.id), ["tvsong00001", "PLlisten0001"])
        // A music video tile plays as a song; a playlist tile stays a playlist.
        XCTAssertEqual(again.items.map(\.kind), [.song, .playlist])
        XCTAssertEqual(again.items[0].musicVideoType, "MUSIC_VIDEO_TYPE_OMV")

        let recent = result.shelves[1]
        XCTAssertEqual(recent.layout, .songs)
        XCTAssertEqual(recent.items.count, 2)

        let mine = result.shelves[2]
        XCTAssertEqual(mine.key, "personal:cards:playlists")
        XCTAssertEqual(mine.items.first?.kind, .playlist)
    }

    // MARK: Layout

    private func ref(_ key: String, _ source: MusicHomeShelfSource = .youtube, visible: Bool = true) -> MusicHomeShelfRef {
        MusicHomeShelfRef(key: key, source: source, defaultVisible: visible)
    }

    private var youtube: [MusicHomeShelfRef] {
        [ref("p1", .personal), ref("y1"), ref("quick", visible: false), ref("y3")]
    }
    private var cine: [MusicHomeShelfRef] { [ref("cine:a", .cine, visible: false), ref("cine:b", .cine, visible: false)] }

    func testYouTubeModeKeepsYouTubeOrderAndPlacesCineAfterPersonal() {
        var layout = MusicHomeLayout()
        layout.visibility["cine:a"] = true
        XCTAssertEqual(layout.visibleKeys(youtube: youtube, cine: cine), ["p1", "cine:a", "y1", "y3"])
        layout.anchors["cine:a"] = "y1"
        XCTAssertEqual(layout.visibleKeys(youtube: youtube, cine: cine), ["p1", "y1", "cine:a", "y3"])
        layout.visibility["quick"] = true
        layout.visibility["y1"] = false
        XCTAssertEqual(layout.visibleKeys(youtube: youtube, cine: cine), ["p1", "cine:a", "quick", "y3"])
    }

    func testCustomModeInsertsNewYouTubeShelfAfterItsYouTubeNeighbour() {
        var layout = MusicHomeLayout()
        layout.mode = .custom
        layout.order = ["y3", "cine:a", "y1", "p1"]
        layout.visibility["cine:a"] = true
        for key in ["p1", "y1", "quick", "y3"] { layout.known[key] = .init(title: key, source: .youtube) }
        let fresh = youtube + [ref("y4")]
        XCTAssertEqual(layout.visibleKeys(youtube: fresh, cine: cine), ["y3", "y4", "cine:a", "y1", "p1"])
        layout.autoNewShelves = false
        XCTAssertEqual(layout.visibleKeys(youtube: fresh, cine: cine), ["y3", "cine:a", "y1", "p1"])
    }

    func testRememberFreezesNewShelvesWhenAutomaticShelvesAreOff() {
        func shelf(_ key: String) -> MusicHomeShelf {
            MusicHomeShelf(key: key, title: key.uppercased(), strapline: nil, avatar: nil, layout: .cards, rows: 4,
                           items: [], source: .youtube, hiddenByDefault: false)
        }
        var layout = MusicHomeLayout()
        layout.remember([shelf("y1"), shelf("y2")], cine: cine)
        XCTAssertEqual(layout.youtubeOrder, ["y1", "y2"])
        XCTAssertEqual(layout.known["y2"]?.title, "Y2")
        layout.autoNewShelves = false
        layout.remember([shelf("y1"), shelf("new"), shelf("y2")], cine: cine)
        XCTAssertEqual(layout.visibility["new"], false)
        XCTAssertEqual(layout.youtubeOrder, ["y1", "new", "y2"])
        // Switching new shelves back on does not resurrect one already decided.
        layout.autoNewShelves = true
        XCTAssertFalse(layout.isVisible(ref("new")))
    }

    func testMergeOrderKeepsMissingShelvesNearTheirNeighbour() {
        XCTAssertEqual(MusicHomeLayout.mergeOrder(old: ["a", "b", "c", "d"], new: ["a", "c", "e"]), ["a", "b", "c", "d", "e"])
        XCTAssertEqual(MusicHomeLayout.mergeOrder(old: ["x", "a"], new: ["a"]), ["x", "a"])
    }

    func testMovingSwitchesToCustomAndResetRestoresYouTube() {
        var layout = MusicHomeLayout()
        layout.visibility["cine:a"] = true
        let entries = layout.arrange(youtube: youtube, cine: cine)
        XCTAssertEqual(entries.map(\.key), ["p1", "cine:a", "cine:b", "y1", "quick", "y3"])
        XCTAssertTrue(layout.move("cine:a", by: 1, in: entries))
        XCTAssertEqual(layout.mode, .custom)
        XCTAssertEqual(layout.order, ["p1", "cine:b", "cine:a", "y1", "quick", "y3"])
        XCTAssertFalse(layout.move("p1", by: -1, in: layout.arrange(youtube: youtube, cine: cine)))
        layout.resetToYouTube()
        XCTAssertEqual(layout.mode, .youtube)
        XCTAssertTrue(layout.order.isEmpty)
        XCTAssertEqual(layout.visibleKeys(youtube: youtube, cine: cine), ["p1", "y1", "y3"])
    }

    func testSeededLayoutHasNoCineExtrasOn() {
        let config = [MusicShelfConfig.builtIn(.recent), .builtIn(.charts), .builtIn(.forgotten, enabled: false),
                      .builtIn(.moods), .builtIn(.artists)]
        let layout = MusicHomeLayoutStore.seeded(config)
        XCTAssertTrue(layout.visibility.isEmpty)
        // Structure shelves (forgotten…) and history are not CINÉ extras.
        XCTAssertEqual(MusicHomeLayoutStore.cineRefs(config).map(\.key), ["cine:artists"])
    }

    // MARK: YouTube Music structure

    private func shelf(_ title: String, kind: MusicItemKind = .playlist, strapline: String? = nil, avatar: Bool = false,
                       hidden: Bool = false) -> MusicHomeShelf {
        let item = MusicItem(id: title, kind: kind, title: title, subtitle: "", artists: [], album: nil,
                             thumbnail: nil, duration: nil, explicit: false, playlistId: nil)
        return MusicHomeShelf(key: "youtube:" + title, title: title, strapline: strapline,
                              avatar: avatar ? URL(string: "https://yt3.ggpht.com/a") : nil, layout: .cards, rows: 1,
                              items: [item], source: .youtube, hiddenByDefault: hidden)
    }

    private func own(_ id: String, _ kind: MusicItemKind = .album) -> [MusicItem] {
        [MusicItem(id: id, kind: kind, title: id, subtitle: "", artists: [], album: nil,
                   thumbnail: nil, duration: nil, explicit: false, playlistId: nil)]
    }

    func testDefaultOrderFollowsTheYouTubeMusicHome() {
        let youtube = [
            shelf("Быстрый выбор", kind: .song, hidden: true),
            shelf("Каверы и ремиксы", kind: .song),
            shelf("Бодрое утро"),
            shelf("Christmas hits", strapline: "'Tis the season"),
            shelf("Подборки для вас"),
            shelf("Новые релизы", kind: .album),
            shelf("Long listens"),
            shelf("Звуки осени", kind: .album, strapline: "Sweater weather"),
            shelf("RML", kind: .song, avatar: true),
            shelf("Популярные песни для вас", kind: .song),
            shelf("От сообщества"),
            shelf("Миксы песен", kind: .song),
            shelf("Что-то ещё", kind: .album),
        ]
        let arranged = MusicHomeStructure.arrange(youtube: youtube, own: .init(
            releases: own("r1"), library: own("pl", .playlist), mixes: own("cine-mix:1", .station),
            albums: own("a1"), forgotten: own("f1"), daily: own("d1", .song)))
        XCTAssertEqual(arranged.map(\.key), [
            MusicHomeStructure.key("releases"), MusicHomeStructure.key("library"), MusicHomeStructure.key("mixes"),
            "youtube:Бодрое утро", "youtube:Christmas hits", "youtube:Подборки для вас",
            "youtube:Long listens", "youtube:Звуки осени", "youtube:Миксы песен",
            MusicHomeStructure.key("albums"), "youtube:От сообщества", "youtube:RML",
            MusicHomeStructure.key("forgotten"), "youtube:Популярные песни для вас",
            MusicHomeStructure.key("daily"), "youtube:Каверы и ремиксы",
            "youtube:Быстрый выбор", "youtube:Что-то ещё",
        ])
        // YouTube's «New releases» fills ours after the library artists' releases.
        XCTAssertEqual(arranged[0].items.map(\.id), ["r1", "Новые релизы"])
    }

    func testEmptySlotsAreSkipped() {
        let arranged = MusicHomeStructure.arrange(youtube: [shelf("Бодрое утро")], own: .init())
        XCTAssertEqual(arranged.map(\.key), ["youtube:Бодрое утро"])
    }

    // MARK: Songs grid and mixes

    func testAccountTopicsKeepOnlyThePlaylistsShelf() throws {
        let shelves = MusicHomeParser.accountPlaylists(MusicHomeParser.topics(try fixture("topics")).shelves)
        XCTAssertEqual(shelves.map(\.key), ["personal:cards:playlists"])
        XCTAssertEqual(shelves.first?.items.map(\.id), ["PLmine000001"])
    }

    func testYouTubeCardCoversAreRequestedAtTwiceTheSize() {
        let song = MusicItem(id: "s", kind: .song, title: "S", subtitle: "", artists: [], album: nil,
                             thumbnail: URL(string: "https://lh3.googleusercontent.com/cover=w60-h60-l90-rj"),
                             duration: nil, explicit: false, playlistId: nil)
        XCTAssertEqual(MusicHomeCard.youtubeCover(song, pixels: 616)?.absoluteString,
                       "https://lh3.googleusercontent.com/cover=w616-h616-l90-rj")
    }

    func testMixesUseArtistPhotoOrAlbumCover() {
        func artist(_ id: String, photo: String?) -> MusicItem {
            MusicItem(id: id, kind: .artist, title: id.uppercased(), subtitle: "", artists: [], album: nil,
                      thumbnail: photo.flatMap(URL.init(string:)), duration: nil, explicit: false, playlistId: nil)
        }
        let album = MusicItem(id: "alb", kind: .album, title: "Album", subtitle: "", artists: [], album: nil,
                              thumbnail: URL(string: "https://example.com/album.jpg"), duration: nil, explicit: false, playlistId: nil)
        let mixes = MusicHomeMix.items(artists: [artist("a", photo: "https://example.com/a.jpg"), artist("b", photo: nil), artist("c", photo: nil)],
                                       albums: ["b": [album]], recent: [])
        XCTAssertEqual(mixes.count, 3)
        XCTAssertEqual(mixes.map(\.id), [MusicHomeMix.superID, "cine-mix:1", "cine-mix:2"])
        XCTAssertTrue(mixes.allSatisfy(MusicHomeMix.isMix))
        XCTAssertEqual(mixes[1].thumbnail?.absoluteString, "https://example.com/a.jpg")
        XCTAssertEqual(mixes[2].thumbnail?.absoluteString, "https://example.com/album.jpg")
        XCTAssertEqual(mixes[0].artists.map(\.name), ["A", "B"])
        XCTAssertTrue(MusicHomeMix.items(artists: [artist("a", photo: "https://example.com/a.jpg")], albums: [:], recent: []).isEmpty)
    }

    func testCardSubtitlesNameTheKindLikeYouTubeMusic() {
        func item(_ kind: MusicItemKind, _ subtitle: String, artists: [String] = []) -> MusicItem {
            MusicItem(id: "x", kind: kind, title: "T", subtitle: subtitle,
                      artists: artists.map { MusicArtistRef(id: nil, name: $0) }, album: nil,
                      thumbnail: nil, duration: nil, explicit: false, playlistId: nil)
        }
        // YouTube already typed it: kept as is.
        XCTAssertEqual(MusicHomeCard.subtitle(item(.album, "Альбом • Земфира")), "Альбом • Земфира")
        XCTAssertEqual(MusicHomeCard.subtitle(item(.playlist, "Playlist • YouTube Music")), "Playlist • YouTube Music")
        // Untyped: the kind goes first.
        XCTAssertEqual(MusicHomeCard.subtitle(item(.album, "Земфира")), L("Album") + " • Земфира")
        // Playlists keep YouTube's own line («owner • 15 tracks», artist names).
        XCTAssertEqual(MusicHomeCard.subtitle(item(.playlist, "Сплин, Кино")), "Сплин, Кино")
        XCTAssertEqual(MusicHomeCard.subtitle(item(.song, "Кино • Группа крови", artists: ["Кино"])), L("Song") + " • Кино")
    }

    func testComposedHomeKeepsShownShelvesUntilTheRefreshIsComplete() {
        let a = shelf("A"), b = shelf("B"), c = shelf("C")
        let shown = MusicComposedHome(chips: [], shelves: [a, b, c])
        let fresh = MusicComposedHome(chips: [], shelves: [a, c])
        XCTAssertEqual(MusicComposedHome.merge(shown: shown, fresh: fresh, complete: false).shelves.map(\.key),
                       ["youtube:A", "youtube:B", "youtube:C"])
        XCTAssertEqual(MusicComposedHome.merge(shown: shown, fresh: fresh, complete: true).shelves.map(\.key),
                       ["youtube:A", "youtube:C"])
    }

    func testEnglishYouTubeTitlesReadInRussian() {
        XCTAssertEqual(MusicHomeStructure.displayTitle("Christmas hits", language: .ru), "Новогодние хиты")
        XCTAssertEqual(MusicHomeStructure.displayTitle("Christmas hits", language: .en), "Christmas hits")
        XCTAssertEqual(MusicHomeStructure.displayTitle("Something new", language: .ru), "Something new")
    }

    func testComposedHomeKeepsCardsOnScreenAndAppendsNewOnes() {
        var before = shelf("A"); before.items = own("1") + own("2")
        var after = shelf("A"); after.items = own("3") + own("1")
        let merged = MusicComposedHome.merge(shown: MusicComposedHome(chips: [], shelves: [before]),
                                             fresh: MusicComposedHome(chips: [], shelves: [after]), complete: true)
        XCTAssertEqual(merged.shelves.first?.items.map(\.id), ["1", "2", "3"])
    }

    // MARK: New releases to taste

    private func release(_ id: String, _ artist: String, kind: MusicItemKind = .album, title: String? = nil,
                         subtitle: String = "", cover: Bool = true) -> MusicItem {
        MusicItem(id: id, kind: kind, title: title ?? id, subtitle: subtitle, artists: [MusicArtistRef(id: nil, name: artist)],
                  album: nil, thumbnail: cover ? URL(string: "https://lh3.googleusercontent.com/x") : nil,
                  duration: nil, explicit: false, playlistId: nil)
    }

    func testSearchFillRequiresMatchingArtistCoverAndExplicitRecentYear() {
        let now = Date(timeIntervalSince1970: 1_780_000_000)
        let items = [release("old", "Me", subtitle: "2020"), release("unknown", "Me"),
                     release("other", "Other", subtitle: "2026"), release("ok", "Me", subtitle: "Album • 2026"),
                     release("bare", "Me", subtitle: "2026", cover: false)]
        XCTAssertEqual(MusicHomeStructure.recentSearchResults(items, artist: "Me", now: now).map(\.id), ["ok"])
    }

    func testSavedReleaseRowGrowsInPlaceWithoutReplacingOtherShelves() {
        let one = release("1", "Me"), two = release("2", "Me")
        func home(_ items: [MusicItem]) -> MusicComposedHome {
            MusicComposedHome(chips: [], shelves: MusicHomeStructure.arrange(youtube: [], own: .init(releases: items)))
        }
        var saved = home([one])
        saved.shelves.append(shelf("Other"))
        let filled = saved.fillingReleases(from: home([two, one]))
        XCTAssertEqual(filled.shelves.first?.items.map(\.id), ["1", "2"])
        XCTAssertEqual(filled.shelves.last, saved.shelves.last)
        XCTAssertEqual(filled.fillingReleases(from: home([two])), filled)
    }

    func testReleasesDropGenericArtistsAndPutSeedsFirst() {
        let items = [release("generic", "AI Pop Star"), release("near", "Related Band"), release("mine", "My Artist")]
        let result = MusicHomeStructure.releases(items, seeds: ["My Artist"], related: ["Related Band"])
        XCTAssertEqual(result.map(\.id), ["mine", "near"])
    }

    func testReleasesCapPerArtistAndNeedCover() {
        let items = [release("a", "Me"), release("b", "Me"), release("c", "Me"), release("d", "Me", cover: false)]
        XCTAssertEqual(MusicHomeStructure.releases(items, seeds: ["Me"], related: []).map(\.id), ["a", "b"])
    }

    func testReleasesKeepOnlyThisYear() {
        let now = DateComponents(calendar: Calendar(identifier: .gregorian), year: 2026, month: 6, day: 1).date!
        let items = [release("old", "Me", subtitle: "Album • 2019"), release("new", "Me", subtitle: "Album • 2026")]
        XCTAssertEqual(MusicHomeStructure.releases(items, seeds: ["Me"], related: [], now: now).map(\.id), ["new"])
    }

    func testReleasesDedupeAlbumBeatsSingle() {
        let items = [release("s", "Me", kind: .single, title: "Song"), release("a", "Me", kind: .album, title: "Song"),
                     release("s", "Me", kind: .single, title: "Song")]
        XCTAssertEqual(MusicHomeStructure.releases(items, seeds: ["Me"], related: []).map(\.id), ["a"])
    }

    // MARK: No clips on the home

    func testRadioKeepsTheAudioCounterpartOfAClip() throws {
        let tracks = MusicParser.radio(try fixture("radio-counterparts")).tracks
        XCTAssertFalse(tracks.contains { $0.id == "clip1" })
        let song = try XCTUnwrap(tracks.first { $0.id == "song1" })
        XCTAssertEqual(song.kind, .song)
        XCTAssertTrue(MusicCatalogMatch.isMusicCover(song))
    }

    func testDailyShelfHasNoVideosAndRefillsToTwenty() throws {
        func track(_ id: String, kind: MusicItemKind, cover: String, type: String?) -> MusicItem {
            var item = MusicItem(id: id, kind: kind, title: "T " + id, subtitle: "Video • Fantastic Negrita",
                                 artists: [MusicArtistRef(id: "UCfn", name: "Fantastic Negrita")], album: nil,
                                 thumbnail: URL(string: cover), duration: 200, explicit: false, playlistId: nil)
            item.musicVideoType = type
            return item
        }
        let video = track("v", kind: .video, cover: "https://i.ytimg.com/vi/v/hqdefault.jpg", type: "MUSIC_VIDEO_TYPE_OMV")
        let frame = track("f", kind: .song, cover: "https://i.ytimg.com/vi/f/hqdefault.jpg", type: "MUSIC_VIDEO_TYPE_ATV")
        let songs = (0..<25).map { track("s\($0)", kind: .song, cover: "https://lh3.googleusercontent.com/s\($0)=w544", type: "MUSIC_VIDEO_TYPE_ATV") }
        var own = MusicHomeStructure.Own()
        own.daily = [video, frame] + songs
        let shelf = try XCTUnwrap(MusicHomeStructure.arrange(youtube: [], own: own).first { $0.key == MusicHomeStructure.key("daily") })
        XCTAssertEqual(shelf.items.count, MusicHomeMetrics.cardRowLimit)
        XCTAssertFalse(shelf.items.contains { $0.kind == .video || $0.id == "f" })
        XCTAssertEqual(shelf.items.first?.id, "s0")
        // Caption: the artist only, no «Song» / «Video» word.
        XCTAssertEqual(MusicHomeCard.subtitle(songs[0]), "Fantastic Negrita")
    }

    func testComposedHomeCacheIsVersioned() {
        XCTAssertTrue(MusicComposedHome.key(UUID()).hasPrefix("music.home.composed.v3."))
    }
}
