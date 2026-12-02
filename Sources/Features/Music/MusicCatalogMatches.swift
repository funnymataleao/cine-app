import Foundation
import MusicKit

/// A shared disk-backed cache. Never resolve anything during import.
actor MusicCatalogMatches {
    static let shared = MusicCatalogMatches()
    private let file: URL
    private var values: [String: MusicItem] = [:]
    private var active = 0
    private let limit = 4
    init(file: URL? = nil) {
        self.file = file ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("music-catalog-matches.json")
        if let data = try? Data(contentsOf: self.file),
           let saved = try? JSONDecoder().decode([String: MusicItem].self, from: data) { values = saved }
    }
    func cached(_ id: String) -> MusicItem? { values[id] }
    func remember(_ item: MusicItem, for id: String) {
        values[id] = item
        guard let data = try? JSONEncoder().encode(values) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }
    func match(_ item: MusicItem, language: AppLanguage) async throws -> MusicItem {
        guard MusicCatalog.isCatalog(item) else { return item }
        if let value = values[item.id] { return value }
        while active >= limit {
            try await Task.sleep(for: .milliseconds(50))
            try Task.checkCancellation()
            if let value = values[item.id] { return value }
        }
        active += 1
        defer { active -= 1 }
        try Task.checkCancellation()
        let artist = MusicCatalogMatch.artist(item)
        let client = YTMusicClient(language: language)
        let results: [MusicItem]
        let best: MusicItem?
        if item.kind == .album || item.kind == .single {
            results = try await client.search(artist + " " + item.title, filter: .albums)
            let title = MusicCatalogMatch.releaseTitle(item.title)
            let name = MusicCatalogMatch.normalize(artist)
            best = results.first {
                ($0.kind == .album || $0.kind == .single) &&
                MusicCatalogMatch.releaseTitle($0.title) == title &&
                MusicCatalogMatch.normalize(MusicCatalogMatch.artist($0)) == name
            }
        } else {
            results = try await client.search(artist + " " + item.title, filter: .songs)
            best = MusicImportMatcher.best(.init(title: item.title, artist: artist, album: item.album?.title, duration: item.duration), results: results)
        }
        try Task.checkCancellation()
        guard let best else { throw MusicError.notFound }
        remember(best, for: item.id)
        return best
    }
}


// Artwork is not a playback ID. Keep its cache separate so an Apple catalogue
// match never accidentally becomes a YouTube playback identifier.
actor MusicCatalogArtwork {
    static let shared = MusicCatalogArtwork()

    /// Board rule: Music never shows an album, playlist or artist without a
    /// picture. True only when the picture is already known: the item carries
    /// its own artwork, or a lookup stored a verified one in the cache.
    /// Shelves and the banner show only such items; the background worker
    /// (`warmLibrary`) keeps confirming the rest, which then appear.
    nonisolated static func hasKnownArtwork(_ item: MusicItem) -> Bool {
        if item.kind == .artist {
            if item.id.hasPrefix("UC"), item.artwork(size: 640) != nil { return true }
            return KnownArtwork.shared.exists("artist-photo2:" + item.id)
        }
        if item.artwork(size: 640) != nil { return true }
        if KnownArtwork.shared.exists(item.id) { return true }
        if let album = item.album?.id, KnownArtwork.shared.exists(album) { return true }
        return false
    }
    static let confirmed = Notification.Name("cine.music.artworkConfirmed")
    private let directory: URL
    private var values: [String: URL] = [:]
    private var misses: [String: Date] = [:]
    private var inFlight: [String: Task<URL?, Never>] = [:]
    private var active = 0
    private var appleUnavailableUntil = Date.distantPast
    private var albumMetadata: [String: MusicItem] = [:]
    private var representative: [String: String] = [:]
    private var nextStoreQuery = Date.distantPast
    private var lastNavigation = Date.distantPast
    private var newlyConfirmed = 0

    func noteNavigation() { lastNavigation = Date() }
    private var storeResults: [String: [StoreAlbum]] = [:]
    private struct StoreAlbum: Decodable {
        let artistName: String?
        let collectionName: String?
        let artworkUrl100: String?
    }
    private struct StoreResponse: Decodable { let results: [StoreAlbum] }

    func register(_ index: MusicCatalogIndex) {
        for album in index.albums { albumMetadata[album.id] = album }
        for playlist in index.playlists {
            if let album = index.collectionTracks[playlist.id]?.compactMap({ $0.album?.id }).first {
                representative[playlist.id] = album
            }
        }
    }

    func displayArtwork(_ item: MusicItem, language: AppLanguage, ignoring failedURL: URL? = nil) async -> URL? {
        if item.kind == .artist { return await artistPhoto(item, language: language, ignoring: failedURL) }
        if failedURL == nil, let url = item.artwork(size: 640) { return url }
        if MusicServerLibrary.isDisk(item), let local = await serverArtwork(item), local != failedURL {
            return local
        }
        if item.kind == .album || item.kind == .single {
            return await artwork(item, language: language, ignoring: failedURL)
        }
        if let id = item.album?.id ?? representative[item.id] {
            if let url = cached(id), url != failedURL { return url }
            if let album = albumMetadata[id] { return await artwork(album, language: language, ignoring: failedURL) }
            if let name = item.album?.title, !name.isEmpty {
                let album = MusicCatalogIndex.item(id: id, kind: .album, title: name, artist: MusicCatalogMatch.artist(item))
                if let url = await artwork(album, language: language, ignoring: failedURL) { return url }
            }
        }
        if item.kind == .song || item.kind == .video {
            if MusicCatalog.isCatalog(item) {
                return (try? await MusicCatalogMatches.shared.match(item, language: language))?.artwork(size: 640)
            }
            if !MusicServerLibrary.isDisk(item) {
                let exact = await MusicCoverLookup.shared.resolve(item)
                return exact?.artwork(size: 640)
            }
        }
        return nil
    }
    private func serverArtwork(_ item: MusicItem) async -> URL? {
        let reference = item.album?.id ?? item.id
        let parts = reference.split(separator: ":", maxSplits: 3).map(String.init)
        guard parts.count == 4, parts[0] == "disk", parts[2] == "album", !parts[3].contains(":") else { return nil }
        let isPlex = parts[1] == "plex"
        guard isPlex || parts[1] == "jellyfin", parts[3].allSatisfy({ $0.isHexDigit }) else { return nil }
        let credentials = ServerCredentials(kind: isPlex ? .plex : .jellyfin)
        guard credentials.status == .connected, !credentials.token.isEmpty else { return nil }
        let key = MusicCatalog.identifier("server-image", credentials.address + "|" + reference)
        let file = directory.appendingPathComponent(key.replacingOccurrences(of: ":", with: "-"))
        if FileManager.default.fileExists(atPath: file.path) { return file }
        if let retry = misses[key], retry > Date() { return nil }
        if let task = inFlight[key] { return await task.value }
        guard active < 6 else { return nil }
        active += 1
        defer { active -= 1; inFlight[key] = nil }
        let path = isPlex ? "library/metadata/" + parts[3] + "/thumb" : "Items/" + parts[3] + "/Images/Primary"
        guard let url = try? LocalHTTP.url(credentials.address, path: path, query: [.init(name: "maxWidth", value: "800")]) else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 8)
        if isPlex { request.setValue(credentials.token, forHTTPHeaderField: "X-Plex-Token") }
        else { request.setValue(JellyfinAuthorization.token(credentials.token), forHTTPHeaderField: "Authorization") }
        let task = Task { [directory, request, file] () -> URL? in
            guard let (bytes, response) = try? await LocalHTTP.shared.send(request), (200..<300).contains(response.statusCode),
                  response.mimeType?.hasPrefix("image/") == true, bytes.count <= 12 * 1024 * 1024 else { return nil }
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try bytes.write(to: file, options: .atomic)
                return file
            } catch { return nil }
        }
        inFlight[key] = task
        let result = await task.value
        if result == nil { misses[key] = Date().addingTimeInterval(900) }
        return result
    }

    private func artistPhoto(_ item: MusicItem, language: AppLanguage, ignoring failedURL: URL?) async -> URL? {
        // A YouTube Music artist already carries its own portrait.
        if item.id.hasPrefix("UC"), let own = item.artwork(size: 640), own != failedURL { return own }
        // v2: earlier caches held Apple Music artist art, which is often an album cover.
        let key = "artist-photo2:" + item.id
        if let url = cached(key), url != failedURL { return url }
        if let retry = misses[key], retry > Date() { return nil }
        if let task = inFlight[key] { return await task.value }
        while active >= 6 {
            try? await Task.sleep(for: .milliseconds(50))
            guard !Task.isCancelled else { return nil }
            if let url = cached(key), url != failedURL { return url }
            if let task = inFlight[key] { return await task.value }
        }
        guard !Task.isCancelled else { return nil }
        active += 1
        let task = Task { await self.lookupArtistPhoto(item, language: language) }
        inFlight[key] = task
        let result = await task.value
        inFlight[key] = nil; active -= 1
        if let result { remember(result, id: key) }
        else { misses[key] = Date().addingTimeInterval(900) }
        return result
    }
    private func lookupArtistPhoto(_ item: MusicItem, language: AppLanguage) async -> URL? {
        let name = MusicCatalogMatch.normalize(item.title)
        guard !name.isEmpty else { return nil }
        let client = YTMusicClient(language: language)
        if item.id.hasPrefix("UC"),
           let profile = try? await client.artist(item.id),
           MusicCatalogMatch.normalize(profile.artist.title) == name,
           let image = profile.artist.artwork(size: 640) { return image }
        // Only a YouTube Music artist portrait: Apple Music «artist artwork» is
        // frequently an album cover, which must never stand in for a photo.
        // The search ranks the main artist first when several share the name.
        if let results = try? await client.search(item.title, filter: .artists),
           let url = results.first(where: { $0.kind == .artist && MusicCatalogMatch.normalize($0.title) == name })?.artwork(size: 640) {
            return url
        }
        return nil
    }
    private func storeArtwork(artist: String, title: String) async -> URL? {
        let key = MusicCatalogMatch.normalize(artist)
        let records: [StoreAlbum]
        if let saved = storeResults[key] { records = saved }
        else {
            // Reuse artist results for an entire discography and rate-limit.
            let delay = max(0, nextStoreQuery.timeIntervalSinceNow)
            nextStoreQuery = max(Date(), nextStoreQuery).addingTimeInterval(3.1)
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            guard !Task.isCancelled else { return nil }
            if let saved = storeResults[key] { records = saved }
            else {
                var components = URLComponents(string: "https://itunes.apple.com/search")!
                components.queryItems = [.init(name: "term", value: artist), .init(name: "attribute", value: "artistTerm"),
                                         .init(name: "entity", value: "album"), .init(name: "country", value: "US"), .init(name: "limit", value: "200")]
                guard let url = components.url,
                      let (data, response) = try? await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 8)),
                      (response as? HTTPURLResponse)?.statusCode == 200,
                      let result = try? JSONDecoder().decode(StoreResponse.self, from: data) else { return nil }
                records = result.results
                if storeResults.count > 256 { storeResults.removeAll(keepingCapacity: true) }
                storeResults[key] = records
            }
        }
        let release = MusicCatalogMatch.releaseTitle(title)
        guard let raw = records.first(where: {
            MusicCatalogMatch.normalize($0.artistName ?? "") == key &&
            MusicCatalogMatch.releaseTitle($0.collectionName ?? "") == release
        })?.artworkUrl100 else { return nil }
        return URL(string: raw.replacingOccurrences(of: "http://", with: "https://")
            .replacingOccurrences(of: "100x100bb", with: "600x600bb"))
    }
    init(directory: URL? = nil) {
        self.directory = directory ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("music-catalog-artwork", isDirectory: true)
    }
    private func cacheFile(_ id: String) -> URL {
        directory.appendingPathComponent(MusicCatalog.identifier("artwork", id).replacingOccurrences(of: ":", with: "-"))
    }
    func cached(_ id: String) -> URL? {
        if let value = values[id] { return value }
        guard let data = try? Data(contentsOf: cacheFile(id)), let value = try? JSONDecoder().decode(URL.self, from: data) else { return nil }
        values[id] = value
        return value
    }
    func remember(_ url: URL, id: String) {
        KnownArtwork.shared.insert(id)
        values[id] = url; misses[id] = nil
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(url) { try? data.write(to: cacheFile(id), options: .atomic) }
    }
    func artwork(_ item: MusicItem, language: AppLanguage, ignoring failedURL: URL? = nil) async -> URL? {
        if failedURL == nil, let thumbnail = item.artwork(size: 640) { return thumbnail }
        guard item.kind == .album || item.kind == .single else { return nil }
        if let value = cached(item.id), value != failedURL { return value }
        if let retry = misses[item.id], retry > Date() { return nil }
        if let task = inFlight[item.id] { return await task.value }
        while active >= 6 {
            try? await Task.sleep(for: .milliseconds(50))
            guard !Task.isCancelled else { return nil }
            if let value = cached(item.id), value != failedURL { return value }
            if let task = inFlight[item.id] { return await task.value }
        }
        guard !Task.isCancelled else { return nil }
        active += 1
        let task = Task { await self.lookup(item, language: language, ignoring: failedURL) }
        inFlight[item.id] = task
        let result = await task.value
        inFlight[item.id] = nil; active -= 1
        if let result { remember(result, id: item.id) }
        else { misses[item.id] = Date().addingTimeInterval(15 * 60) }
        return result
    }
    private func lookup(_ item: MusicItem, language: AppLanguage, ignoring failedURL: URL?) async -> URL? {
        let title = MusicCatalogMatch.releaseTitle(item.title)
        let artist = MusicCatalogMatch.normalize(MusicCatalogMatch.artist(item))
        guard !title.isEmpty, !artist.isEmpty else { return nil }
        if let match = await MusicCatalogMatches.shared.cached(item.id), let url = match.artwork(size: 640), url != failedURL { return url }
        let client = YTMusicClient(language: language)
        if item.id.hasPrefix("MPRE"), let album = try? await client.album(item.id), album.item.id == item.id,
           MusicCatalogMatch.releaseTitle(album.item.title) == title,
           MusicCatalogMatch.normalize(MusicCatalogMatch.artist(album.item)) == artist,
           let url = album.item.artwork(size: 640), url != failedURL { return url }
        if appleUnavailableUntil < Date() {
            do {
                var request = MusicCatalogSearchRequest(term: MusicCatalogMatch.artist(item) + " " + item.title, types: [MusicKit.Album.self])
                request.limit = 10
                let response = try await request.response()
                if let album = response.albums.first(where: {
                    MusicCatalogMatch.releaseTitle($0.title) == title && MusicCatalogMatch.normalize($0.artistName) == artist
                }), let url = album.artwork?.url(width: 640, height: 640), url != failedURL { return url }
            } catch {
                // A missing entitlement/network failure must not block other sources.
                appleUnavailableUntil = Date().addingTimeInterval(60)
            }
        }
        if let url = await storeArtwork(artist: MusicCatalogMatch.artist(item), title: item.title), url != failedURL { return url }
        let candidates = (try? await client.search(MusicCatalogMatch.artist(item) + " " + item.title, filter: .albums)) ?? []
        return candidates.first {
            MusicCatalogMatch.releaseTitle($0.title) == title &&
            MusicCatalogMatch.normalize(MusicCatalogMatch.artist($0)) == artist &&
            $0.artwork(size: 640) != nil && $0.artwork(size: 640) != failedURL
        }?.artwork(size: 640)
    }
    private struct Coverage: Codable {
        var cursor = 0
        var verified = 0
        var pending = 0
        var total = 0
        var inventory = ""
        var completedAt: Date?
    }

    /// The foreground owns this cancellable worker. A cursor survives launches
    /// and unresolved entries are retried on the next pass.
    nonisolated func warmLibrary(_ index: MusicUnifiedIndex, profileID: UUID, language: AppLanguage) async {
        let albumIDs = Set(index.albums.map(\.id))
        let unrepresented = index.songs.filter { track in
            guard let album = track.album?.id else { return true }
            return !albumIDs.contains(album)
        }
        await register(index.albums)
        let items = index.albums + index.artists + unrepresented
        guard !items.isEmpty else { return }
        let inventory = MusicCatalog.identifier("inventory", items.map(\.id).joined(separator: "|"))
        await process(items, inventory: inventory, profileID: profileID, language: language)
    }

    private func register(_ albums: [MusicItem]) {
        for album in albums { albumMetadata[album.id] = album }
    }

    private func process(_ items: [MusicItem], inventory: String, profileID: UUID, language: AppLanguage) async {
        let checkpoint = directory.appendingPathComponent("coverage2-" + profileID.uuidString + ".json")
        var coverage = (try? JSONDecoder().decode(Coverage.self, from: Data(contentsOf: checkpoint))) ?? Coverage()
        if coverage.inventory != inventory { coverage = Coverage(total: items.count, inventory: inventory) }
        while !Task.isCancelled {
            if coverage.cursor == items.count {
                let delay = max(0, 3600 - Date().timeIntervalSince(coverage.completedAt ?? .distantPast))
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                coverage = Coverage(total: items.count, inventory: inventory)
            }
            let item = items[coverage.cursor]
            let known = Self.hasKnownArtwork(item)
            // Already confirmed or on the home server: no network, move fast.
            do { try await Task.sleep(for: .milliseconds(known || MusicServerLibrary.isDisk(item) ? 15 : 400)) } catch { return }
            // Image downloads and decodes compete with the UI: only when the
            // remote has been idle for a few seconds, anywhere in Music.
            guard Date().timeIntervalSince(lastNavigation) >= 4 else { continue }
            if known {
                coverage.cursor += 1
                coverage.verified += 1
                if coverage.cursor == items.count { coverage.completedAt = Date() }
                continue
            }
            var verified = false
            if let url = await displayArtwork(item, language: language), !Task.isCancelled {
                verified = await RemoteImageCache.shared.image(url, maxPixel: 520, background: true) != nil
                if !verified, !Task.isCancelled,
                   let retry = await displayArtwork(item, language: language, ignoring: url), retry != url {
                    verified = await RemoteImageCache.shared.image(retry, maxPixel: 520, background: true) != nil
                }
            }
            guard !Task.isCancelled else { return }
            if verified, let url = await displayArtwork(item, language: language) {
                let key = item.kind == .artist ? "artist-photo2:" + item.id : item.id
                if cached(key) == nil {
                    remember(url, id: key)
                    newlyConfirmed += 1
                    if newlyConfirmed % 24 == 0 {
                        await MainActor.run { NotificationCenter.default.post(name: Self.confirmed, object: nil) }
                    }
                }
            }
            coverage.cursor += 1
            if verified { coverage.verified += 1 } else { coverage.pending += 1 }
            if coverage.cursor == items.count { coverage.completedAt = Date() }
            if let data = try? JSONEncoder().encode(coverage) {
                try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try? data.write(to: checkpoint, options: .atomic)
            }
        }
    }
}


/// Thread-safe «is a picture already stored for this id» check that shelves
/// can run synchronously while they are built (file existence, memoized).
final class KnownArtwork: @unchecked Sendable {
    static let shared = KnownArtwork()
    private let lock = NSLock()
    private var known: Set<String> = []
    private let directory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("music-catalog-artwork", isDirectory: true)

    private var misses: [String: TimeInterval] = [:]

    func insert(_ id: String) {
        lock.lock(); known.insert(id); misses[id] = nil; lock.unlock()
    }

    func exists(_ id: String) -> Bool {
        let now = Date().timeIntervalSince1970
        lock.lock()
        if known.contains(id) { lock.unlock(); return true }
        // A recent miss is not re-checked on disk for half a minute
        // (shelves ask for thousands of items on every rebuild).
        if let miss = misses[id], now - miss < 30 { lock.unlock(); return false }
        lock.unlock()
        let file = directory.appendingPathComponent(MusicCatalog.identifier("artwork", id).replacingOccurrences(of: ":", with: "-"))
        guard FileManager.default.fileExists(atPath: file.path) else {
            lock.lock(); misses[id] = now; lock.unlock()
            return false
        }
        insert(id)
        return true
    }
}
