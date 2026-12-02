import Foundation

/// «Mixes for you»: radios built from the artists the profile listens to most.
/// Each mix is a station card whose cover is the artist's photo (or an album
/// cover) with a «Mix 01» label drawn on top (MusicHomeMixCover).
enum MusicHomeMix {
    static let prefix = "cine-mix:"
    static let superID = prefix + "super"
    /// Artist mixes after the Supermix: 8 cards in all.
    static let limit = 7

    static func isMix(_ item: MusicItem) -> Bool { item.kind == .station && item.id.hasPrefix(prefix) }

    /// The best picture for an artist: its own photo, else an album of it in
    /// the library, else the cover of a track of it played recently.
    static func cover(for artist: MusicItem, albums: [MusicItem], recent: [MusicItem]) -> URL? {
        if let photo = artist.thumbnail { return photo }
        if let album = albums.first(where: { $0.thumbnail != nil }) { return album.thumbnail }
        let name = MusicCatalog.key(artist.title)
        return recent.first { MusicCatalog.key(MusicCatalogMatch.artist($0)) == name && $0.thumbnail != nil }?.thumbnail
    }

    /// `artists` most listened first. One artist: its mix alone; two or more: the Supermix first.
    static func items(artists: [MusicItem], albums: [String: [MusicItem]], recent: [MusicItem]) -> [MusicItem] {
        var picked: [(artist: MusicItem, cover: URL)] = []
        for artist in artists where picked.count < limit {
            if let cover = cover(for: artist, albums: albums[artist.id] ?? [], recent: recent) { picked.append((artist, cover)) }
        }
        guard !picked.isEmpty else { return [] }
        if picked.count == 1 {
            return [make(id: prefix + "1", title: L("Mix %@", "01"), subtitle: L("%@ and similar artists", picked[0].artist.title),
                         artists: [picked[0].artist], cover: picked[0].cover)]
        }
        let names = picked.map(\.artist.title)
        var result = [make(id: superID, title: L("Supermix"),
                           subtitle: names.prefix(3).joined(separator: ", ") + (names.count > 3 ? "…" : ""),
                           artists: picked.map(\.artist), cover: picked[0].cover)]
        for (offset, entry) in picked.enumerated() {
            result.append(make(id: prefix + String(offset + 1), title: L("Mix %@", String(format: "%02d", offset + 1)),
                               subtitle: L("%@ and similar artists", entry.artist.title),
                               artists: [entry.artist], cover: entry.cover))
        }
        return result
    }

    private static func make(id: String, title: String, subtitle: String, artists: [MusicItem], cover: URL) -> MusicItem {
        MusicItem(id: id, kind: .station, title: title, subtitle: subtitle,
                  artists: artists.map { MusicArtistRef(id: $0.id, name: $0.title) }, album: nil,
                  thumbnail: cover, duration: nil, explicit: false, playlistId: nil)
    }

    private static func playableOnline(_ item: MusicItem) -> Bool {
        (item.kind == .song || item.kind == .video) && !MusicCatalog.isCatalog(item) && !MusicServerLibrary.isDisk(item)
    }

    /// A YouTube Music track of the artist: one played recently, else a search.
    static func seed(_ name: String, recent: [MusicItem], language: AppLanguage) async -> MusicItem? {
        let key = MusicCatalog.key(name)
        if let played = recent.first(where: { playableOnline($0) && MusicCatalog.key(MusicCatalogMatch.artist($0)) == key }) {
            return played
        }
        guard let songs = try? await YTMusicClient(language: language).search(name, filter: .songs) else { return nil }
        return songs.first { MusicCatalog.key(MusicCatalogMatch.artist($0)) == key } ?? songs.first
    }

    /// Mix NN: the lead artist's radio. Supermix: the radios of every artist
    /// of the mix, interleaved.
    @MainActor static func play(_ mix: MusicItem, recent: [MusicItem], player: MusicPlayer, language: AppLanguage) async -> Bool {
        let names = mix.artists.map(\.name)
        guard let lead = names.first else { return false }
        if mix.id != superID {
            guard let seed = await seed(lead, recent: recent, language: language), !Task.isCancelled else { return false }
            player.playRadio(from: seed)
            return true
        }
        var seeds: [MusicItem] = []
        for name in names {
            if let seed = await seed(name, recent: recent, language: language) { seeds.append(seed) }
            guard !Task.isCancelled else { return false }
        }
        guard !seeds.isEmpty else { return false }
        let client = YTMusicClient(language: language)
        let radios = await withTaskGroup(of: (Int, [MusicItem]).self) { group in
            for (index, seed) in seeds.enumerated() {
                group.addTask { (index, (try? await client.radio(for: seed.id).tracks) ?? [seed]) }
            }
            var output: [(Int, [MusicItem])] = []
            for await entry in group { output.append(entry) }
            return output.sorted { $0.0 < $1.0 }.map { Array($0.1.prefix(10)) }
        }
        guard !Task.isCancelled else { return false }
        var seen = Set<String>()
        var queue: [MusicItem] = []
        for position in 0..<(radios.map(\.count).max() ?? 0) {
            for radio in radios where position < radio.count {
                let track = radio[position]
                if playableOnline(track), seen.insert(track.id).inserted { queue.append(track) }
            }
        }
        guard !queue.isEmpty else { return false }
        player.shuffle = false
        player.play(queue: queue, startAt: 0, source: mix.title)
        return true
    }
}
