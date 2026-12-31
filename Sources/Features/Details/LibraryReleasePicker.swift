import SwiftUI

struct ManagedRelease: Identifiable {
    let guid: String
    let indexerID: Int
    let name: String
    let quality: String
    let size: Int64?
    let seeders: Int?
    let leechers: Int?
    let approved: Bool
    let rejections: [String]
    let indexer: String
    let languages: [String]
    let fullSeason: Bool
    let episodes: [Int]
    let info: ReleaseInfo
    static func blockedByStorage(_ reasons: [String]) -> Bool {
        reasons.contains { reason in
            let text = reason.lowercased()
            return text.contains("exceed available disk space") || text.contains("not enough free space")
                || text.contains("insufficient disk space")
        }
    }

    var id: String { String(indexerID) + ":" + guid }
    init?(_ value: [String: Any]) {
        guard let guid = value["guid"] as? String, !guid.isEmpty,
              let indexerID = value["indexerId"] as? Int,
              let name = value["title"] as? String, !name.isEmpty,
              (value["protocol"] as? String)?.lowercased() == "torrent" else { return nil }
        self.guid = guid
        self.indexerID = indexerID
        self.name = name
        quality = ((value["quality"] as? [String: Any])?["quality"] as? [String: Any])?["name"] as? String ?? ""
        size = (value["size"] as? NSNumber)?.int64Value
        seeders = value["seeders"] as? Int
        leechers = value["leechers"] as? Int
        approved = value["approved"] as? Bool ?? false
        rejections = (value["rejections"] as? [String] ?? []).filter { !$0.isEmpty }
        indexer = value["indexer"] as? String ?? ""
        languages = (value["languages"] as? [[String: Any]] ?? [])
            .compactMap { $0["name"] as? String }.filter { !$0.isEmpty && $0 != "Unknown" }
        fullSeason = value["fullSeason"] as? Bool ?? false
        episodes = (value["episodeNumbers"] as? [Int] ?? []).filter { $0 > 0 }
        info = ReleaseInfo(name + " " + quality)
    }
}

/// A successful grab can precede Lidarr's first queue snapshot. Share its
/// album ID across the album page and the long-press menu.
@MainActor @Observable final class MusicDownloads {
    static let shared = MusicDownloads()
    struct Ticket: Equatable {
        let id: Int
        let date = Date()
    }
    struct ObservationID: Equatable {
        let item: String?
        let ticket: Ticket?
        let picking: Bool
    }

    func observationID(_ item: MusicItem?, picking: Bool) -> ObservationID {
        ObservationID(item: item?.id, ticket: ticket(item), picking: picking)
    }

    private var tickets: [String: Ticket] = [:]

    private func key(_ item: MusicItem, address: String) -> String {
        MusicCatalog.key(address, MusicCatalogMatch.artist(item), MusicLibraryManager.albumTitle(item) ?? item.title,
                         item.kind == .single ? "single" : "album")
    }

    func queued(_ item: MusicItem, id: Int, address: String) {
        tickets = tickets.filter { Date().timeIntervalSince($0.value.date) < 86400 }
        tickets[key(item, address: address)] = Ticket(id: id)
    }

    private func ticket(_ item: MusicItem?) -> Ticket? {
        guard let item, let manager = MusicLibraryManager.configured else { return nil }
        return tickets[key(item, address: manager.client.address)]
    }

    func observe(_ item: MusicItem, update: (LibraryState) -> Void) async {
        guard let manager = MusicLibraryManager.configured else { return }
        let pending = ticket(item)
        var lastActive = pending?.date
        var id = pending?.id
        if let pending, Date().timeIntervalSince(pending.date) < 60 { update(.queued) }
        while !Task.isCancelled {
            do {
                if id == nil { id = try await manager.localID(item) }
                guard let id else { return }
                let state = try await manager.state(albumID: id)
                try Task.checkCancellation()
                switch state {
                case .queued, .downloading, .importing:
                    lastActive = Date()
                    update(state)
                case .absent where lastActive.map({ Date().timeIntervalSince($0) < 60 }) == true:
                    // Keep the last state as the queue appears or hands off to import.
                    break
                default:
                    update(state)
                    return
                }
            } catch {
                guard !Task.isCancelled, lastActive != nil else { return }
            }
            do { try await Task.sleep(for: .seconds(4)) } catch { return }
        }
    }
}

enum LidarrReleaseSearch {
    static func needsDuration(_ releases: [ManagedRelease]) -> Bool {
        guard !releases.contains(where: \.approved) else { return false }
        return releases.contains { release in
            release.rejections.contains { reason in
                let text = reason.lowercased()
                return text.contains("album duration") || text.contains("unable to validate size until")
            }
        }
    }

    static func message(_ releases: [ManagedRelease]) -> String {
        if releases.isEmpty { return L("No releases found") }
        if releases.contains(where: \.approved) { return L("Music Release Preferences exclude every approved release.") }
        if needsDuration(releases) { return L("Lidarr is still checking the album. Try again shortly.") }
        let reasons = releases.flatMap(\.rejections)
        if ManagedRelease.blockedByStorage(reasons) { return L("Not enough space on the music server.") }
        if !reasons.isEmpty && reasons.allSatisfy({ $0.localizedCaseInsensitiveContains("wrong album") }) {
            return L("Only other albums were found.")
        }
        return L("No releases match the current Lidarr settings.")
    }

    // Lidarr registers the album before its background refresh fills in the
    // duration. Poll only that album and retry the read-only search at most once.
    static func load(duration: Int?, readDuration: () async throws -> Int,
                     search: () async throws -> [ManagedRelease],
                     pause: () async throws -> Void = { try await Task.sleep(for: .seconds(1)) }) async throws -> [ManagedRelease] {
        var remaining = 8
        func waitForDuration() async throws -> Bool {
            while remaining > 0 {
                try Task.checkCancellation()
                remaining -= 1
                try await pause()
                if try await readDuration() > 0 { return true }
            }
            return false
        }
        if let duration, duration <= 0 { _ = try await waitForDuration() }
        try Task.checkCancellation()
        let first = try await search()
        guard needsDuration(first), try await waitForDuration() else { return first }
        try Task.checkCancellation()
        return try await search()
    }
}

enum MusicReleasePreferences {
    static let formatsKey = "cine.music.release.formats"
    static let maxSizeKey = "cine.music.release.maxMB"
    static let formats = ["FLAC", "MP3"]
    static let limits = [0, 100, 250, 500, 1000, 2000, 5000]
    static func selected(_ raw: String) -> Set<String> {
        Set(raw.split(separator: ",").map(String.init)).intersection(formats)
    }
    static func matches(_ release: ManagedRelease, formats: Set<String>, maxMB: Int) -> Bool {
        let quality = (release.quality + " " + release.name).uppercased()
        guard formats.contains(where: { quality.contains($0) }) else { return false }
        if maxMB > 0 {
            guard let size = release.size, size >= 0, size <= Int64(maxMB) * 1_000_000 else { return false }
        }
        return true
    }
}

struct MusicReleaseSettings: View {
    @AppStorage(MusicReleasePreferences.formatsKey) private var raw = "FLAC,MP3"
    @AppStorage(MusicReleasePreferences.maxSizeKey) private var maxMB = 0

    var body: some View {
        SettingsLayout(title: L("Music Release Preferences")) {
            SettingsSection(title: L("Audio Format")) {
                ForEach(MusicReleasePreferences.formats, id: \.self) { format in
                    SettingsRow(title: format, checkmark: MusicReleasePreferences.selected(raw).contains(format)) {
                        var selection = MusicReleasePreferences.selected(raw)
                        if selection.contains(format) {
                            if selection.count > 1 { selection.remove(format) }
                        } else { selection.insert(format) }
                        raw = selection.sorted().joined(separator: ",")
                    }
                }
            }
            SettingsSection(title: L("Maximum Release Size")) {
                ForEach(MusicReleasePreferences.limits, id: \.self) { limit in
                    SettingsRow(title: limit == 0 ? L("No limit") : "\(limit) MB", checkmark: maxMB == limit) { maxMB = limit }
                }
            }
            Text(L("Choose FLAC, MP3 or both. The size limit applies to the whole release, not to an individual track. Your Lidarr quality profile also applies.")).font(.callout).foregroundStyle(.secondary).padding(24)
        }
    }
}

struct LibraryReleasePicker: View {
    enum Target {
        case video(Title)
        case music(MusicItem)
        var name: String {
            switch self { case .video(let title): title.name; case .music(let item): MusicLibraryManager.albumTitle(item) ?? item.title }
        }
        var manager: ServerKind {
            switch self { case .video(let title): title.kind == .movie ? .radarr : .sonarr; case .music: .lidarr }
        }
    }
    let target: Target
    var onQueued: () -> Void = {}
    @Environment(\.dismiss) private var dismiss
    @State private var itemID: Int?
    @State private var seasons: [Int] = []
    @State private var selectedSeason: Int?
    @State private var releases: [ManagedRelease] = []
    @State private var selected: ManagedRelease?
    @State private var working = false
    @State private var error: String?
    @State private var repairAddress: String?
    @State private var queued = false
    @State private var attempted = false
    @State private var job: Task<Void, Never>?
    @AppStorage(MusicReleasePreferences.formatsKey) private var formats = "FLAC,MP3"
    @AppStorage(MusicReleasePreferences.maxSizeKey) private var maxMB = 0
    @FocusState private var focus: String?
    private var client: ArrClient? { ArrClient.configured(target.manager) }
    private var filtered: [ManagedRelease] {
        let allowed = releases.filter(\.approved)
        guard target.manager == .lidarr else { return allowed }
        return allowed.filter { MusicReleasePreferences.matches($0, formats: MusicReleasePreferences.selected(formats), maxMB: maxMB) }
    }
    private var rejectionReasons: [String] {
        let counts = Dictionary(grouping: releases.flatMap(\.rejections), by: { $0 }).mapValues(\.count)
        return counts.keys.sorted {
            let left = counts[$0, default: 0]
            let right = counts[$1, default: 0]
            return left == right ? $0 < $1 : left > right
        }
    }

    var body: some View {
        if case .music(let album) = target { musicBody(album) } else { videoBody }
    }

    private var videoBody: some View {
        ZStack {
            Color.black.opacity(0.4).ignoresSafeArea()
            VStack(alignment: .leading, spacing: 22) {
                Text(L("Add to Library")).font(.title2.bold())
                Text(target.name).font(.headline).foregroundStyle(.secondary).lineLimit(1)
                content
            }
            .padding(44).frame(width: 1030)
            .glassEffect(.regular, in: .rect(cornerRadius: 48, style: .continuous))
            .focusSection()
        }
        .environment(\.colorScheme, .dark)
        .accessibilityAddTraits(.isModal)
        .onDisappear { job?.cancel() }
        .onExitCommand { if selected != nil { selected = nil } else { dismiss() } }
        .presentationBackground(.ultraThinMaterial)
    }

    @ViewBuilder private var content: some View {
        if queued {
            Label(L("In queue"), systemImage: "checkmark.circle").font(.headline)
            QualityRow(title: L("OK"), icon: "checkmark") { dismiss() }
        } else if working {
            HStack { ProgressView(); Text(L("Checking…")) }
            QualityRow(title: L("Cancel"), icon: "xmark") { dismiss() }
        } else if let selected {
            Text(selected.name).font(.callout).lineLimit(3)
            Text(L("Confirm that you have permission to download this release. The server will receive the selected version.")).font(.callout).foregroundStyle(.secondary)
            QualityRow(title: L("Add to Library"), icon: "arrow.down.to.line") { submit(selected) }.focused($focus, equals: "confirm")
            QualityRow(title: L("Cancel"), icon: "xmark") { self.selected = nil }
        } else if let error {
            Text(error).font(.callout).foregroundStyle(.secondary)
            if let repairAddress {
                QualityRow(title: String(format: L(target.manager == .lidarr ? "Connect Lidarr to %@" : "Connect Radarr to %@"), repairAddress), icon: "network") {
                    reconnect(repairAddress)
                }
            }
            QualityRow(title: L("Try Again"), icon: "arrow.clockwise") { begin() }
            QualityRow(title: L("Cancel"), icon: "xmark") { dismiss() }
        } else if client == nil {
            IntegrationGuideCard(title: target.manager.title, instructions: target.manager.setupInstructions, documentation: target.manager.documentation)
            QualityRow(title: L("OK"), icon: "checkmark") { dismiss() }
        } else if !attempted {
            Text(L("Only use media you own or are authorized to download. Choosing a release creates a library entry if needed, without starting an automatic download.")).font(.callout).foregroundStyle(.secondary)
            QualityRow(title: L("Choose a release"), icon: "list.bullet") { begin() }
            QualityRow(title: L("Cancel"), icon: "xmark") { dismiss() }
        } else if target.manager == .sonarr && selectedSeason == nil {
            scrollingRows(count: seasons.count, rowHeight: 100) {
                ForEach(seasons, id: \.self) { season in
                    QualityRow(title: String(format: L("Season %d"), season)) { selectedSeason = season; search() }
                }
            }
            QualityRow(title: L("Cancel"), icon: "xmark") { dismiss() }
        } else {
            let visible = filtered
            if visible.isEmpty {
                emptyResults
            } else {
                Text(L("Sorted by resolution, then seeders")).font(.caption).foregroundStyle(.secondary)
                scrollingRows(count: visible.count, rowHeight: 128) {
                    ForEach(visible) { release in
                        QualityRow(title: headline(release), detail: detail(release), icon: "arrow.down.to.line",
                                   caption: release.name) { selected = release; focus = "confirm" }
                    }
                }
            }
            if target.manager == .sonarr {
                QualityRow(title: L("Back"), icon: "chevron.left") { selectedSeason = nil; releases = [] }
            }
            QualityRow(title: L("Cancel"), icon: "xmark") { dismiss() }
        }
    }

    private func scrollingRows<Rows: View>(count: Int, rowHeight: CGFloat, @ViewBuilder rows: () -> Rows) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 8, content: rows)
                .padding(.horizontal, 20)
                .padding(.vertical, 22)
        }
        .frame(height: min(CGFloat(count) * rowHeight + 44, 430))
    }

    @ViewBuilder private var emptyResults: some View {
        if releases.isEmpty {
            Text(String(format: L("%@ returned no releases."), target.manager.title)).foregroundStyle(.secondary)
        } else if releases.contains(where: \.approved) {
            Text(L("Music Release Preferences exclude every approved release.")).foregroundStyle(.secondary)
        } else if target.manager == .radarr {
            Text(L("Added to Radarr")).font(.headline)
            if ManagedRelease.blockedByStorage(rejectionReasons) {
                Text(L("Not enough space on the Radarr server. Free up space and try again."))
            } else {
                Text(L("No releases match the current Radarr settings."))
            }
        } else {
            Text(String(format: L("%@ rejected every release found (%ld)."), target.manager.title, releases.count))
                .foregroundStyle(.secondary)
            ForEach(Array(rejectionReasons.prefix(3)), id: \.self) { reason in
                Text(reason).font(.callout).foregroundStyle(.secondary).lineLimit(2)
            }
        }
        QualityRow(title: L("Try Again"), icon: "arrow.clockwise") { search() }
    }

    private func headline(_ release: ManagedRelease) -> String {
        var labels = [release.quality]
        if target.manager == .sonarr {
            if release.fullSeason || release.info.wholeSeason { labels.append(L("Full season")) }
            else if !release.episodes.isEmpty {
                let episodes = Array(Set(release.episodes)).sorted()
                if let first = episodes.first, let last = episodes.last, last - first + 1 == episodes.count, first != last {
                    labels.append(String(format: "E%02d–E%02d", first, last))
                } else {
                    labels.append(episodes.prefix(5).map { String(format: "E%02d", $0) }.joined(separator: " ") + (episodes.count > 5 ? "…" : ""))
                }
            }
        }
        if release.info.hevc { labels.append("HEVC") }
        else if release.name.range(of: #"(?i)\b(?:x264|h[. ]?264|AVC)\b"#, options: .regularExpression) != nil {
            labels.append("H.264")
        }
        if release.info.dolbyVision { labels.append("Dolby Vision") }
        if release.info.hdr { labels.append("HDR") }
        let title = labels.filter { !$0.isEmpty }.joined(separator: " · ")
        return title.isEmpty ? release.name : title
    }

    private func detail(_ release: ManagedRelease) -> String {
        let audio = release.languages.isEmpty ? (release.info.audioLabel ?? "") : release.languages.joined(separator: ", ")
        return [audio, release.size.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "",
                release.seeders.map { String(format: L("%d seeders"), $0) } ?? "",
                release.leechers.map { "↓ " + String($0) } ?? "", release.indexer]
            .filter { !$0.isEmpty }.joined(separator: " · ")
    }
    private func reconnect(_ address: String) {
        guard !working else { return }
        working = true
        job = Task { @MainActor in
            defer { working = false }
            do {
                try await LibraryAutoConnect.reconnect(target.manager, to: address)
                repairAddress = nil
                error = nil
                attempted = false
                itemID = nil
                releases = []
            } catch is CancellationError {} catch {
                self.error = LibraryAutoConnect.failureMessage(error)
            }
        }
    }

    private func fail(_ value: Error) {
        repairAddress = (value as? TorrentFailure) == .unavailable
            ? LibraryAutoConnect.repairAddress(target.manager) : nil
        error = (value as? LibraryFailure)?.message ?? (value as? TorrentFailure)?.message ?? L("Server is not responding")
    }
    private func begin() {
        guard let client, !working else { return }
        working = true; error = nil; selected = nil
        job = Task { @MainActor in
            defer { working = false }
            do {
                let item: [String: Any]
                switch target {
                case .video(let title): item = try await client.prepare(title)
                case .music(let music): item = try await MusicLibraryManager(client: client).prepare(music)
                }
                guard let id = item["id"] as? Int, id > 0 else { throw TorrentFailure.invalidResponse }
                try Task.checkCancellation()
                itemID = id; attempted = true
                if target.manager == .sonarr {
                    seasons = (item["seasons"] as? [[String: Any]] ?? []).compactMap { $0["seasonNumber"] as? Int }.filter { $0 > 0 }.sorted()
                    if seasons.isEmpty { throw LibraryFailure.notFound }
                    selectedSeason = nil
                } else { try await fetch(client, id: id, duration: item["duration"] as? Int) }
            } catch is CancellationError {} catch { fail(error) }
        }
    }
    private func fetch(_ client: ArrClient, id: Int, duration: Int? = nil) async throws {
        let key = target.manager == .radarr ? "movieId" : target.manager == .sonarr ? "seriesId" : "albumId"
        var query = [URLQueryItem(name: key, value: String(id))]
        if let selectedSeason { query.append(.init(name: "seasonNumber", value: String(selectedSeason))) }
        func requestReleases() async throws -> [ManagedRelease] {
            guard let result = try await client.request(client.api + "release", query: query) as? [[String: Any]] else {
                throw TorrentFailure.invalidResponse
            }
            var seen = Set<String>()
            return result.compactMap(ManagedRelease.init).filter { seen.insert($0.id).inserted }
        }
        let results: [ManagedRelease]
        if client.kind == .lidarr {
            results = try await LidarrReleaseSearch.load(duration: duration, readDuration: {
                let album = try await client.request("api/v1/album/\(id)") as? [String: Any]
                return album?["duration"] as? Int ?? 0
            }, search: requestReleases)
        } else {
            results = try await requestReleases()
        }
        try Task.checkCancellation()
        releases = results.sorted {
            if $0.info.resolution != $1.info.resolution { return $0.info.resolution > $1.info.resolution }
            if $0.seeders != $1.seeders { return ($0.seeders ?? -1) > ($1.seeders ?? -1) }
            return $0.id < $1.id
        }
    }
    private func search() {
        guard let client, let itemID, !working else { return }
        working = true; error = nil
        job = Task { @MainActor in
            defer { working = false }
            do { try await fetch(client, id: itemID) }
            catch is CancellationError {} catch { fail(error) }
        }
    }
    private func submit(_ release: ManagedRelease) {
        guard let client, !working, release.approved else { return }
        working = true; error = nil
        job = Task { @MainActor in
            defer { working = false }
            do {
                _ = try await client.checkedRoot()
                try Task.checkCancellation()
                _ = try await client.request(client.api + "release", method: "POST", body: ["guid": release.guid, "indexerId": release.indexerID])
                if case .music(let item) = target, let itemID {
                    MusicDownloads.shared.queued(item, id: itemID, address: client.address)
                }
                queued = true; selected = nil; onQueued()
            } catch is CancellationError {} catch { selected = nil; fail(error) }
        }
    }

    // MARK: Music (board 10): one row per quality, best variant marked, one press queues it.

    private struct QualityOption: Identifiable {
        let release: ManagedRelease
        let title: String
        let detail: String
        var id: String { release.id }
    }

    private static func rank(_ release: ManagedRelease) -> Int {
        let text = (release.quality + " " + release.name).uppercased()
        if text.contains("FLAC") && (text.contains("24") || text.contains("HI-RES")) { return 0 }
        if text.contains("FLAC") || text.contains("ALAC") || text.contains("LOSSLESS") { return 1 }
        if text.contains("320") { return 2 }
        if text.contains("V0") { return 3 }
        return 4
    }

    private var musicOptions: [QualityOption] {
        let groups = Dictionary(grouping: filtered) { $0.quality.isEmpty ? $0.name : $0.quality }
        let best = groups.values.compactMap { $0.max { ($0.seeders ?? 0) < ($1.seeders ?? 0) } }
            .sorted { Self.rank($0) != Self.rank($1) ? Self.rank($0) < Self.rank($1) : ($0.seeders ?? 0) > ($1.seeders ?? 0) }
        return best.map { release in
            let upper = release.name.uppercased()
            let source = ["WEB", "CD", "VINYL"].first { upper.contains($0) }
            let size = release.size.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
            let seeds = release.seeders.map { L("%d seeders", $0) }
            return QualityOption(release: release, title: release.quality.isEmpty ? release.name : release.quality,
                                 detail: [source, size, seeds].compactMap { $0 }.joined(separator: " · "))
        }
    }

    /// Lossless with healthy seeding beats a hi-res release nobody seeds.
    private var recommendedID: String? {
        let options = musicOptions
        return (options.first { Self.rank($0.release) <= 1 && ($0.release.seeders ?? 0) >= 5 } ?? options.first)?.id
    }

    private func musicBody(_ album: MusicItem) -> some View {
        let artist = MusicCatalogMatch.artist(album)
        let year = album.subtitle.split(whereSeparator: { !$0.isNumber }).first { $0.count == 4 }.map(String.init)
        return ZStack {
            Color.black.opacity(0.35).ignoresSafeArea()
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 28) {
                    MusicArtwork(item: album, size: 240, deferOffscreen: false)
                        .frame(width: 120, height: 120)
                        .clipShape(.rect(cornerRadius: 16, style: .continuous))
                    VStack(alignment: .leading, spacing: 4) {
                        Text(L("Download to disk").uppercased())
                            .font(.system(size: 20, weight: .bold)).tracking(2.5).foregroundStyle(.secondary)
                        Marquee(target.name, active: false)
                            .font(.system(size: 38, weight: .heavy))
                        Text([artist, year].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(.system(size: 25)).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                musicContent
                    .padding(.top, 36)
                HStack(spacing: 14) {
                    Image(systemName: "folder.fill")
                    Text([L("Music"), artist, target.name + (year.map { " (\($0))" } ?? "")]
                        .filter { !$0.isEmpty }.joined(separator: " › "))
                        .lineLimit(1)
                }
                .font(.system(size: 22))
                .foregroundStyle(.secondary)
                .padding(.top, 32)
            }
            .padding(48)
            .frame(width: 960, alignment: .leading)
            .glassEffect(.regular, in: .rect(cornerRadius: 48, style: .continuous))
            .focusSection()
        }
        .environment(\.colorScheme, .dark)
        .task { if client != nil && !attempted && !working { begin() } }
        .onDisappear { job?.cancel() }
        .onExitCommand { dismiss() }
        .presentationBackground(.ultraThinMaterial)
    }

    @ViewBuilder private var musicContent: some View {
        if queued {
            Label(L("In queue"), systemImage: "checkmark.circle.fill").font(.system(size: 30, weight: .bold))
            MusicQualityRow(title: L("OK"), detail: nil, recommended: false) { dismiss() }
                .padding(.top, 16)
        } else if working && filtered.isEmpty {
            HStack(spacing: 16) { ProgressView(); Text(L("Searching torrents…")).font(.system(size: 25)) }
                .foregroundStyle(.secondary)
        } else if let error {
            Text(error).font(.system(size: 23)).foregroundStyle(.secondary)
            MusicQualityRow(title: L("Try Again"), detail: nil, recommended: false) { begin() }
                .padding(.top, 16)
        } else if client == nil {
            IntegrationGuideCard(title: target.manager.title, instructions: target.manager.setupInstructions, documentation: target.manager.documentation)
        } else {
            let options = musicOptions
            if options.isEmpty {
                Text(LidarrReleaseSearch.message(releases))
                    .font(.callout).foregroundStyle(.secondary)
                MusicQualityRow(title: L("Try Again"), detail: nil, recommended: false) { search() }
                    .padding(.top, 16)
            } else {
                Text(L("Choose a release"))
                    .font(.system(size: 23)).foregroundStyle(.tertiary)
            }
            ScrollView {
                VStack(spacing: 12) {
                    ForEach(options) { option in
                        MusicQualityRow(title: option.title, detail: option.detail, recommended: option.id == recommendedID) {
                            submit(option.release)
                        }
                        .focused($focus, equals: option.id)
                    }
                }
                .padding(.vertical, 16)
            }
            .scrollClipDisabled()
            .frame(maxHeight: 440)
            .fixedSize(horizontal: false, vertical: true)
            .defaultFocus($focus, recommendedID)
        }
    }
}

/// Board 10 row: quality, source · size · seeders, white when focused.
private struct MusicQualityRow: View {
    let title: String
    let detail: String?
    let recommended: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) { Label(title: title, detail: detail, recommended: recommended) }
            .buttonStyle(LabelOnlyButtonStyle())
            .focusEffectDisabled()
    }
    private struct Label: View {
        let title: String
        let detail: String?
        let recommended: Bool
        @Environment(\.isFocused) private var focused
        var body: some View {
            HStack(spacing: 24) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 30, weight: .bold)).lineLimit(1)
                    if let detail, !detail.isEmpty {
                        Text(detail).font(.system(size: 21))
                            .foregroundStyle(focused ? Color.black.opacity(0.62) : Color.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                if recommended {
                    Text(L("Best option").uppercased())
                        .font(.system(size: 19, weight: .bold)).tracking(1.2)
                        .padding(.horizontal, 12).padding(.vertical, 4)
                        .background((focused ? Color.black : Color.white).opacity(0.1), in: .rect(cornerRadius: 12))
                }
            }
            .foregroundStyle(focused ? Color.black : Color.primary)
            .padding(.horizontal, 32)
            .frame(height: 92)
            .frame(maxWidth: .infinity)
            .background(focused ? Color.white : Color.white.opacity(0.06), in: .rect(cornerRadius: 24, style: .continuous))
            .scaleEffect(focused ? 1.04 : 1)
            .shadow(color: .black.opacity(focused ? 0.45 : 0), radius: 22, y: 20)
            .animation(.easeOut(duration: 0.16), value: focused)
        }
    }
}
