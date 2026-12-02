import Foundation

/// Parses the selected library tab, not the general YouTube recommendations.
enum TVMusicLibraryParser {
    static func text(_ value: Any?) -> String {
        if let content = MusicParser.path(value, "content") as? String { return content }
        return MusicParser.text(value)
    }

    private static func tiles(_ node: Any?) -> [MusicItem] {
        MusicParser.values(node, named: "tileRenderer").compactMap { item(MusicParser.object($0)) }
    }

    private static func selectedSurface(_ root: MusicObject) -> MusicObject? {
        let nav = MusicParser.path(root, "contents", "tvBrowseRenderer", "content", "tvSecondaryNavRenderer", "sections")
        for section in MusicParser.array(nav) {
            for tab in MusicParser.array(MusicParser.path(section, "tvSecondaryNavSectionRenderer", "tabs")) {
                let t = MusicParser.object(tab["tabRenderer"])
                guard t["selected"] as? Bool == true else { continue }
                return MusicParser.path(t, "content", "tvSurfaceContentRenderer", "content") as? MusicObject
            }
        }
        return MusicParser.path(root, "contents", "tvBrowseRenderer", "content", "tvSurfaceContentRenderer", "content") as? MusicObject
    }

    static func grid(_ root: MusicObject) -> MusicObject? {
        if let page = MusicParser.path(root, "continuationContents", "gridContinuation") as? MusicObject { return page }
        return selectedSurface(root)?["gridRenderer"] as? MusicObject
    }

    /// The authenticated TV response may contain an empty-library promo instead of a grid.
    /// Inspect only the selected surface; an unrelated promo or malformed response is not empty.
    private static func isEmptyLibrary(_ root: MusicObject) -> Bool {
        guard root["error"] == nil, let surface = selectedSurface(root),
              MusicParser.firstObject(surface, "genericPromoRenderer") != nil else { return false }
        return MusicParser.values(surface, named: "videoId").isEmpty &&
            MusicParser.values(surface, named: "tileRenderer").isEmpty
    }

    static func continuation(_ container: MusicObject) -> String? {
        MusicParser.array(container["continuations"]).compactMap {
            MusicParser.path($0, "nextContinuationData", "continuation") as? String
        }.first
    }

    static func library(_ root: MusicObject) throws -> ([MusicItem], String?) {
        guard let grid = grid(root) else {
            if isEmptyLibrary(root) { return ([], nil) }
            throw MusicError.parse
        }
        return (tiles(grid["items"]), continuation(grid))
    }

    static func playlist(_ root: MusicObject) throws -> ([MusicItem], String?) {
        if let page = MusicParser.path(root, "continuationContents", "playlistVideoListContinuation") as? MusicObject {
            return (tiles(page["contents"]), continuation(page))
        }
        guard let list = MusicParser.path(root, "contents", "tvBrowseRenderer", "content", "tvSurfaceContentRenderer",
                                         "content", "twoColumnRenderer", "rightColumn", "playlistVideoListRenderer") as? MusicObject else {
            if isEmptyLibrary(root) { return ([], nil) }
            throw MusicError.parse
        }
        return (tiles(list["contents"]), continuation(list))
    }

    private static func image(_ node: Any?) -> URL? {
        MusicParser.values(node, named: "thumbnails").flatMap(MusicParser.array).compactMap {
            entry -> (Int, URL)? in
            guard let raw = entry["url"] as? String, let url = URL(string: raw), url.scheme == "https",
                  let host = url.host, host == "i.ytimg.com" || host == "i9.ytimg.com" ||
                  host.hasSuffix(".googleusercontent.com") || host.hasSuffix(".ggpht.com") else { return nil }
            return (entry["width"] as? Int ?? 0, url)
        }.sorted { $0.0 > $1.0 }.first?.1
    }

    static func item(_ tile: MusicObject) -> MusicItem? {
        let header = MusicParser.object(tile["header"])
        let trackHeader = MusicParser.object(header["trackTileHeaderRenderer"])
        let metadata = MusicParser.object(MusicParser.path(tile, "metadata", "tileMetadataRenderer"))
        let title = text(metadata["title"] ?? trackHeader["title"])
        guard !title.isEmpty else { return nil }
        let lines = MusicParser.array(metadata["lines"]).map { line in
            MusicParser.array(MusicParser.path(line, "lineRenderer", "items")).compactMap {
                MusicParser.path($0, "lineItemRenderer", "text")
            }.filter { text($0) != "•" }
        }
        let subtitle = lines.flatMap { $0 }.map { text($0) }.filter { !$0.isEmpty }.joined(separator: " • ")
        var artists: [MusicArtistRef] = []
        if let first = lines.first?.first {
            let artistRuns = MusicParser.array(MusicParser.path(first, "runs"))
            if artistRuns.isEmpty {
                let name = text(first)
                if MusicCatalogMatch.isArtistName(name) { artists = [MusicArtistRef(id: nil, name: name)] }
            } else {
                artists = artistRuns.compactMap { run in
                    let name = run["text"] as? String ?? ""
                    guard MusicCatalogMatch.isArtistName(name) else { return nil }
                    let id = MusicParser.path(run, "navigationEndpoint", "browseEndpoint", "browseId") as? String
                    return MusicArtistRef(id: id?.hasPrefix("UC") == true ? id : nil, name: name)
                }
            }
        }
        let command = MusicParser.object(tile["onSelectCommand"])
        let browseID = MusicParser.path(command, "browseEndpoint", "browseId") as? String
        let watchID = MusicParser.path(command, "watchEndpoint", "videoId") as? String
        let contentID = tile["contentId"] as? String
        let type = tile["contentType"] as? String
        let kind: MusicItemKind
        let id: String
        var musicType: String?
        var playlistID: String?
        switch type {
        case "TILE_CONTENT_TYPE_PLAYLIST":
            guard let browseID, browseID.hasPrefix("VL") else { return nil }
            id = String(browseID.dropFirst(2))
            kind = id.hasPrefix("OLAK") ? .album : .playlist
            playlistID = id
        case "TILE_CONTENT_TYPE_VIDEO":
            guard let videoID = watchID ?? contentID, !videoID.isEmpty else { return nil }
            let format = MusicParser.values(command, named: "musicVideoType").compactMap { $0 as? String }.first ??
                MusicParser.values(metadata["title"], named: "musicVideoType").compactMap { $0 as? String }.first ?? ""
            // Keep the music library's own tracks, but exclude explicitly non-music uploads.
            guard !format.contains("UGC") else { return nil }
            musicType = format.isEmpty ? nil : format
            kind = format.contains("OMV") ? .video : .song
            id = videoID
        case "TILE_CONTENT_TYPE_CHANNEL":
            guard let channel = browseID ?? contentID, channel.hasPrefix("UC") else { return nil }
            id = channel
            kind = .artist
        default:
            return nil
        }
        guard !id.isEmpty, kind != .artist || MusicCatalogMatch.isArtistName(title) else { return nil }
        let durationText = text(trackHeader["duration"])
        let overlay = MusicParser.firstObject(header, "thumbnailOverlayTimeStatusRenderer")
        let duration = MusicParser.duration(durationText.isEmpty ? text(overlay?["text"]) : durationText)
        let cleanSubtitle = (kind == .song || kind == .video)
            ? artists.map { $0.name.components(separatedBy: "•").first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? $0.name }.joined(separator: ", ")
            : subtitle
        return MusicItem(id: id, kind: kind, title: title, subtitle: cleanSubtitle, artists: artists,
                         album: nil, thumbnail: image(header), duration: duration, explicit: false, playlistId: playlistID, musicVideoType: musicType)
    }
}
