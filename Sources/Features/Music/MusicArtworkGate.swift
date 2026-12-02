import Foundation
import Observation

/// Music never shows an album, artist or playlist without a picture.
/// When every artwork source has been tried and nothing was found (or the
/// image failed to load), the item is hidden from shelves and the library.
/// A miss expires after a few days, so a temporary outage heals by itself.
@MainActor @Observable final class MusicArtworkGate {
    static let shared = MusicArtworkGate()

    private(set) var hidden: Set<String> = []
    /// Bumped (throttled) when `hidden` grows; lists recompute on it.
    private(set) var revision = 0

    @ObservationIgnored private var dates: [String: Double]
    @ObservationIgnored private var pending: Set<String> = []
    @ObservationIgnored private var pendingFound: Set<String> = []
    @ObservationIgnored private var flush: Task<Void, Never>?
    @ObservationIgnored private var lastMove = Date.distantPast
    func noteNavigation() { lastMove = Date() }
    @ObservationIgnored private let defaults: UserDefaults
    private static let key = "music.artwork.missing.v2"
    private static let lifetime: TimeInterval = 3 * 86_400

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let now = Date().timeIntervalSince1970
        let saved = defaults.dictionary(forKey: Self.key) as? [String: Double] ?? [:]
        dates = saved.filter { now - $0.value < Self.lifetime }
        hidden = Set(dates.keys)
    }

    func isHidden(_ item: MusicItem) -> Bool { hidden.contains(item.id) }

    func visible(_ items: [MusicItem]) -> [MusicItem] {
        hidden.isEmpty ? items : items.filter { !hidden.contains($0.id) }
    }

    /// Called once all artwork sources for `item` came back empty.
    func reportMissing(_ item: MusicItem) {
        guard !item.id.isEmpty else { return }
        if pendingFound.remove(item.id) != nil { dates[item.id] = Date().timeIntervalSince1970 }
        guard !hidden.contains(item.id), !pending.contains(item.id) else { return }
        pending.insert(item.id)
        dates[item.id] = Date().timeIntervalSince1970
        scheduleFlush()
    }

    private func scheduleFlush() {
        guard flush == nil else { return }
        // Batch misses: many cards fail together and lists should not rebuild per card.
        flush = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            while !Task.isCancelled, let self, Date().timeIntervalSince(self.lastMove) < 1.5 {
                try? await Task.sleep(for: .milliseconds(250))
            }
            guard !Task.isCancelled else { return }
            self?.commit()
        }
    }

    /// Artwork turned up after all (for example the server came back).
    func reportFound(_ item: MusicItem) {
        guard hidden.contains(item.id) || pending.contains(item.id) else { return }
        pending.remove(item.id)
        dates[item.id] = nil
        if hidden.contains(item.id) { pendingFound.insert(item.id) }
        scheduleFlush()
    }

    private func commit() {
        flush = nil
        let next = hidden.union(pending).subtracting(pendingFound)
        pending.removeAll()
        pendingFound.removeAll()
        if hidden != next {
            hidden = next
            revision += 1
        }
        defaults.set(dates, forKey: Self.key)
    }
}
