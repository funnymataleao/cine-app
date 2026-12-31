import Foundation

/// The default order of the Music home: the structure of the YouTube Music
/// home (signed in). The personal YouTube shelves cannot be loaded with the TV
/// login, so they are filled from CINÉ's own data; the other slots take the
/// anonymous YouTube Music home shelves. A slot without data is skipped.
enum MusicHomeStructure {
    /// CINÉ's own data for the personal slots.
    struct Own: Equatable {
        var releases: [MusicItem] = []
        var library: [MusicItem] = []
        var mixes: [MusicItem] = []
        var albums: [MusicItem] = []
        var forgotten: [MusicItem] = []
        var daily: [MusicItem] = []
    }

    static func key(_ slot: String) -> String { MusicHomeShelfSource.personal.rawValue + ":slot:" + slot }

    /// YouTube titles of the shelves with a fixed slot (en / ru / pt).
    static let titles: [String: [String]] = [
        "releases": ["New releases", "Новые релизы", "Новинки", "Novos lançamentos", "Lançamentos"],
        "library": ["From your library", "Из вашей библиотеки", "Da sua biblioteca"],
        "mixes": ["Mixed for you", "Миксы для вас", "Mixes para você", "Mixados para você"],
        "long": ["Long listens", "Долгое прослушивание", "Для долгого прослушивания", "Audições longas"],
        "songMixes": ["Song mixes", "Миксы песен", "Миксы треков", "Mixes de músicas"],
        "albums": ["Albums for you", "Альбомы для вас", "Álbuns para você"],
        "community": ["From the community", "От сообщества", "Из сообщества", "Da comunidade"],
        "forgotten": ["Forgotten favorites", "Забытое любимое", "Забытые любимые", "Favoritos esquecidos"],
        "trending": ["Trending songs for you", "Популярные песни для вас", "Músicas em alta para você"],
        "daily": ["Your daily discover", "Ваши открытия дня", "Sua descoberta diária"],
        "covers": ["Covers and remixes", "Каверы и ремиксы", "Covers e remixes"],
    ]

    private static let titleSlots: [String: String] = {
        var map: [String: String] = [:]
        for (slot, names) in titles { for name in names { map[MusicHomeParser.normalized(name)] = slot } }
        return map
    }()

    /// Russian names of YouTube Music shelves the US home sends in English.
    static let russianTitles: [String: String] = {
        let pairs = [
            ("Christmas hits", "Новогодние хиты"), ("Morning boost", "Бодрое утро"),
            ("Featured playlists for you", "Подборки для вас"), ("Long listens", "Долгое прослушивание"),
            ("The sound of autumn", "Звуки осени"), ("Sounds of autumn", "Звуки осени"), ("Song mixes", "Миксы песен"),
            ("Albums for you", "Альбомы для вас"), ("From the community", "От сообщества"),
            ("Trending songs for you", "Популярные песни для вас"), ("Your daily discover", "Ваши открытия дня"),
            ("Covers and remixes", "Каверы и ремиксы"), ("All the hits", "Все хиты"), ("New releases", "Новые релизы"),
            ("Mixed for you", "Миксы для вас"), ("Forgotten favorites", "Забытое любимое"),
            ("Feel-good favorites", "Любимое для хорошего настроения"), ("Quick picks", "Быстрый выбор"),
            ("Listen again", "Послушать ещё раз"), ("Recommended music videos", "Рекомендуемые клипы"),
            ("Live performances", "Живые выступления"), ("Today's hits", "Хиты сегодня"),
            ("Workout", "Тренировка"), ("Relax", "Расслабиться"), ("Energize", "Энергия"),
            ("Party", "Вечеринка"), ("Focus", "Фокус"), ("Sleep", "Сон"), ("Commute", "В дороге"),
            ("Romance", "Романтика"), ("Sad", "Грусть"), ("Feel good", "Хорошее настроение"),
            ("Holiday favorites", "Праздничное любимое"), ("Winter vibes", "Зимнее настроение"),
            ("Throwback hits", "Хиты прошлых лет"), ("Party starters", "Для начала вечеринки"),
            ("Chill", "Спокойное"), ("Hits from the 2010s", "Хиты 2010-х"), ("Hits from the 2000s", "Хиты 2000-х"),
            ("Hits from the '90s", "Хиты 90-х"), ("Hits from the '80s", "Хиты 80-х"),
        ]
        return Dictionary(pairs.map { (MusicHomeParser.normalized($0.0), $0.1) }, uniquingKeysWith: { first, _ in first })
    }()

    /// The shelf title in the profile language (only known English titles change).
    static func displayTitle(_ title: String, language: AppLanguage) -> String {
        guard language == .ru else { return title }
        return russianTitles[MusicHomeParser.normalized(title)] ?? title
    }

    /// A shelf with fewer cards than this is hidden, except own releases and mixes.
    static let minimumCards = 6

    static func hidesShort(_ shelf: MusicHomeShelf) -> Bool {
        shelf.items.count < minimumCards && shelf.key != key("mixes") && shelf.key != key("releases")
    }

    // Search also returns back catalog and unrelated artists. Require a
    // stated release year before admitting a search result to the monthly cache.
    static func recentSearchResults(_ items: [MusicItem], artist: String, now: Date = Date()) -> [MusicItem] {
        let dated = items.filter { $0.subtitle.firstMatch(of: /\b(19|20)\d{2}\b/) != nil }
        return releases(dated, seeds: [artist], related: [], now: now)
    }

    /// «New releases» to his taste: only releases (album / single with a cover)
    /// whose artist is one of his `seeds` (library, history, likes; strongest
    /// first) or `related` artists. Seed releases lead (by seed weight, then in
    /// the given order, newest first), related ones follow; at most `perArtist`
    /// per artist; one card per artist+title (an album beats a single); a year
    /// in the subtitle must be this year (or last year in January).
    static func releases(_ candidates: [MusicItem], seeds: [String], related: [String], now: Date = Date(),
                         perArtist: Int = 2, limit: Int = 20) -> [MusicItem] {
        var seedRank: [String: Int] = [:]
        for (index, name) in seeds.enumerated() where seedRank[MusicCatalog.key(name)] == nil {
            seedRank[MusicCatalog.key(name)] = index
        }
        var relatedRank: [String: Int] = [:]
        for (index, name) in related.enumerated() where relatedRank[MusicCatalog.key(name)] == nil {
            relatedRank[MusicCatalog.key(name)] = index
        }
        let calendar = Calendar(identifier: .gregorian)
        let year = calendar.component(.year, from: now)
        var years: Set<String> = [String(year)]
        if calendar.component(.month, from: now) == 1 { years.insert(String(year - 1)) }

        struct Pick { var item: MusicItem; let artist: String; let seed: Bool; let rank: Int; let order: Int }
        var picks: [Pick] = []
        var titleSlot: [String: Int] = [:]
        var seenIDs = Set<String>()
        for (order, item) in candidates.enumerated() {
            guard item.kind == .album || item.kind == .single, item.thumbnail != nil,
                  seenIDs.insert(item.id).inserted else { continue }
            let stated = item.subtitle.matches(of: /\b(19|20)\d{2}\b/).map { String(item.subtitle[$0.range]) }
            guard stated.isEmpty || stated.contains(where: years.contains) else { continue }
            let names = item.artists.map(\.name) + [MusicCatalogMatch.artist(item)]
            let keys = names.filter { !$0.isEmpty }.map { MusicCatalog.key($0) }
            let seed = keys.compactMap { key in seedRank[key].map { (key, $0) } }.min { $0.1 < $1.1 }
            let near = keys.compactMap { key in relatedRank[key].map { (key, $0) } }.min { $0.1 < $1.1 }
            guard let match = seed ?? near else { continue }
            let pick = Pick(item: item, artist: match.0, seed: seed != nil, rank: match.1, order: order)
            let titleKey = MusicCatalog.key(match.0, MusicCatalogMatch.title(item))
            if let existing = titleSlot[titleKey] {
                if picks[existing].item.kind == .single && item.kind == .album { picks[existing].item = item }
                continue
            }
            titleSlot[titleKey] = picks.count
            picks.append(pick)
        }
        picks.sort { ($0.seed ? 0 : 1, $0.rank, $0.order) < ($1.seed ? 0 : 1, $1.rank, $1.order) }
        var perArtistCount: [String: Int] = [:]
        var output: [MusicItem] = []
        for pick in picks where output.count < limit {
            let count = perArtistCount[pick.artist, default: 0]
            guard count < perArtist else { continue }
            perArtistCount[pick.artist] = count + 1
            output.append(pick.item)
        }
        return output
    }

    /// Home cards are music only: no clips. A song card needs its square album
    /// cover (YouTube Music artwork); a 16:9 video frame never shows. Clips with
    /// an audio counterpart arrive as that song from the parser; the rest go.
    static func audioOnly(_ items: [MusicItem]) -> [MusicItem] {
        items.filter { item in
            switch item.kind {
            case .video: return false
            case .song:
                return MusicCatalog.isCatalog(item) || MusicServerLibrary.isDisk(item) ||
                    (MusicCatalogMatch.isMusicCover(item) && item.musicVideoType.map { !$0.contains("OMV") && !$0.contains("UGC") } ?? true)
            default: return true
            }
        }
    }

    /// The same filter on a whole shelf; a shelf left empty goes.
    static func audioOnly(_ shelf: MusicHomeShelf?) -> MusicHomeShelf? {
        guard var shelf else { return nil }
        shelf.items = audioOnly(shelf.items)
        return shelf.items.isEmpty ? nil : shelf
    }

    static func slot(of shelf: MusicHomeShelf) -> String? { titleSlots[MusicHomeParser.normalized(shelf.title)] }

    private static func isPlaylists(_ shelf: MusicHomeShelf) -> Bool {
        let playlists = shelf.items.filter { $0.kind == .playlist }.count
        return shelf.layout == .cards && playlists * 2 > shelf.items.count
    }

    /// `youtube`: the anonymous home in YouTube's order (hidden ones included).
    /// Returns every shelf in default order; YouTube shelves left over follow.
    static func arrange(youtube: [MusicHomeShelf], own: Own) -> [MusicHomeShelf] {
        var unused = youtube
        func take(_ match: (MusicHomeShelf) -> Bool) -> MusicHomeShelf? {
            guard let index = unused.firstIndex(where: { !$0.hiddenByDefault && match($0) }) else { return nil }
            return unused.remove(at: index)
        }
        func named(_ slot: String) -> MusicHomeShelf? { take { self.slot(of: $0) == slot } }
        func free(_ shelf: MusicHomeShelf) -> Bool { slot(of: shelf) == nil }

        var output: [MusicHomeShelf] = []
        func ours(_ slot: String, _ title: String, strapline: String? = nil, _ items: [MusicItem]) {
            // YouTube's general shelf only fills mixes; releases and library stay his own.
            let youtube = named(slot).flatMap { slot == "mixes" ? $0 : nil }
            var seen = Set<String>()
            // Filtered before the limit, so the row refills to 20 from the same source.
            let merged = audioOnly(items + (youtube?.items ?? [])).filter { seen.insert($0.kind.rawValue + ":" + $0.id).inserted }
            guard !merged.isEmpty else { return }
            output.append(MusicHomeShelf(key: key(slot), title: title, strapline: strapline ?? youtube?.strapline, avatar: nil,
                                         layout: .cards, rows: 4, items: Array(merged.prefix(MusicHomeMetrics.cardRowLimit)),
                                         source: .personal, hiddenByDefault: false))
        }
        func add(_ shelf: MusicHomeShelf?) { if let shelf = audioOnly(shelf) { output.append(shelf) } }

        ours("releases", L("New releases"), own.releases)                                                     // 1
        ours("library", L("From your library"), own.library) // 2
        ours("mixes", L("Mixes for you"), own.mixes)                                                          // 3
        for _ in 0..<3 { add(take { free($0) && isPlaylists($0) }) }                                         // 4–6
        add(named("long"))                                                                                   // 7
        add(take { free($0) && $0.strapline?.isEmpty == false })                                            // 8
        add(named("songMixes"))                                                                              // 9
        ours("albums", L("Albums for you"), own.albums)                                                       // 10
        add(named("community"))                                                                              // 11
        add(take { free($0) && $0.avatar != nil })                                                           // 12
        ours("forgotten", L("Forgotten favorites"), own.forgotten)                                            // 13
        add(named("trending"))                                                                               // 14
        ours("daily", L("Your daily discover"), own.daily)                                                    // 15
        add(named("covers"))                                                                                 // 16
        return output + unused.compactMap { audioOnly($0) }
    }
}

/// The composed home as last shown (chips + shelves in slot order), per
/// profile: the next opening shows it at once, and fresh data only updates it.
struct MusicComposedHome: Codable, Equatable, Sendable {
    var chips: [MusicHomeChip]
    var shelves: [MusicHomeShelf]
    var savedAt: Date? = nil

    /// A saved home older than this is not shown; the page is composed anew.
    static let maxAge: TimeInterval = 7 * 24 * 3600

    /// v3: clips and video-frame covers left the home (saved v2 homes had them).
    static func key(_ profileID: UUID) -> String { "music.home.composed.v3." + profileID.uuidString }

    static func load(_ profileID: UUID, defaults: UserDefaults = .standard) -> MusicComposedHome? {
        guard let data = MusicProfileFiles.value(for: key(profileID), defaults: defaults) as? Data,
              let home = try? JSONDecoder().decode(MusicComposedHome.self, from: data),
              let saved = home.savedAt, Date().timeIntervalSince(saved) < maxAge else { return nil }
        return home
    }

    static func save(_ home: MusicComposedHome, profileID: UUID, defaults: UserDefaults = .standard) {
        var home = home
        home.savedAt = Date()
        guard let data = try? JSONEncoder().encode(home) else { return }
        MusicProfileFiles.set(data, for: key(profileID), defaults: defaults)
    }

    /// Keep a restored page stable under the remote, but let a short
    /// releases row grow without moving any surviving focused card.
    func fillingReleases(from fresh: Self) -> Self {
        let key = MusicHomeStructure.key("releases")
        guard let row = fresh.shelves.first(where: { $0.key == key }) else { return self }
        var result = self
        if let index = shelves.firstIndex(where: { $0.key == key }) {
            let old = shelves[index].items
            guard old.count < MusicHomeMetrics.cardRowLimit, row.items.count > old.count else { return self }
            let ids = Set(old.map(\.id))
            let current = Set(row.items.map(\.id))
            result.shelves[index].items = old.filter { current.contains($0.id) } + row.items.filter { !ids.contains($0.id) }
        } else {
            result.shelves.insert(row, at: 0)
        }
        return result
    }

    /// The fresh composition takes the slot order. A shelf already on screen
    /// keeps its cards in place (YouTube sends other picks on every request);
    /// new cards only join at the end. Until the refresh is complete, a shelf
    /// the fresh data does not have yet stays where it was.
    static func merge(shown: MusicComposedHome?, fresh: MusicComposedHome, complete: Bool) -> MusicComposedHome {
        guard let shown else { return fresh }
        let old = Dictionary(shown.shelves.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        var shelves = fresh.shelves.map { shelf -> MusicHomeShelf in
            // Own shelves (releases, library…) always take the fresh picks.
            guard let before = old[shelf.key] else { return shelf }
            // Own shelves take the fresh picks, unless a partial refresh has fewer.
            if shelf.source == .personal { return complete || shelf.items.count >= before.items.count ? shelf : before }
            var kept = shelf
            var seen = Set(before.items.map { $0.kind.rawValue + ":" + $0.id })
            kept.items = Array((MusicHomeStructure.audioOnly(before.items) + shelf.items.filter { seen.insert($0.kind.rawValue + ":" + $0.id).inserted })
                .prefix(max(before.items.count, MusicHomeMetrics.cardRowLimit)))
            return kept
        }
        guard !complete else { return MusicComposedHome(chips: fresh.chips.isEmpty ? shown.chips : fresh.chips, shelves: shelves) }
        var present = Set(shelves.map(\.key))
        for (index, shelf) in shown.shelves.enumerated() where !present.contains(shelf.key) {
            // After the nearest earlier shelf that is still there.
            let previous = shown.shelves[..<index].reversed().first { present.contains($0.key) }
            let position = previous.flatMap { prev in shelves.firstIndex { $0.key == prev.key } }.map { $0 + 1 } ?? 0
            shelves.insert(shelf, at: position)
            present.insert(shelf.key)
        }
        return MusicComposedHome(chips: fresh.chips.isEmpty ? shown.chips : fresh.chips, shelves: shelves)
    }
}
