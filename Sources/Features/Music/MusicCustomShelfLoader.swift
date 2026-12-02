import Foundation

/// Results for a user-defined shelf (a search query), cached for six hours.
@MainActor final class MusicCustomShelfLoader {
    static let shared = MusicCustomShelfLoader()
    private var cache: [String: (date: Date, items: [MusicItem])] = [:]

    /// Genre shelves show playlists only: albums matched by a genre word are noise.
    func genre(_ genre: MusicGenre, language: AppLanguage) async -> [MusicItem] {
        let key = language.rawValue + "|g|" + genre.id
        if let entry = cache[key], Date().timeIntervalSince(entry.date) < 6 * 3600 { return entry.items }
        let client = YTMusicClient(language: language)
        var seen = Set<String>()
        let candidates = Array(((try? await client.search(genre.query, filter: .playlists)) ?? [])
            .filter { seen.insert($0.id).inserted }.prefix(24))
        let verified = await client.verifiedPlaylists(candidates)
        let result = candidates.filter { verified[$0.id] != nil }
        if !result.isEmpty { cache[key] = (Date(), result) }
        return result
    }

    func items(query: String, tracksOnly: Bool, content: MusicShelfContent? = nil, language: AppLanguage) async -> [MusicItem] {
        let type = content ?? (tracksOnly ? .tracks : .mixed)
        let key = language.rawValue + "|" + type.rawValue + "|" + query.lowercased()
        if let entry = cache[key], Date().timeIntervalSince(entry.date) < 6 * 3600 { return entry.items }
        let client = YTMusicClient(language: language)
        var result: [MusicItem] = []
        switch type {
        case .tracks:
            result = Array(((try? await client.search(query, filter: .songs)) ?? [])
                .filter(MusicCatalogMatch.isMusicTrack).prefix(30))
        case .albums, .artists, .playlists:
            let filter: MusicSearchFilter = type == .albums ? .albums : type == .artists ? .artists : .playlists
            result = Array(((try? await client.search(query, filter: filter)) ?? []).prefix(24))
        case .mixed:
            async let playlists = try? client.search(query, filter: .playlists)
            async let albums = try? client.search(query, filter: .albums)
            let left = Array(((await playlists) ?? []).prefix(12))
            let right = Array(((await albums) ?? []).prefix(12))
            // Interleave so the row mixes playlists and albums.
            for index in 0..<max(left.count, right.count) {
                if index < left.count { result.append(left[index]) }
                if index < right.count { result.append(right[index]) }
            }
        }
        let playlists = result.filter { $0.kind == .playlist }
        if !playlists.isEmpty {
            let verified = await client.verifiedPlaylists(playlists)
            result.removeAll { $0.kind == .playlist && verified[$0.id] == nil }
        }
        var seen = Set<String>()
        result = result.filter { seen.insert($0.id).inserted }
        if !result.isEmpty { cache[key] = (Date(), result) }
        return result
    }
}
