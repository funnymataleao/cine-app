import Foundation

/// A shelf the home could show right now, in the order its source gives.
struct MusicHomeShelfRef: Equatable, Sendable {
    let key: String
    let source: MusicHomeShelfSource
    /// YouTube: true unless Quick picks / charts. CINÉ: false (seeded per profile).
    let defaultVisible: Bool
}

struct MusicHomeEntry: Equatable, Sendable {
    let key: String
    let visible: Bool
}

/// Order and visibility of the Music home shelves, per profile
/// (Settings › Music › Home page). Stored in the music profile files.
struct MusicHomeLayout: Codable, Equatable, Sendable {
    enum Mode: String, Codable, Sendable { case youtube, custom }

    struct Known: Codable, Equatable, Sendable {
        var title: String
        var source: MusicHomeShelfSource
        var hiddenByDefault = false
    }

    var mode: Mode = .youtube
    /// New or seasonal YouTube shelves appear where YouTube puts them.
    var autoNewShelves = true
    /// The saved order of the «Custom» mode (every shelf known at that time).
    var order: [String] = []
    /// Explicit switches; a missing key means the shelf's default.
    var visibility: [String: Bool] = [:]
    /// A CINÉ shelf is placed right after this shelf ("" = before the first YouTube shelf).
    var anchors: [String: String] = [:]
    /// Every personal / YouTube shelf seen so far, for the editor.
    var known: [String: Known] = [:]
    /// The last order YouTube gave (personal shelves first), unseen ones kept in place.
    var youtubeOrder: [String] = []

    // MARK: Rules

    func isNew(_ ref: MusicHomeShelfRef) -> Bool {
        ref.source != .cine && !known.isEmpty && known[ref.key] == nil
    }

    func isVisible(_ ref: MusicHomeShelfRef) -> Bool {
        if let value = visibility[ref.key] { return value }
        if isNew(ref) && !autoNewShelves { return false }
        return ref.defaultVisible
    }

    /// Every shelf in display order with its visibility. `youtube` is the
    /// current YouTube order (personal first); `cine` the CINÉ shelves.
    func arrange(youtube: [MusicHomeShelfRef], cine: [MusicHomeShelfRef]) -> [MusicHomeEntry] {
        var keys: [String]
        switch mode {
        case .youtube:
            keys = youtube.map(\.key)
        case .custom:
            let available = Set(youtube.map(\.key) + cine.map(\.key))
            var seen = Set<String>()
            keys = order.filter { available.contains($0) && seen.insert($0).inserted }
            // A YouTube shelf missing from the saved order goes right after the
            // shelf preceding it in YouTube's current order.
            var top = 0
            for (index, ref) in youtube.enumerated() where !seen.contains(ref.key) {
                let previous = youtube[..<index].reversed().first { keys.contains($0.key) }
                if let previous, let position = keys.firstIndex(of: previous.key) {
                    keys.insert(ref.key, at: position + 1)
                } else {
                    keys.insert(ref.key, at: min(top, keys.count))
                    top += 1
                }
                seen.insert(ref.key)
            }
        }
        // CINÉ shelves not placed yet follow their anchor.
        let personalCount = youtube.prefix { $0.source == .personal }.count
        var topInsert = mode == .youtube ? personalCount : keys.prefix { key in youtube.contains { $0.key == key && $0.source == .personal } }.count
        for ref in cine where !keys.contains(ref.key) {
            let anchor = anchors[ref.key] ?? ""
            if !anchor.isEmpty, let position = keys.firstIndex(of: anchor) {
                keys.insert(ref.key, at: position + 1)
            } else {
                keys.insert(ref.key, at: min(topInsert, keys.count))
                topInsert += 1
            }
        }
        let refs = Dictionary((youtube + cine).map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        return keys.compactMap { key in refs[key].map { MusicHomeEntry(key: key, visible: isVisible($0)) } }
    }

    func visibleKeys(youtube: [MusicHomeShelfRef], cine: [MusicHomeShelfRef]) -> [String] {
        arrange(youtube: youtube, cine: cine).filter(\.visible).map(\.key)
    }

    // MARK: Changes

    /// Joins a fresh YouTube order with the remembered one: shelves YouTube did
    /// not send this time stay right after the shelf they followed before.
    static func mergeOrder(old: [String], new: [String]) -> [String] {
        var result = new
        var present = Set(new)
        for (index, key) in old.enumerated() where !present.contains(key) {
            let previous = old[..<index].reversed().first { present.contains($0) }
            if let previous, let position = result.firstIndex(of: previous) { result.insert(key, at: position + 1) }
            else { result.insert(key, at: 0) }
            present.insert(key)
        }
        return result
    }

    /// Records the shelves of a fresh feed. A new shelf's fate is decided once:
    /// with automatic new shelves off it stays hidden, otherwise it takes its
    /// YouTube place (also in the saved custom order).
    mutating func remember(_ shelves: [MusicHomeShelf], cine: [MusicHomeShelfRef]) {
        let refs = shelves.map { MusicHomeShelfRef(key: $0.key, source: $0.source, defaultVisible: !$0.hiddenByDefault) }
        if mode == .custom {
            order = arrange(youtube: refs, cine: cine).map(\.key) + order.filter { key in !refs.contains { $0.key == key } && !cine.contains { $0.key == key } }
        }
        for ref in refs where isNew(ref) && !autoNewShelves { visibility[ref.key] = false }
        for shelf in shelves {
            known[shelf.key] = Known(title: shelf.title, source: shelf.source, hiddenByDefault: shelf.hiddenByDefault)
        }
        youtubeOrder = Self.mergeOrder(old: youtubeOrder, new: shelves.map(\.key))
    }

    /// The editor's list: every known shelf, current order.
    func editorEntries(cine: [MusicHomeShelfRef]) -> [MusicHomeEntry] {
        let youtube = youtubeOrder.compactMap { key in
            known[key].map { MusicHomeShelfRef(key: key, source: $0.source, defaultVisible: !$0.hiddenByDefault) }
        }
        return arrange(youtube: youtube, cine: cine)
    }

    /// Moving a shelf in the editor switches to «Custom» with the list as shown.
    mutating func move(_ key: String, by offset: Int, in entries: [MusicHomeEntry]) -> Bool {
        var keys = entries.map(\.key)
        guard let index = keys.firstIndex(of: key), keys.indices.contains(index + offset) else { return false }
        keys.swapAt(index, index + offset)
        order = keys
        mode = .custom
        // Anchors follow the list, so switching back to YouTube order keeps CINÉ shelves near.
        for (position, entry) in keys.enumerated() where entry.hasPrefix(MusicHomeShelfSource.cine.rawValue + ":") {
            anchors[entry] = keys[..<position].reversed().first { !$0.hasPrefix(MusicHomeShelfSource.cine.rawValue + ":") } ?? ""
        }
        return true
    }

    mutating func setVisible(_ key: String, _ value: Bool) {
        visibility[key] = value
    }

    /// «Restore YouTube order»: YouTube's order and switches, CINÉ shelves off.
    mutating func resetToYouTube() {
        mode = .youtube
        order = []
        anchors = [:]
        visibility = visibility.filter { $0.key.hasPrefix(MusicHomeShelfSource.cine.rawValue + ":") }.mapValues { _ in false }
    }
}

enum MusicHomeLayoutStore {
    // v2: the default order follows the YouTube Music home structure (MusicHomeStructure).
    static func key(_ profileID: UUID) -> String { "music.home.layout.v2." + profileID.uuidString }
    static let changed = Notification.Name("cine.music.homeLayoutChanged")

    static func cineKey(_ configID: String) -> String { MusicHomeShelfSource.cine.rawValue + ":" + configID }

    /// CINÉ shelves that fill the YouTube Music structure (always computed).
    static let structureKinds: [MusicShelfKind] = [.newThisWeek, .playlists, .mixes, .discoveryAlbums, .forgotten, .discoveryTracks]

    /// Extra shelves CINÉ builds itself, listed in the editor and off by
    /// default. YouTube rows, charts and the mood grid come from YouTube Music;
    /// play history is the personal «Listen again» / «Recently listened».
    static func cineShelves(_ config: [MusicShelfConfig]) -> [MusicShelfConfig] {
        config.filter { !([.youtube, .charts, .moods, .recent, .frequentAlbums] + structureKinds).contains($0.kind) }
    }

    static func cineRefs(_ config: [MusicShelfConfig]) -> [MusicHomeShelfRef] {
        cineShelves(config).map { MusicHomeShelfRef(key: cineKey($0.id), source: .cine, defaultVisible: false) }
    }

    /// The saved layout, or a new one: YouTube Music structure, CINÉ extras off.
    static func load(_ profileID: UUID, config: [MusicShelfConfig], defaults: UserDefaults = .standard) -> MusicHomeLayout {
        if let data = MusicProfileFiles.value(for: key(profileID), defaults: defaults) as? Data,
           let saved = try? JSONDecoder().decode(MusicHomeLayout.self, from: data) {
            return saved
        }
        return seeded(config)
    }

    static func seeded(_ config: [MusicShelfConfig]) -> MusicHomeLayout {
        MusicHomeLayout()
    }

    static func save(_ layout: MusicHomeLayout, profileID: UUID, defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(layout) else { return }
        MusicProfileFiles.set(data, for: key(profileID), defaults: defaults)
        NotificationCenter.default.post(name: changed, object: profileID)
    }
}
