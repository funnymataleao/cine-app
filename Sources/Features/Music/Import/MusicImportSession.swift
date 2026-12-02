import Foundation
import MusicKit

/// Runs one import: match tracks on YouTube Music, then save them into the
/// profile's local library (liked songs → favourites, playlists by name).
@MainActor @Observable final class MusicImportSession {
    enum Phase: Equatable {
        case idle
        case loading(MusicImportSource)
        case matching(source: MusicImportSource, done: Int, found: Int, total: Int)
        case finished(source: MusicImportSource, found: Int, total: Int)
        case failed(String)
    }

    private(set) var phase: Phase = .idle
    private(set) var history: [MusicImportRecord] = []
    private var task: Task<Void, Never>?
    let profileID: UUID

    init(profileID: UUID) {
        self.profileID = profileID
        history = MusicImportHistory.read(profileID)
    }

    var busy: Bool {
        switch phase {
        case .loading, .matching: return true
        default: return false
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
        if busy { phase = .idle }
    }

    func importAppleMusic(language: AppLanguage) {
        task?.cancel()
        phase = .loading(.appleMusic)
        task = Task { [weak self] in
            do {
                let payload = try await AppleMusicLibrary.catalog()
                try Task.checkCancellation()
                self?.importLibrary(payload, id: "apple-tv", name: L("Apple Music (this Apple TV)"))
            } catch {
                guard !Task.isCancelled else { return }
                self?.phase = .failed(MusicImportError.message(error, source: .appleMusic))
            }
        }
    }

    func importLibrary(_ payload: MusicCatalog.Payload, name: String, target: MusicCatalog.ImportTarget) {
        let base = (name as NSString).deletingPathExtension
        saveCollection(payload, name: base, service: .appleMusic, target: target)
    }
    private func importLibrary(_ payload: MusicCatalog.Payload, id: String, name: String) {
        do {
            try MusicCatalogStore.shared(profileID).replace(.init(id: id, name: name, payload: payload, service: .appleMusic))
            finishCollection(payload, name: name, service: .appleMusic)
        } catch { phase = .failed(error.localizedDescription) }
    }
    private func saveCollection(_ payload: MusicCatalog.Payload, name: String, service: MusicImportSource, target: MusicCatalog.ImportTarget) {
        do {
            try MusicCatalogStore.shared(profileID).importPayload(payload, name: name, service: service, target: target)
            finishCollection(payload, name: name, service: service)
        } catch { phase = .failed(error.localizedDescription) }
    }
    private func finishCollection(_ payload: MusicCatalog.Payload, name: String, service: MusicImportSource) {
        let record = MusicImportRecord(source: service, name: name, found: payload.tracks.count, total: payload.tracks.count, date: Date())
        MusicImportHistory.add(record, profileID: profileID)
        history = MusicImportHistory.read(profileID)
        phase = .finished(source: service, found: payload.tracks.count, total: payload.tracks.count)
    }
    func removeLibrarySource(_ id: String) {
        do { try MusicCatalogStore.shared(profileID).clear(sourceID: id) }
        catch { phase = .failed(error.localizedDescription) }
    }

    func importSpotify(link: String, language: AppLanguage, target: MusicCatalog.ImportTarget) {
        startCollection(.spotify, name: L("Spotify playlist"), target: target) { [try await SpotifyEmbed.fetch(link)] }
    }

    func importSpotifyExport(_ data: Data, name: String, language: AppLanguage, target: MusicCatalog.ImportTarget) {
        startCollection(.spotify, name: (name as NSString).deletingPathExtension, target: target) {
            try await Task.detached(priority: .userInitiated) { try SpotifyExport.collections(from: data) }.value
        }
    }

    func importCSV(_ text: String, fileName: String?, language: AppLanguage, service: MusicImportSource, target: MusicCatalog.ImportTarget) {
        let fallback = fileName.map { ($0 as NSString).deletingPathExtension }
        startCollection(service, name: fallback ?? service.title, target: target) {
            MusicImportCSV.parse(text, fallbackName: fallback)
        }
    }

    private func startCollection(_ service: MusicImportSource, name: String, target: MusicCatalog.ImportTarget,
                                 load: @escaping () async throws -> [MusicImportCollection]) {
        task?.cancel()
        phase = .loading(service)
        task = Task { [weak self] in
            do {
                let collections = try await load()
                guard !Task.isCancelled, let self else { return }
                let payload = Self.catalogPayload(collections)
                guard !payload.tracks.isEmpty else { throw MusicImportError.unreadableFile }
                self.saveCollection(payload, name: name, service: service, target: target)
            } catch {
                guard !Task.isCancelled else { return }
                self?.phase = .failed(MusicImportError.message(error, source: service))
            }
        }
    }

    // Preserve all source metadata. Resolve playback lazily, without dropping
    // tracks that happen to be unavailable in the streaming catalogue today.
    nonisolated static func catalogPayload(_ collections: [MusicImportCollection]) -> MusicCatalog.Payload {
        var tracks: [String: MusicCatalog.Track] = [:]
        var albums: [String: MusicCatalog.Album] = [:]
        var order: [String] = [], albumOrder: [String] = []
        var playlists: [MusicCatalog.Playlist] = []
        for (index, collection) in collections.enumerated() {
            var refs: [String] = []
            for track in collection.tracks where !track.title.isEmpty {
                let albumID = track.album.flatMap { name -> String? in
                    guard !name.isEmpty else { return nil }
                    let id = MusicCatalog.identifier("import-album", MusicCatalog.key(name, track.artist))
                    if albums[id] == nil {
                        albums[id] = .init(id: id, title: name, artist: track.artist, year: nil, tracks: [])
                        albumOrder.append(id)
                    }
                    return id
                }
                let id = MusicCatalog.identifier("import-track", MusicCatalog.key(track.title, track.artist, track.album ?? ""))
                if tracks[id] == nil {
                    tracks[id] = .init(id: id, title: track.title, artist: track.artist, album: albumID,
                                       duration: track.duration, number: nil, loved: collection.name == nil)
                    order.append(id)
                    if let albumID { albums[albumID]?.tracks.append(id) }
                } else if collection.name == nil { tracks[id]?.loved = true }
                refs.append(id)
            }
            if let name = collection.name {
                playlists.append(.init(id: "playlist-" + String(index), name: name, tracks: refs))
            }
        }
        return .init(albums: albumOrder.compactMap { albums[$0] }, tracks: order.compactMap { tracks[$0] }, playlists: playlists)
    }


}

enum MusicImportError: Error {
    case unreadableFile, notAuthorized, appleMusicUnavailable
    /// MusicKit cannot issue a developer token: the MusicKit service is off on the App ID.
    case appleMusicServiceOff
    case appleMusicNotSignedIn, appleMusicNoSubscription, appleMusicPrivacy
    case appleMusicRequest(String)

    static func message(_ error: Error, source: MusicImportSource) -> String {
        switch error {
        case MusicImportError.unreadableFile: return L("The file has no track and artist columns")
        case MusicImportError.notAuthorized: return L("Allow access to Apple Music in Settings › Privacy")
        case MusicImportError.appleMusicUnavailable: return L("Apple Music is not available for this app yet")
        case MusicImportError.appleMusicServiceOff:
            return L("Apple did not issue a MusicKit key for this app. Turn on MusicKit for the app ID; it can take up to an hour.")
        case MusicImportError.appleMusicNotSignedIn: return L("Sign in to Apple Music in Apple TV Settings › Users and Accounts")
        case MusicImportError.appleMusicNoSubscription: return L("Your Apple Music library needs an active Apple Music subscription with Sync Library on")
        case MusicImportError.appleMusicPrivacy: return L("Open the Music app once and accept Apple Music terms, then try again")
        case MusicImportError.appleMusicRequest(let detail): return L("Apple Music refused the request") + ": " + detail
        default:
            if source == .spotify { return L("Could not read this Spotify playlist. Upload a CSV from exportify.app instead.") }
            if source == .appleMusic { return L("Apple Music is not available for this app yet") + " (" + error.localizedDescription + ")" }
            return L("Import failed. Check the network and try again.")
        }
    }
}

/// The Apple Music library of the Apple ID signed in on this Apple TV.
enum AppleMusicLibrary {
    static let trackLimit = 3000

    static func collections() async throws -> [MusicImportCollection] {
        let status = await MusicAuthorization.request()
        guard status == .authorized else { throw MusicImportError.notAuthorized }
        var result: [MusicImportCollection] = []
        do {
            let songs = try await tracks(path: "/v1/me/library/songs")
            if !songs.isEmpty { result.append(MusicImportCollection(name: nil, tracks: songs)) }
            for (id, name) in try await playlists() {
                let items = try await tracks(path: "/v1/me/library/playlists/" + id + "/tracks")
                if !items.isEmpty { result.append(MusicImportCollection(name: name, tracks: items)) }
            }
        } catch let error as MusicDataRequest.Error {
            print("[AppleMusicImport] request error", error.status, error.code, error.title, error.detailText)
            if error.status == 401 || error.status == 403 { throw MusicImportError.appleMusicNoSubscription }
            throw MusicImportError.appleMusicRequest("\(error.status) \(error.title)")
        } catch let error as MusicTokenRequestError {
            print("[AppleMusicImport] token error", error)
            switch error {
            case .developerTokenRequestFailed: throw MusicImportError.appleMusicServiceOff
            case .userNotSignedIn: throw MusicImportError.appleMusicNotSignedIn
            case .privacyAcknowledgementRequired: throw MusicImportError.appleMusicPrivacy
            case .userTokenRequestFailed, .userTokenRevoked: throw MusicImportError.appleMusicNoSubscription
            case .permissionDenied: throw MusicImportError.notAuthorized
            default: throw MusicImportError.appleMusicRequest(String(describing: error))
            }
        }
        return result
    }

    /// Metadata-only import; use library identifiers for membership and ratings.
    static func catalog() async throws -> MusicCatalog.Payload {
        guard await MusicAuthorization.request() == .authorized else { throw MusicImportError.notAuthorized }
        var albums: [String: MusicCatalog.Album] = [:]
        var songs: [String: MusicCatalog.Track] = [:]
        var albumOrder: [String] = [], songOrder: [String] = []
        var albumByName: [String: String] = [:]
        var playlists: [MusicCatalog.Playlist] = []
        func attributes(_ row: [String: Any]) -> [String: Any] { row["attributes"] as? [String: Any] ?? [:] }
        func addSong(_ row: [String: Any], album override: String? = nil) -> String? {
            guard let id = row["id"] as? String else { return nil }
            let a = attributes(row)
            guard let title = a["name"] as? String, !title.isEmpty else { return nil }
            if songs[id] == nil { songOrder.append(id) }
            let related = ((row["relationships"] as? [String: Any])?["albums"] as? [String: Any])?["data"] as? [[String: Any]]
            var album = override ?? songs[id]?.album ?? related?.first?["id"] as? String
            if album.flatMap({ albums[$0] }) == nil {
                let title = a["albumName"] as? String ?? ""
                let artist = a["artistName"] as? String ?? ""
                if !title.isEmpty {
                    let match = albumByName[MusicCatalog.key(title, artist)]
                    let key = match ?? MusicCatalog.identifier("apple-album", MusicCatalog.key(title, artist))
                    if albums[key] == nil {
                        albums[key] = .init(id: key, title: title, artist: artist, year: nil, tracks: [])
                        albumOrder.append(key)
                        albumByName[MusicCatalog.key(title, artist)] = key
                    }
                    album = key
                } else { album = nil }
            }
            songs[id] = .init(id: id, title: title, artist: a["artistName"] as? String ?? "",
                              album: album, duration: (a["durationInMillis"] as? NSNumber).map { $0.doubleValue / 1000 },
                              number: (a["trackNumber"] as? NSNumber)?.intValue, loved: songs[id]?.loved ?? false)
            return id
        }
        let albumRows = try await allRows("/v1/me/library/albums?limit=100")
        for row in albumRows {
            guard let id = row["id"] as? String else { continue }
            let a = attributes(row)
            guard let title = a["name"] as? String else { continue }
            if albums[id] == nil { albumOrder.append(id) }
            albumByName[MusicCatalog.key(title, a["artistName"] as? String ?? "")] = id
            albums[id] = .init(id: id, title: title, artist: a["artistName"] as? String ?? "",
                               year: (a["releaseDate"] as? String).flatMap { Int($0.prefix(4)) }, tracks: [])
        }
        for row in try await allRows("/v1/me/library/songs?limit=100&include=albums") { _ = addSong(row) }
        for row in try await allRows("/v1/me/library/playlists?limit=100") {
            guard let id = row["id"] as? String, let name = attributes(row)["name"] as? String else { continue }
            let tracks = try await allRows("/v1/me/library/playlists/" + id + "/tracks?limit=100")
            playlists.append(.init(id: id, name: name, tracks: tracks.compactMap { addSong($0) }))
        }
        let groups = [("library-songs", songOrder.filter { $0.hasPrefix("i.") }),
                      ("songs", songOrder.filter { !$0.hasPrefix("i.") })]
        for (resource, group) in groups {
            for start in stride(from: 0, to: group.count, by: 100) {
                let ids = group[start..<min(start + 100, group.count)].joined(separator: ",")
                let rows = try await allRows("/v1/me/ratings/" + resource + "?ids=" + ids)
                for row in rows {
                    guard let id = row["id"] as? String, (attributes(row)["value"] as? NSNumber)?.intValue == 1 else { continue }
                    songs[id]?.loved = true
                }
            }
        }
        for id in songOrder {
            if let album = songs[id]?.album { albums[album]?.tracks.append(id) }
        }
        return .init(albums: albumOrder.compactMap { albums[$0] }, tracks: songOrder.compactMap { songs[$0] }, playlists: playlists)
    }
    private static func allRows(_ path: String) async throws -> [[String: Any]] {
        var next: String? = path
        var rows: [[String: Any]] = []
        var seen = Set<String>()
        while let current = next {
            try Task.checkCancellation()
            guard seen.insert(current).inserted else { throw MusicImportError.appleMusicRequest("Repeated page") }
            let response = try await page(current)
            rows += response["data"] as? [[String: Any]] ?? []
            next = response["next"] as? String
        }
        return rows
    }

    private static func page(_ path: String) async throws -> [String: Any] {
        guard let url = URL(string: "https://api.music.apple.com" + path) else { throw URLError(.badURL) }
        let response = try await MusicDataRequest(urlRequest: URLRequest(url: url)).response()
        return (try JSONSerialization.jsonObject(with: response.data) as? [String: Any]) ?? [:]
    }

    private static func tracks(path: String) async throws -> [MusicImportTrack] {
        var next: String? = path + "?limit=100"
        var tracks: [MusicImportTrack] = []
        while let current = next, tracks.count < trackLimit {
            try Task.checkCancellation()
            let json = try await page(current)
            for row in (json["data"] as? [[String: Any]]) ?? [] {
                guard let attributes = row["attributes"] as? [String: Any],
                      let title = attributes["name"] as? String, let artist = attributes["artistName"] as? String else { continue }
                let ms = (attributes["durationInMillis"] as? NSNumber)?.doubleValue
                tracks.append(MusicImportTrack(title: title, artist: MusicImportCSV.primaryArtist(artist),
                                               album: attributes["albumName"] as? String, duration: ms.map { $0 / 1000 }))
            }
            next = json["next"] as? String
        }
        return tracks
    }

    private static func playlists() async throws -> [(String, String)] {
        var next: String? = "/v1/me/library/playlists?limit=100"
        var result: [(String, String)] = []
        while let current = next {
            let json = try await page(current)
            for row in (json["data"] as? [[String: Any]]) ?? [] {
                guard let id = row["id"] as? String,
                      let name = (row["attributes"] as? [String: Any])?["name"] as? String else { continue }
                result.append((id, name))
            }
            next = json["next"] as? String
        }
        return result
    }
}
