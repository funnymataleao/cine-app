import Foundation

/// New releases of the artists Lidarr follows (its calendar of the last weeks),
/// matched to the same albums on YouTube Music so they open and play.
enum MusicLidarrReleases {
    struct Entry: Equatable { let title: String; let artist: String }

    static func entries(_ rows: [[String: Any]]) -> [Entry] {
        var seen = Set<String>()
        return rows.compactMap { row -> Entry? in
            guard let title = row["title"] as? String, !title.isEmpty,
                  let artist = (row["artist"] as? [String: Any])?["artistName"] as? String, !artist.isEmpty else { return nil }
            let key = MusicCatalog.key(title, artist)
            return seen.insert(key).inserted ? Entry(title: title, artist: artist) : nil
        }
    }

    static func load(language: AppLanguage, days: Int = MusicDiscovery.releaseWindowDays, now: Date = Date()) async -> [MusicItem] {
        guard let client = ArrClient.configured(.lidarr) else { return [] }
        let format = ISO8601DateFormatter()
        let start = format.string(from: now.addingTimeInterval(-Double(days) * 86_400))
        let end = format.string(from: now.addingTimeInterval(86_400))
        guard let rows = try? await client.request("api/v1/calendar", query: [
            .init(name: "start", value: start), .init(name: "end", value: end),
            .init(name: "unmonitored", value: "true"), .init(name: "includeArtist", value: "true")
        ]) as? [[String: Any]] else { return [] }
        let wanted = Array(entries(rows).prefix(120))
        let catalog = YTMusicClient(language: language)
        var found: [(Int, MusicItem)] = []
        for start in stride(from: 0, to: wanted.count, by: 4) {
            guard !Task.isCancelled else { break }
            let batch = await withTaskGroup(of: (Int, MusicItem?).self) { group in
                for index in start..<min(start + 4, wanted.count) {
                    group.addTask { (index, await match(wanted[index], catalog: catalog)) }
                }
                var out: [(Int, MusicItem?)] = []
                for await value in group { out.append(value) }
                return out
            }
            found += batch.compactMap { entry in entry.1.map { (entry.0, $0) } }
        }
        return found.sorted { $0.0 < $1.0 }.map(\.1)
    }

    private static func match(_ entry: Entry, catalog: YTMusicClient) async -> MusicItem? {
        let results = (try? await catalog.search(entry.artist + " " + entry.title, filter: .albums)) ?? []
        let title = MusicCatalogMatch.normalize(entry.title), artist = MusicCatalogMatch.normalize(entry.artist)
        return results.first { item in
            (item.kind == .album || item.kind == .single) && item.thumbnail != nil
                && MusicCatalogMatch.normalize(item.title) == title
                && MusicCatalogMatch.normalize(MusicCatalogMatch.artist(item)) == artist
        }
    }
}
