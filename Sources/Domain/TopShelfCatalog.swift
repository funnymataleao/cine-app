import Foundation
import TVServices

struct TopShelfLink: Equatable, Hashable {
    let kind: TitleKind
    let tmdbID: Int

    init?(_ url: URL) {
        let parts = url.pathComponents.filter { $0 != "/" }
        guard url.scheme == "cine-showcase", url.host == "title",
              parts.count == 2, let kind = TitleKind(rawValue: parts[0]),
              let id = Int(parts[1]), id > 0 else { return nil }
        self.kind = kind
        tmdbID = id
    }
}

enum TopShelfCatalog {
    static let revisionKey = "cine.topShelf.revision"
    static let options = HeroSource.allCases.filter { $0 != .nowPlaying }

    static func key(_ profileID: UUID) -> String { "cine.topShelf.sources." + profileID.uuidString }
    static func selected(_ profileID: UUID, defaults: UserDefaults = .standard) -> [HeroSource] {
        let raw = defaults.stringArray(forKey: key(profileID))?.compactMap(HeroSource.init(rawValue:)) ?? []
        let values = raw.filter { options.contains($0) }
        return values.isEmpty ? [.trendingWeek] : values
    }

    static func updateSelection(_ sources: [HeroSource], profileID: UUID) {
        let defaults = UserDefaults.standard
        defaults.set(sources.map(\.rawValue), forKey: key(profileID))
        defaults.set(defaults.integer(forKey: revisionKey) + 1, forKey: revisionKey)
    }

    @MainActor static func refresh(profileID: UUID, language: AppLanguage) async {
        guard !ProcessInfo.processInfo.arguments.contains("-UITestFixtures") else { return }
        let sources = selected(profileID)
        let configuration = profileID.uuidString + ":" + language.rawValue + ":" + sources.map(\.rawValue).joined(separator: ",")
        // Do not display another profile's or previous category's cached posters.
        if TopShelfSnapshot.load()?.configuration != configuration {
            if TopShelfSnapshot(title: "CINÉ", items: [], configuration: configuration).save() {
                TVTopShelfContentProvider.topShelfContentDidChange()
            }
        }
        let client = TMDBClient(language: language)
        // The extension only reads the cached snapshot; all network work stays in the app.
        let lists = await withTaskGroup(of: (Int, [Title]).self, returning: [[Title]].self) { group in
            for (index, source) in sources.enumerated() {
                group.addTask { (index, (try? await client.catalog(source)) ?? []) }
            }
            var results: [(Int, [Title])] = []
            for await result in group { results.append(result) }
            return results.sorted { $0.0 < $1.0 }.map(\.1)
        }
        guard !Task.isCancelled, sources == selected(profileID) else { return }
        var items: [TopShelfSnapshot.Item] = []
        var seen = Set<String>()
        for index in 0..<(lists.map(\.count).max() ?? 0) {
            for list in lists where list.indices.contains(index) {
                let item = list[index]
                guard CatalogReleasePolicy.canPromote(item), let poster = item.posterURL,
                      poster.scheme == "https", seen.insert(item.id).inserted else { continue }
                items.append(.init(kind: item.kind.rawValue, tmdbID: item.tmdbID,
                                   name: item.name, posterURL: poster))
                if items.count == 16 { break }
            }
            if items.count == 16 { break }
        }
        guard !items.isEmpty else { return }
        let heading = sources.count == 1 ? sources[0].title : "CINÉ"
        if TopShelfSnapshot(title: heading, items: items, configuration: configuration).save() {
            TVTopShelfContentProvider.topShelfContentDidChange()
        }
    }
}
