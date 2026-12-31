import Foundation

typealias MusicObject = [String: Any]

/// Bridges the existing Decodable HTTP cache to tolerant, optional JSON fields.
struct MusicJSON: Decodable {
    let value: Any
    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { value = NSNull() }
        else if let x = try? c.decode([String: MusicJSON].self) { value = x.mapValues(\.value) }
        else if let x = try? c.decode([MusicJSON].self) { value = x.map(\.value) }
        else if let x = try? c.decode(Bool.self) { value = x }
        else if let x = try? c.decode(Int.self) { value = x }
        else if let x = try? c.decode(Double.self) { value = x }
        else { value = try c.decode(String.self) }
    }
}

enum MusicParser {
    static func object(_ value: Any?) -> MusicObject { value as? MusicObject ?? [:] }
    static func array(_ value: Any?) -> [MusicObject] { value as? [MusicObject] ?? [] }
    static func string(_ value: Any?) -> String? { value as? String }
    static func path(_ root: Any?, _ keys: String...) -> Any? {
        keys.reduce(root) { object($0)[$1] }
    }
    static func values(_ root: Any?, named key: String) -> [Any] {
        guard let root else { return [] }
        if let a = root as? [Any] { return a.flatMap { values($0, named: key) } }
        guard let o = root as? MusicObject else { return [] }
        var result: [Any] = []
        if let match = o[key] { result.append(match) }
        for k in o.keys.sorted() where k != key { result += values(o[k], named: key) }
        return result
    }
    static func firstObject(_ root: Any?, _ key: String) -> MusicObject? {
        values(root, named: key).first as? MusicObject
    }
    static func text(_ root: Any?) -> String {
        if let s = root as? String { return s }
        let o = object(root)
        if let s = o["simpleText"] as? String { return s }
        return array(o["runs"]).compactMap { $0["text"] as? String }.joined()
    }
    static func duration(_ text: String) -> TimeInterval? {
        let parts = text.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ":", omittingEmptySubsequences: false)
        guard (2...3).contains(parts.count), parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isNumber) }) else { return nil }
        let numbers = parts.compactMap { Int($0) }
        guard numbers.count == parts.count, numbers.dropFirst().allSatisfy({ $0 < 60 }) else { return nil }
        return numbers.reduce(0.0) { $0 * 60 + Double($1) }
    }
    private static func runs(_ value: Any?) -> [MusicObject] { array(object(value)["runs"]) }
    private static func browse(_ endpoint: Any?) -> MusicObject { object(object(endpoint)["browseEndpoint"]) }
    private static func watch(_ endpoint: Any?) -> MusicObject { object(object(endpoint)["watchEndpoint"]) }
    private static func pageType(_ browse: MusicObject) -> String {
        string(path(browse, "browseEndpointContextSupportedConfigs", "browseEndpointContextMusicConfig", "pageType")) ?? ""
    }
    private static func kind(_ browse: MusicObject) -> MusicItemKind? {
        let id = string(browse["browseId"]) ?? ""
        switch pageType(browse) {
        case "MUSIC_PAGE_TYPE_ALBUM": return .album
        case "MUSIC_PAGE_TYPE_PLAYLIST": return .playlist
        case "MUSIC_PAGE_TYPE_ARTIST", "MUSIC_PAGE_TYPE_USER_CHANNEL": return .artist
        default:
            if id.hasPrefix("MPRE") { return .album }
            if id.hasPrefix("VL") { return .playlist }
            if id.hasPrefix("UC") { return .artist }
            return nil
        }
    }
    static func artists(_ runs: [MusicObject]) -> [MusicArtistRef] {
        var seen = Set<String>()
        return runs.compactMap { run in
            let id = string(browse(run["navigationEndpoint"])["browseId"]) ?? ""
            let name = string(run["text"]) ?? ""
            guard id.hasPrefix("UC"), MusicCatalogMatch.isArtistName(name), seen.insert(id).inserted else { return nil }
            return MusicArtistRef(id: id, name: name)
        }
    }
    private static func album(_ runs: [MusicObject]) -> MusicAlbumRef? {
        for run in runs {
            let b = browse(run["navigationEndpoint"])
            if kind(b) == .album, let id = string(b["browseId"]), let title = string(run["text"]), !title.isEmpty {
                return MusicAlbumRef(id: id, title: title)
            }
        }
        return nil
    }
    private static func thumbnail(_ node: MusicObject) -> URL? {
        let candidate = node["thumbnailRenderer"] ?? node["thumbnail"] ?? node["foregroundThumbnail"] ?? node["thumbnailDetails"]
        let thumbs = values(candidate, named: "thumbnails").flatMap { array($0) }
        let sorted = thumbs.sorted { (Int(string($0["width"]) ?? "") ?? $0["width"] as? Int ?? 0) > (Int(string($1["width"]) ?? "") ?? $1["width"] as? Int ?? 0) }
        return sorted.compactMap { string($0["url"]).flatMap(URL.init(string:)) }.first
    }
    private static func playlistID(_ id: String) -> String { id.hasPrefix("VL") ? String(id.dropFirst(2)) : id }
    private static func isSingle(_ value: String) -> Bool {
        let first = value.components(separatedBy: "•").first?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        return ["single", "сингл", "singiel", "сингл", "single", "single musical", "single/ep", "tekli", "sencillo"].contains(first)
    }
    static func item(_ wrapper: MusicObject) -> MusicItem? {
        for name in ["musicTwoRowItemRenderer", "musicResponsiveListItemRenderer", "musicCardShelfRenderer", "playlistPanelVideoRenderer"] {
            if let node = wrapper[name] as? MusicObject { return itemNode(node, renderer: name) }
        }
        return nil
    }
    private static func itemNode(_ node: MusicObject, renderer: String) -> MusicItem? {
        let flex = array(node["flexColumns"]).map { path($0, "musicResponsiveListItemFlexColumnRenderer", "text") }
        let fixed = array(node["fixedColumns"]).map { path($0, "musicResponsiveListItemFixedColumnRenderer", "text") }
        let titleField: Any? = node["title"] ?? flex.first.flatMap { $0 }
        let title = text(titleField)
        guard !title.isEmpty else { return nil }
        let subtitleFields: [Any?] = renderer == "playlistPanelVideoRenderer" ? [node["longBylineText"] ?? node["shortBylineText"]] :
            (flex.isEmpty ? [node["subtitle"]] : Array(flex.dropFirst()))
        let subtitle = subtitleFields.map { text($0) }.filter { !$0.isEmpty }.joined(separator: " • ")
        let metadataRuns = subtitleFields.flatMap { runs($0) }
        let titleEndpoints = runs(titleField).compactMap { $0["navigationEndpoint"] }
        let endpoints: [Any] = [node["navigationEndpoint"]].compactMap { $0 } + titleEndpoints
        let browses = endpoints.map { browse($0) }.filter { !$0.isEmpty }
        let browseEndpoint = browses.first(where: { kind($0) != nil }) ?? [:]
        let topWatch = endpoints.map { watch($0) }.first(where: { !$0.isEmpty }) ?? [:]
        let overlay = node["overlay"] ?? node["thumbnailOverlay"]
        let playWatch = firstObject(overlay, "watchEndpoint") ?? [:]
        let watchPlaylist = firstObject(overlay, "watchPlaylistEndpoint") ?? firstObject(node["buttons"], "watchPlaylistEndpoint") ?? [:]
        let videoId = string(node["videoId"]) ?? string(path(node, "playlistItemData", "videoId")) ?? string(topWatch["videoId"]) ?? string(playWatch["videoId"])
        let playlistId = string(watchPlaylist["playlistId"]) ?? string(topWatch["playlistId"]) ?? string(playWatch["playlistId"])
        let kind: MusicItemKind
        let id: String
        let musicType = string(path(topWatch, "watchEndpointMusicSupportedConfigs", "watchEndpointMusicConfig", "musicVideoType"))
            ?? string(path(playWatch, "watchEndpointMusicSupportedConfigs", "watchEndpointMusicConfig", "musicVideoType"))
        if let bKind = Self.kind(browseEndpoint), let browseId = string(browseEndpoint["browseId"]) {
            kind = bKind == .album && isSingle(subtitle) ? .single : bKind
            id = bKind == .playlist ? playlistID(browseId) : browseId
        } else if let videoId {
            let type = musicType ?? ""
            kind = type.contains("OMV") || type.contains("UGC") || type.contains("MV") && !type.contains("ATV") ? .video : .song
            id = videoId
        } else if let playlistId {
            kind = .station
            id = playlistId
        } else { return nil }
        guard !id.isEmpty, kind != .artist || MusicCatalogMatch.isArtistName(title) else { return nil }
        let durationCandidates = fixed.map { text($0) } + metadataRuns.compactMap { string($0["text"]) } + [text(node["lengthText"])]
        let badges = values(node["badges"] ?? node["subtitleBadges"] ?? node["inlineBadges"], named: "iconType").compactMap { $0 as? String }
        let item = MusicItem(id: id, kind: kind, title: title, subtitle: subtitle, artists: artists(metadataRuns), album: album(metadataRuns),
                             thumbnail: thumbnail(node), duration: durationCandidates.compactMap(duration).first,
                             explicit: badges.contains("MUSIC_EXPLICIT_BADGE"), playlistId: playlistId ?? (kind == .playlist ? id : nil),
                             musicVideoType: musicType)
        return MusicCatalogMatch.cleanMetadata(item)
    }
    private static let shelfNames = ["musicCarouselShelfRenderer", "musicShelfRenderer", "musicCardShelfRenderer",
                                     "musicImmersiveCarouselShelfRenderer", "gridRenderer", "musicPlaylistShelfRenderer",
                                     "musicShelfContinuation", "musicPlaylistShelfContinuation"]
    private static func shelfNodes(_ root: Any?) -> [(String, MusicObject)] {
        if let a = root as? [Any] { return a.flatMap { shelfNodes($0) } }
        guard let o = root as? MusicObject else { return [] }
        for name in shelfNames {
            if let n = o[name] as? MusicObject { return [(name, n)] }
        }
        return o.keys.sorted().flatMap { shelfNodes(o[$0]) }
    }
    private static func destination(_ endpoint: MusicObject) -> MusicDestination? {
        guard let id = string(endpoint["browseId"]) else { return nil }
        switch kind(endpoint) {
        case .album: return .album(id)
        case .playlist: return .playlist(playlistID(id))
        case .artist: return .artist(id)
        default: return nil
        }
    }
    static func mood(_ wrapper: MusicObject) -> MusicMood? {
        let node = object(wrapper["musicNavigationButtonRenderer"])
        let title = text(node["buttonText"])
        guard let params = string(path(node, "clickCommand", "browseEndpoint", "params")), !params.isEmpty, !title.isEmpty else { return nil }
        let color = path(node, "solid", "leftStripeColor")
        let rgba = (color as? Int).flatMap(UInt32.init(exactly:)) ?? (color as? String).flatMap(UInt32.init)
        return MusicMood(id: params, title: title, color: rgba, params: params)
    }
    static func moods(_ root: Any?) -> [MusicMood] {
        values(root, named: "musicNavigationButtonRenderer").compactMap { mood(["musicNavigationButtonRenderer": $0]) }
    }
    static func continuation(_ root: Any?) -> String? {
        for key in ["sectionListRenderer", "sectionListContinuation", "musicPlaylistShelfRenderer", "musicPlaylistShelfContinuation", "musicShelfRenderer", "musicShelfContinuation", "playlistPanelRenderer", "playlistPanelContinuation"] {
            for node in values(root, named: key) {
                for c in array(object(node)["continuations"]) {
                    for k in ["nextContinuationData", "nextRadioContinuationData", "reloadContinuationData"] {
                        if let token = string(path(c, k, "continuation")) { return token }
                    }
                }
            }
        }
        for node in values(root, named: "continuationItemRenderer") {
            if let token = values(node, named: "token").compactMap({ $0 as? String }).first { return token }
        }
        return nil
    }
    static func feed(_ root: Any?, browseID: String? = nil, artistPage: Bool = false) -> MusicFeed {
        var shelves: [MusicShelf] = []
        var skippedItems = 0, skippedShelves = 0
        for (index, pair) in shelfNodes(root).enumerated() {
            let (name, node) = pair
            let header = firstObject(node["header"], "musicCarouselShelfBasicHeaderRenderer") ?? object(node["header"])
            let title = text(node["title"] ?? header["title"])
            let contents = array(node["contents"] ?? node["items"])
            var items = contents.compactMap(item)
            if name == "musicCardShelfRenderer", let top = itemNode(node, renderer: name) { items.insert(top, at: 0) }
            let moodItems = contents.compactMap(mood)
            skippedItems += max(0, contents.count - items.count - moodItems.count)
            guard !items.isEmpty || !moodItems.isEmpty else { skippedShelves += 1; continue }
            let endpoints = (values(header, named: "browseEndpoint") +
                (artistPage ? values(node["title"], named: "browseEndpoint") + values(node["bottomEndpoint"], named: "browseEndpoint") : []))
                .compactMap { $0 as? MusicObject }
            let moreEndpoint = endpoints.first { string($0["browseId"]) != nil && string($0["params"]) != nil }
            let source = string(moreEndpoint?["browseId"]) ?? endpoints.compactMap { string($0["browseId"]) }.first ?? browseID
            let ranked = contents.contains { !values($0, named: "rank").isEmpty || !values($0, named: "musicItemRank").isEmpty }
            let style: MusicShelfStyle
            if !moodItems.isEmpty { style = .moods }
            else if browseID == "FEmusic_charts" || ranked { style = .chart }
            else if artistPage && name == "musicCarouselShelfRenderer" && items.allSatisfy({ $0.kind == .video }) { style = .videos }
            else if artistPage && name == "musicCarouselShelfRenderer" && items.allSatisfy({ $0.kind == .song || $0.kind == .video }) &&
                contents.contains(where: { value in
                    values(value, named: "thumbnails").flatMap(array).contains {
                        let width = $0["width"] as? Int ?? 0, height = $0["height"] as? Int ?? 0
                        return height > 0 && Double(width) / Double(height) >= 1.5
                    }
                }) { style = .videos }
            else if items.allSatisfy({ $0.kind == .song || $0.kind == .video }) { style = .songsGrid }
            else if items.allSatisfy({ $0.kind == .artist }) { style = .artists }
            else { style = .cards }
            // Quick Picks is a four-row playable shelf with a watch command
            // in its header; no locale-dependent display-name comparison.
            let quickPicks = node["numItemsPerColumn"] != nil && style == .songsGrid && firstObject(header, "watchEndpoint") != nil
            let country = style == .chart || quickPicks || (source?.lowercased().contains("chart") == true || source?.lowercased().contains("trending") == true)
            let id = string(node["shelfId"]) ?? "\(source ?? name):\(index):\(title)"
            let more = endpoints.compactMap(destination).first
            let subtitle = text(header["strapline"] ?? node["subtitle"])
            shelves.append(MusicShelf(id: id, title: title, subtitle: subtitle.isEmpty ? nil : subtitle, style: style,
                                      items: items, moods: moodItems, more: more, sourceBrowseID: source, moreParams: string(moreEndpoint?["params"]), isCountryPopularity: country))
        }
        #if DEBUG
        if skippedItems + skippedShelves > 0 { print("YTMusic skipped \(skippedItems) items, \(skippedShelves) shelves") }
        #endif
        return MusicFeed(shelves: shelves, continuation: continuation(root))
    }
    static func search(_ root: Any?, filter: MusicSearchFilter) -> [MusicItem] {
        let best = values(root, named: "musicCardShelfRenderer").compactMap { item(["musicCardShelfRenderer": $0]) }
        let rows = values(root, named: "musicResponsiveListItemRenderer").compactMap { item(["musicResponsiveListItemRenderer": $0]) }
        let cards = values(root, named: "musicTwoRowItemRenderer").compactMap { item(["musicTwoRowItemRenderer": $0]) }
        var seen = Set<String>()
        return (best + rows + cards).filter { entry in
            let acceptable: Bool
            switch filter {
            case .all: acceptable = true
            case .songs: acceptable = entry.kind == .song
            case .videos: acceptable = entry.kind == .video
            case .albums: acceptable = entry.kind == .album || entry.kind == .single
            case .artists: acceptable = entry.kind == .artist
            case .playlists: acceptable = entry.kind == .playlist
            }
            return acceptable && seen.insert(entry.kind.rawValue + ":" + entry.id).inserted
        }
    }
    static func suggestions(_ root: Any?) -> [String] {
        values(root, named: "searchSuggestionRenderer").map { text(object($0)["suggestion"]) }.filter { !$0.isEmpty }
    }
    static func collection(_ root: Any?, id: String, kind: MusicItemKind) throws -> MusicCollectionPage {
        guard let h = firstObject(root, "musicResponsiveHeaderRenderer") ?? firstObject(root, "musicDetailHeaderRenderer") else { throw MusicError.parse }
        let title = text(h["title"])
        guard !title.isEmpty else { throw MusicError.parse }
        let subtitle = text(h["subtitle"])
        let metadata = runs(h["subtitle"]) + runs(h["straplineTextOne"])
        let extra = runs(h["secondSubtitle"])
        let year = metadata.compactMap { string($0["text"]) }.first { $0.count == 4 && Int($0) != nil }
        let playlistId = firstObject(h["buttons"], "watchPlaylistEndpoint").flatMap { string($0["playlistId"]) } ?? (kind == .playlist ? playlistID(id) : nil)
        let actualKind = kind == .album && isSingle(subtitle) ? MusicItemKind.single : kind
        let item = MusicItem(id: kind == .playlist ? playlistID(id) : id, kind: actualKind, title: title, subtitle: subtitle,
                             artists: artists(metadata), album: nil, thumbnail: thumbnail(h), duration: nil, explicit: false, playlistId: playlistId)
        let shelf = firstObject(root, kind == .playlist ? "musicPlaylistShelfRenderer" : "musicShelfRenderer")
        let tracks = array(shelf?["contents"]).compactMap(Self.item).filter { $0.kind == .song || $0.kind == .video }
        let desc = text(path(h, "description", "musicDescriptionShelfRenderer", "description") ?? h["description"])
        let secondary = extra.compactMap { string($0["text"]) }.filter { $0.trimmingCharacters(in: .whitespaces) != "•" }
        let count = secondary.first?.split(separator: " ").first.flatMap { Int($0) }
        return MusicCollectionPage(item: item, description: desc.isEmpty ? nil : desc, year: year, trackCount: count ?? (tracks.isEmpty ? nil : tracks.count),
                                   totalDuration: secondary.dropFirst().last, tracks: tracks, continuation: continuation(root))
    }
    static func collectionTracks(_ root: Any?) -> [MusicItem] {
        values(root, named: "musicResponsiveListItemRenderer").compactMap { item(["musicResponsiveListItemRenderer": $0]) }.filter { $0.kind == .song || $0.kind == .video }
    }
    static func artist(_ root: Any?, id: String) throws -> MusicArtistPage {
        guard let h = firstObject(root, "musicImmersiveHeaderRenderer") ?? firstObject(root, "musicVisualHeaderRenderer") else { throw MusicError.parse }
        let title = text(h["title"])
        guard MusicCatalogMatch.isArtistName(title) else { throw MusicError.parse }
        let monthly = text(h["monthlyListenerCount"])
        let subscribers = text(firstObject(h, "subscribeButtonRenderer")?["subscriberCountText"])
        let audience = monthly.isEmpty ? subscribers : monthly
        let radio = firstObject(h["startRadioButton"], "watchEndpoint") ?? firstObject(h["startRadioButton"], "watchPlaylistEndpoint") ?? [:]
        let shuffle = firstObject(h["playButton"], "watchEndpoint") ?? firstObject(h["playButton"], "watchPlaylistEndpoint") ?? [:]
        let image = thumbnail(h)
        let descriptionShelf = firstObject(root, "musicDescriptionShelfRenderer")
        let description = [text(descriptionShelf?["description"]), text(h["description"])]
            .first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let item = MusicItem(id: id, kind: .artist, title: title, subtitle: audience, artists: [], album: nil,
                             thumbnail: image, duration: nil, explicit: false, playlistId: string(radio["playlistId"]))
        return MusicArtistPage(artist: item, banner: image, subscribers: audience.isEmpty ? nil : audience,
                               radioPlaylistId: string(radio["playlistId"]), shuffleTarget: string(shuffle["playlistId"]) ?? string(shuffle["videoId"]),
                               shelves: feed(root, artistPage: true).shelves, radioVideoId: string(radio["videoId"]), description: description)
    }
    static func radio(_ root: Any?, recommendationsOnly: Bool = false) -> (tracks: [MusicItem], continuation: String?) {
        // A wrapper pairs a clip with its audio song (counterpart): keep the
        // song (ATV, square album cover) and skip the other side.
        var skipped = Set<String>()
        for wrapper in values(root, named: "playlistPanelVideoWrapperRenderer") {
            let sides = ([path(wrapper, "primaryRenderer", "playlistPanelVideoRenderer")] +
                         array(path(wrapper, "counterpart")).map { path($0, "counterpartRenderer", "playlistPanelVideoRenderer") })
                .compactMap { $0 }
            func type(_ side: Any) -> String {
                string(path(side, "navigationEndpoint", "watchEndpoint", "watchEndpointMusicSupportedConfigs",
                            "watchEndpointMusicConfig", "musicVideoType")) ?? ""
            }
            let keep = sides.firstIndex { type($0) == "MUSIC_VIDEO_TYPE_ATV" } ?? 0
            for (index, side) in sides.enumerated() where index != keep {
                if let id = string(object(side)["videoId"]) { skipped.insert(id) }
            }
        }
        let tracks = values(root, named: "playlistPanelVideoRenderer").compactMap { raw -> MusicItem? in
            if let id = string(object(raw)["videoId"]), skipped.contains(id) { return nil }
            guard let track = item(["playlistPanelVideoRenderer": raw]) else { return nil }
            if recommendationsOnly {
                let endpoint = path(raw, "navigationEndpoint", "watchEndpoint")
                let type = string(path(endpoint, "watchEndpointMusicSupportedConfigs", "watchEndpointMusicConfig", "musicVideoType"))
                let officialMusic = type == "MUSIC_VIDEO_TYPE_OMV" || type == "MUSIC_VIDEO_TYPE_ATV"
                guard officialMusic || track.album?.id != nil ||
                      (track.kind == .song && MusicCatalogMatch.isMusicCover(track)) else { return nil }
                guard MusicCatalogMatch.isRecommendation(track) else { return nil }
            }
            return track
        }
        let radioPanels = values(root, named: "playlistPanelRenderer") + values(root, named: "playlistPanelContinuation")
        let tokens = radioPanels.flatMap { panel in
            values(panel, named: "nextRadioContinuationData").compactMap { string(object($0)["continuation"]) } +
            values(panel, named: "nextContinuationData").compactMap { string(object($0)["continuation"]) }
        }
        return (tracks, tokens.first ?? continuation(root))
    }
}
