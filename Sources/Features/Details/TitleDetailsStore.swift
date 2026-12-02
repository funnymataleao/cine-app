import SwiftUI

@MainActor final class TitleDetailsStore: ObservableObject {
    @Published private(set) var details: [String: TitleDetails] = [:]
    @Published private(set) var episodes: [String: [TitleDetails.Episode]] = [:]
    @Published private(set) var unavailableTitles: Set<String> = []
    private var pending: Set<String> = []
    private var pendingSeasons: Set<String> = []
    private(set) var loadCount = 0
    private static var instances: [String: TitleDetailsStore] = [:]
    static func shared(language: AppLanguage, fixtures: Bool) -> TitleDetailsStore {
        let key = language.rawValue + ":" + String(fixtures)
        if let store = instances[key] { return store }
        let store = TitleDetailsStore(language: language, fixtures: fixtures)
        instances[key] = store
        return store
    }
    let language: AppLanguage
    let fixtures: Bool

    init(language: AppLanguage, fixtures: Bool) { self.language = language; self.fixtures = fixtures }
    static func fixture<T: Decodable>(_ name: String, as type: T.Type) -> T? {
        guard let url = Bundle.main.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }
    func load(_ title: Title) async {
        guard details[title.id] == nil, pending.insert(title.id).inserted else { return }
        defer { pending.remove(title.id) }
        loadCount += 1
        var result: TitleDetails
        if fixtures {
            guard let record = Self.fixture(title.kind == .movie ? "c5-movie" : "c5-tv", as: TMDBFullRecord.self) else { return }
            result = record.details(for: title, language: language)
            result.title = title
            if title.kind == .tv { result.title.seasons = result.seasons.count }
            let catalog = HomeFixtures.titles(language: language)
            result.related = catalog.filter { $0.id != title.id }.prefix(8).map { $0 }
            result.cast = result.cast.enumerated().map { index, person in
                .init(id: person.id, name: person.name, role: person.role, photo: person.photo == nil ? nil : Bundle.main.url(forResource: "fixture-poster-\(index + 1)", withExtension: "png", subdirectory: "Fixtures"))
            }
            result.videos = result.videos.map { video in
                .init(id: video.id, name: video.name, thumbnail: title.backdropURL, url: Bundle.main.url(forResource: "c5-trailer-" + String(video.id.split(separator: "-").last ?? "1"), withExtension: "mp4", subdirectory: "Fixtures"))
            }
        } else {
            guard let loaded = try? await TMDBClient(language: language).fullDetails(title) else {
                if !Task.isCancelled { unavailableTitles.insert(title.id) }
                return
            }
            result = loaded
        }
        unavailableTitles.remove(title.id)
        details[title.id] = result
    }
    private var resolvedTitles: Set<String> = []
    private var sectionTasks: [String: Task<TitleDetails?, Never>] = [:]

    func prepareSections(_ title: Title) async -> TitleDetails? {
        if resolvedTitles.contains(title.id) { return details[title.id] }
        if let task = sectionTasks[title.id] { return await task.value }
        let task = Task { @MainActor [self] () -> TitleDetails? in
            // load() may already be running in neighbor prefetch.
            while pending.contains(title.id) {
                try? await Task.sleep(for: .milliseconds(50))
            }
            await load(title)
            guard var result = details[title.id] else { return nil }
            if !fixtures {
                // Resolve in parallel, preserve catalog order, and publish once.
                let candidates = result.videos
                let urls = await withTaskGroup(of: (Int, URL?).self, returning: [Int: URL].self) { group in
                    for (i, video) in candidates.enumerated() {
                        group.addTask {
                            guard let url = await TrailerResolver.shared.resolve(youTubeKey: video.id),
                                  await TrailerResolver.shared.isLandscape(url) else { return (i, nil) }
                            return (i, url)
                        }
                    }
                    var urls: [Int: URL] = [:]
                    for await (i, url) in group { if let url { urls[i] = url } }
                    return urls
                }
                for i in result.videos.indices { result.videos[i].url = urls[i] }
                result.videos.removeAll { $0.url == nil }
            }
            details[title.id] = result
            resolvedTitles.insert(title.id)
            return result
        }
        sectionTasks[title.id] = task
        let result = await task.value
        sectionTasks[title.id] = nil
        return result
    }
    func resolveVideos(_ title: Title) async {
        _ = await prepareSections(title)
    }
    func prefetch(_ titles: [Title], displayScale: CGFloat) async {
        await withTaskGroup(of: Void.self) { group in
            for title in titles {
                group.addTask { @MainActor in
                    async let detail: Void = self.load(title)
                    if let url = title.backdropURL { _ = await RemoteImageCache.shared.image(url.tmdbImage(size: "w1280"), maxPixel: 1920) }
                    await detail
                    while self.pending.contains(title.id) && !Task.isCancelled {
                        try? await Task.sleep(for: .milliseconds(50))
                    }
                    guard !Task.isCancelled else { return }
                    let enriched = self.details[title.id]?.title ?? title
                    if let url = enriched.logoURL ?? title.logoURL {
                        let size = HeroCarousel.logoSize(aspect: enriched.logoAspect ?? title.logoAspect)
                        _ = await RemoteImageCache.shared.image(url, maxPixel: max(size.width, size.height) * displayScale)
                    }
                }
            }
        }
    }
    func season(_ title: Title, number: Int) async {
        let key = title.id + ":\(number)"
        guard episodes[key] == nil, pendingSeasons.insert(key).inserted else { return }
        defer { pendingSeasons.remove(key) }
        if fixtures {
            episodes[key] = Self.fixture("c5-season-\(number)", as: TMDBSeasonRecord.self)?.episodes.map(\.domain)
        } else {
            episodes[key] = try? await TMDBClient(language: language).season(title.tmdbID, number)
        }
    }
}
