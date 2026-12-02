import Foundation

/// One row of a user-arranged feed: which shelf, and whether it is shown.
struct ShelfEntry: Codable, Hashable, Identifiable {
    let id: String
    var enabled: Bool
}

/// Per-profile order and visibility of the Home shelves.
enum HomeShelfPreferences {
    static let revisionKey = "cine.homeShelves.revision"
    static func key(_ profileID: UUID) -> String { "cine.homeShelves." + profileID.uuidString }

    /// Catalog order: cinema releases go to the end of the feed.
    static var catalog: [HomeShelf] {
        HomeShelf.all.filter { !["theaters", "upcoming"].contains($0.id) }
            + HomeShelf.all.filter { ["theaters", "upcoming"].contains($0.id) }
    }

    static func entries(_ profileID: UUID, defaults: UserDefaults = .standard) -> [ShelfEntry] {
        ShelfOrder.merge(saved: ShelfOrder.load(key(profileID), defaults: defaults),
                         catalog: catalog.map(\.id))
    }

    static func save(_ entries: [ShelfEntry], profileID: UUID, defaults: UserDefaults = .standard) {
        ShelfOrder.save(entries, key: key(profileID), defaults: defaults)
        defaults.set(defaults.integer(forKey: revisionKey) &+ 1, forKey: revisionKey)
    }

    static func reset(_ profileID: UUID, defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: key(profileID))
        defaults.set(defaults.integer(forKey: revisionKey) &+ 1, forKey: revisionKey)
    }

    nonisolated(unsafe) private static var cache: (key: String, value: [HomeShelf])?

    /// Shown shelves in the user's order. Cheap: cached per profile and revision.
    static func shelves(_ profileID: UUID, revision: Int) -> [HomeShelf] {
        let cacheKey = profileID.uuidString + ":" + String(revision)
        if let cache, cache.key == cacheKey { return cache.value }
        let byID = Dictionary(uniqueKeysWithValues: catalog.map { ($0.id, $0) })
        let value = entries(profileID).filter(\.enabled).compactMap { byID[$0.id] }
        cache = (cacheKey, value)
        return value
    }
}

enum ShelfOrder {
    static func load(_ key: String, defaults: UserDefaults = .standard) -> [ShelfEntry]? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode([ShelfEntry].self, from: data)
    }

    static func save(_ entries: [ShelfEntry], key: String, defaults: UserDefaults = .standard) {
        defaults.set(try? JSONEncoder().encode(entries), forKey: key)
    }

    /// Saved order first (unknown ids dropped), then shelves added to the catalog
    /// since, shown by default. With nothing saved: the whole catalog, all shown.
    static func merge(saved: [ShelfEntry]?, catalog: [String], disabledByDefault: Set<String> = []) -> [ShelfEntry] {
        let known = Set(catalog)
        var seen = Set<String>()
        var result = (saved ?? []).filter { known.contains($0.id) && seen.insert($0.id).inserted }
        for id in catalog where !seen.contains(id) {
            result.append(ShelfEntry(id: id, enabled: !disabledByDefault.contains(id)))
        }
        return result
    }
}
