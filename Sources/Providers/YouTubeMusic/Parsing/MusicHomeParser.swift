import Foundation

/// Where a Music home shelf comes from: the public YouTube Music home, the
/// signed-in account's TV home («FEtopics_music») or CINÉ itself.
enum MusicHomeShelfSource: String, Codable, Hashable, Sendable { case youtube, personal, cine }

/// Card shelves (square covers / artist circles) or song lists.
enum MusicHomeShelfLayout: String, Codable, Hashable, Sendable { case cards, songs }

/// A YouTube Music mood chip of the home header («Relax», «Workout»…).
struct MusicHomeChip: Codable, Hashable, Identifiable, Sendable {
    let title: String
    let params: String
    let selected: Bool
    var id: String { params }
}

/// One shelf of the YouTube Music style home.
struct MusicHomeShelf: Codable, Equatable, Identifiable, Sendable {
    /// Stable between launches: source + layout + normalized title.
    var key: String
    let title: String
    let strapline: String?
    let avatar: URL?
    let layout: MusicHomeShelfLayout
    /// Songs per column YouTube asks for (`numItemsPerColumn`).
    let rows: Int
    var items: [MusicItem]
    let source: MusicHomeShelfSource
    /// «Quick picks» and country charts: listed in the editor, off by default.
    let hiddenByDefault: Bool
    /// The shelf's full list (header «More» / title link), to fill the row up.
    var moreBrowseID: String? = nil
    var moreParams: String? = nil
    var id: String { key }
}

struct MusicHomePage: Equatable, Sendable {
    var chips: [MusicHomeChip]
    var shelves: [MusicHomeShelf]
    var continuation: String?
}

enum MusicHomeParser {
    // MARK: Keys

    static func normalized(_ title: String) -> String {
        let folded = title.lowercased().folding(options: [.diacriticInsensitive, .widthInsensitive], locale: nil)
        return String(String.UnicodeScalarView(folded.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }))
    }

    static func key(title: String, layout: MusicHomeShelfLayout, source: MusicHomeShelfSource) -> String {
        let name = normalized(title)
        return source.rawValue + ":" + layout.rawValue + ":" + (name.isEmpty ? "untitled" : name)
    }

    /// Two shelves with the same title and kind get «#2», «#3»… in feed order.
    static func uniqueKeys(_ shelves: [MusicHomeShelf]) -> [MusicHomeShelf] {
        var counts: [String: Int] = [:]
        return shelves.map { shelf in
            var copy = shelf
            let count = counts[shelf.key, default: 0] + 1
            counts[shelf.key] = count
            if count > 1 { copy.key = shelf.key + "#" + String(count) }
            return copy
        }
    }

    /// Keys again after pages were joined (each page numbered its own duplicates).
    static func renumbered(_ shelves: [MusicHomeShelf]) -> [MusicHomeShelf] {
        uniqueKeys(shelves.map { shelf in
            var copy = shelf
            if let range = copy.key.range(of: "#", options: .backwards) { copy.key = String(copy.key[..<range.lowerBound]) }
            return copy
        })
    }

    // MARK: WEB_REMIX FEmusic_home

    private static let podcastChipTitles = Set(["Podcasts", "Подкасты", "Подкасти", "Podcasty", "Podcastler", "Podcast'ler", "Pódcasts", "Podcast"].map(normalized))

    static func chips(_ root: Any?) -> [MusicHomeChip] {
        var seen = Set<String>()
        return MusicParser.values(root, named: "chipCloudChipRenderer").compactMap { value in
            let chip = MusicParser.object(value)
            let title = MusicParser.text(chip["text"])
            let params = MusicParser.path(chip, "navigationEndpoint", "browseEndpoint", "params") as? String
                ?? MusicParser.values(chip["navigationEndpoint"], named: "params").compactMap { $0 as? String }.first
            guard !title.isEmpty, let params, !params.isEmpty, !podcastChipTitles.contains(normalized(title)) else { return nil }
            // A chip that leaves the music home (podcasts and the like) is not a mood.
            if let target = MusicParser.path(chip, "navigationEndpoint", "browseEndpoint", "browseId") as? String,
               target != "FEmusic_home" { return nil }
            guard seen.insert(params).inserted else { return nil }
            return MusicHomeChip(title: title, params: params, selected: chip["isSelected"] as? Bool ?? false)
        }
    }

    static func page(_ root: Any?) -> MusicHomePage {
        let shelves = MusicParser.values(root, named: "musicCarouselShelfRenderer").compactMap { shelf(MusicParser.object($0)) }
        return MusicHomePage(chips: chips(root), shelves: uniqueKeys(shelves), continuation: MusicParser.continuation(root))
    }

    /// Podcasts, episodes and other non-music audio never reach the home.
    /// Cards of a shelf's full list page (grid or list), same filters as the shelf.
    static func moreItems(_ root: Any?, layout: MusicHomeShelfLayout) -> [MusicItem] {
        let nodes = MusicParser.values(root, named: "musicTwoRowItemRenderer").map { ["musicTwoRowItemRenderer": $0] as MusicObject } +
            MusicParser.values(root, named: "musicResponsiveListItemRenderer").map { ["musicResponsiveListItemRenderer": $0] as MusicObject }
        return nodes.compactMap { content -> MusicItem? in
            guard !isPodcast(content), let item = MusicParser.item(content), item.thumbnail != nil,
                  item.kind != .video, item.kind != .station else { return nil }
            if layout == .songs { return item.kind == .song ? item : nil }
            return item.kind == .song ? nil : item
        }
    }

    private static func isPodcast(_ content: Any?) -> Bool {
        let markers = (MusicParser.values(content, named: "pageType") + MusicParser.values(content, named: "musicVideoType"))
            .compactMap { $0 as? String }
        return markers.contains { $0.contains("PODCAST") || $0.contains("NON_MUSIC") || $0.contains("EPISODE") }
    }

    private static func largestImage(_ node: Any?) -> URL? {
        MusicParser.values(node, named: "thumbnails").flatMap(MusicParser.array)
            .compactMap { entry -> (Int, URL)? in
                guard let raw = entry["url"] as? String, let url = URL(string: raw) else { return nil }
                return (entry["width"] as? Int ?? 0, url)
            }
            .max { $0.0 < $1.0 }?.1
    }

    private static let quickPickTitles = Set(["Quick picks", "Быстрый выбор"].map(normalized))
    private static let chartWords = ["chart", "чарт", "top100", "топ100", "trending"].map(normalized)

    static func shelf(_ node: MusicObject) -> MusicHomeShelf? {
        let header = MusicParser.object(MusicParser.path(node, "header", "musicCarouselShelfBasicHeaderRenderer"))
        let title = MusicParser.text(header["title"])
        guard !title.isEmpty else { return nil }
        let strapline = MusicParser.text(header["strapline"])
        let contents = MusicParser.array(node["contents"])
        let lists = contents.filter { $0["musicResponsiveListItemRenderer"] != nil }.count
        let layout: MusicHomeShelfLayout = lists * 2 > contents.count ? .songs : .cards
        let items = contents.compactMap { content -> MusicItem? in
            guard !isPodcast(content), let item = MusicParser.item(content), item.thumbnail != nil,
                  item.kind != .video, item.kind != .station else { return nil }
            return item
        }
        guard !items.isEmpty else { return nil }
        let rows = (node["numItemsPerColumn"] as? Int) ?? (node["numItemsPerColumn"] as? String).flatMap(Int.init) ?? 4
        let browseIDs = MusicParser.values(header, named: "browseId").compactMap { $0 as? String }
        let name = normalized(title)
        let quickPicks = quickPickTitles.contains(name) ||
            (layout == .songs && node["numItemsPerColumn"] != nil && MusicParser.firstObject(header, "watchEndpoint") != nil &&
             browseIDs.isEmpty)
        let chart = browseIDs.contains { $0.lowercased().contains("chart") } ||
            chartWords.contains { name.contains($0) }
        let more = MusicParser.firstObject(header, "browseEndpoint")
        return MusicHomeShelf(key: key(title: title, layout: layout, source: .youtube), title: title,
                              strapline: strapline.isEmpty ? nil : strapline, avatar: largestImage(header["thumbnail"]),
                              layout: layout, rows: max(1, min(4, rows)), items: items, source: .youtube,
                              hiddenByDefault: quickPicks || chart,
                              moreBrowseID: more?["browseId"] as? String, moreParams: more?["params"] as? String)
    }

    // MARK: TVHTML5 FEtopics_music (signed-in account)

    /// `tvSurfaceContentRenderer` → `shelfRenderer` rows of `tileRenderer`s.
    /// An untitled shelf is the account's playlists (title left empty here).
    static func topics(_ root: Any?) -> (shelves: [MusicHomeShelf], continuation: String?) {
        var shelves: [MusicHomeShelf] = []
        for value in MusicParser.values(root, named: "shelfRenderer") {
            let node = MusicParser.object(value)
            let header = node["headerRenderer"]
            let title = MusicParser.values(header, named: "title").map(TVMusicLibraryParser.text).first { !$0.isEmpty } ?? ""
            let list = MusicParser.path(node, "content", "horizontalListRenderer", "items") ?? node["content"]
            var seen = Set<String>()
            let items = MusicParser.values(list, named: "tileRenderer").compactMap { tile -> MusicItem? in
                guard !isPodcast(tile), var item = TVMusicLibraryParser.item(MusicParser.object(tile)),
                      item.thumbnail != nil, seen.insert(item.kind.rawValue + item.id).inserted else { return nil }
                if item.kind == .video {
                    // Music video tiles play as songs through the regular player.
                    var song = MusicItem(id: item.id, kind: .song, title: item.title, subtitle: item.subtitle, artists: item.artists,
                                         album: item.album, thumbnail: item.thumbnail, duration: item.duration,
                                         explicit: item.explicit, playlistId: item.playlistId)
                    song.musicVideoType = item.musicVideoType
                    item = song
                }
                return item
            }
            guard !items.isEmpty else { continue }
            let layout: MusicHomeShelfLayout = items.allSatisfy { $0.kind == .song } ? .songs : .cards
            let shelfKey = title.isEmpty ? MusicHomeShelfSource.personal.rawValue + ":" + layout.rawValue + ":playlists"
                                         : key(title: title, layout: layout, source: .personal)
            shelves.append(MusicHomeShelf(key: shelfKey, title: title, strapline: nil, avatar: nil, layout: layout, rows: 4,
                                          items: items, source: .personal, hiddenByDefault: false))
        }
        return (uniqueKeys(shelves), topicsContinuation(root))
    }

    /// Of the account's TV home only its playlists are music: the other
    /// shelves there are YouTube videos (16:9 frames, long mixes, vlogs).
    static func accountPlaylists(_ shelves: [MusicHomeShelf]) -> [MusicHomeShelf] {
        shelves.compactMap { shelf in
            guard shelf.title.isEmpty else { return nil }
            var copy = shelf
            copy.items = shelf.items.filter { $0.kind == .playlist || $0.kind == .album }
            return copy.items.isEmpty ? nil : copy
        }
    }

    /// Only the page's own continuation, never one of a horizontal list.
    static func topicsContinuation(_ root: Any?) -> String? {
        let lists = MusicParser.values(root, named: "sectionListRenderer") + MusicParser.values(root, named: "sectionListContinuation")
        for list in lists {
            for entry in MusicParser.array(MusicParser.object(list)["continuations"]) {
                for kind in ["nextContinuationData", "reloadContinuationData"] {
                    if let token = MusicParser.path(entry, kind, "continuation") as? String, !token.isEmpty { return token }
                }
            }
        }
        return nil
    }
}
