import Foundation
import Observation
import AVFoundation
import MediaPlayer
import UIKit

protocol MusicCatalogProviding: Sendable {
    func album(_ browseId: String) async throws -> MusicCollectionPage
    func playlist(_ id: String) async throws -> MusicCollectionPage
    func artist(_ channelId: String) async throws -> MusicArtistPage
    func radio(for videoId: String, playlistId: String?) async throws -> (tracks: [MusicItem], continuation: String?)
    func radioContinuation(_ token: String) async throws -> (tracks: [MusicItem], continuation: String?)
}
extension YTMusicClient: MusicCatalogProviding {}

enum MusicRepeatMode: String, CaseIterable { case off, all, one }

@MainActor @Observable
final class MusicClock {
    fileprivate(set) var elapsed: TimeInterval = 0
}

@MainActor @Observable
final class MusicPlayer {
    static let shared = MusicPlayer(engine: AVMusicPlaybackEngine(), catalog: YTMusicClient(language: .en), systemControls: true)
    private(set) var queue: [MusicItem] = []
    private(set) var index = 0
    var current: MusicItem? { queue.indices.contains(index) ? queue[index] : nil }
    private(set) var isPlaying = false
    private(set) var isBuffering = false
    private(set) var duration: TimeInterval = 0
    private(set) var source = ""
    var repeatMode: MusicRepeatMode = .off { didSet { if oldValue != repeatMode { discardPrefetch() } } }
    var shuffle = false { didSet { if oldValue != shuffle { reorderQueue() } } }
    var autoplay = true { didSet { if autoplay { extendRadioIfNeeded() } else { cancelRadio() } } }
    private(set) var lastError: String?
    let clock = MusicClock()
    /// Per-profile «Recently played» store, set by the Music page.
    @ObservationIgnored var historyKey: String?

    @ObservationIgnored private let engine: any MusicPlaybackEngine
    @ObservationIgnored private var catalog: any MusicCatalogProviding
    @ObservationIgnored private let resolveAudio: @Sendable (String) async throws -> URL
    @ObservationIgnored private let invalidateAudio: @Sendable (String) async -> Void
    @ObservationIgnored private let systemControls: Bool
    @ObservationIgnored private var language: AppLanguage = .en
    /// Language used to match tracks in the catalog (lyrics voice sync reuses it).
    var catalogLanguage: AppLanguage { language }
    @ObservationIgnored private var orderedQueue: [MusicItem] = []
    @ObservationIgnored private var selectionTask: Task<Void, Never>?
    @ObservationIgnored private var selectionID = UUID()
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var token = UUID()
    @ObservationIgnored private var retryCount = 0
    @ObservationIgnored private var consecutiveErrors = 0
    @ObservationIgnored private var handledFailure: UUID?
    @ObservationIgnored private var loaded = false
    private(set) var actualPlaying = false
    @ObservationIgnored private var endCheck: Task<Void, Never>?
    @ObservationIgnored private var endCheckToken: UUID?
    @ObservationIgnored private var catalogLookahead: Task<Void, Never>?
    @ObservationIgnored private var prefetchTask: Task<Void, Never>?
    @ObservationIgnored private var prefetchID: UUID?
    @ObservationIgnored private var prepared: Prepared?
    @ObservationIgnored private var preloadFailedFor: Int?
    @ObservationIgnored private var radioTask: Task<Void, Never>?
    @ObservationIgnored private var radioID = UUID()
    @ObservationIgnored private var radioToken: String?
    @ObservationIgnored private var usedRadioTokens = Set<String>()
    @ObservationIgnored private var waitingForRadio = false
    @ObservationIgnored private var radioExhausted = false
    @ObservationIgnored private var interruptedPlaying = false
    @ObservationIgnored private var videoPaused = false
    @ObservationIgnored private var audioSessionActive = false
    @ObservationIgnored private var interruptionObserver: NSObjectProtocol?
    @ObservationIgnored private var remoteTargets: [(MPRemoteCommand, Any, Bool)] = []
    @ObservationIgnored private var artworkTask: Task<Void, Never>?
    @ObservationIgnored private var artwork: MPMediaItemArtwork?
    private struct Prepared { let index: Int; let id: String; let token: UUID }

    init(engine: any MusicPlaybackEngine, catalog: any MusicCatalogProviding,
         resolveAudio: @escaping @Sendable (String) async throws -> URL = { try await MusicStreamResolver.shared.audioURL(for: $0) },
         invalidateAudio: @escaping @Sendable (String) async -> Void = { await MusicStreamResolver.shared.invalidate($0) },
         systemControls: Bool = false) {
        self.engine = engine
        self.catalog = catalog
        self.resolveAudio = resolveAudio
        self.invalidateAudio = invalidateAudio
        self.systemControls = systemControls
        engine.onTick = { [weak self] elapsed, duration in self?.tick(elapsed: elapsed, duration: duration) }
        engine.onState = { [weak self] playing, buffering in self?.engineState(playing: playing, buffering: buffering) }
        engine.onEnd = { [weak self] token in
            guard let self, self.token == token, self.isPlaying, !self.waitingForRadio else { return }
            self.advance(automatic: true)
        }
        engine.onFailure = { [weak self] token in self?.engineFailed(token) }
        if systemControls {
            interruptionObserver = NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
                let type = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
                let options = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
                Task { @MainActor in self?.interruption(type: type, options: options) }
            }
        }
    }

    func setLanguage(_ language: AppLanguage) {
        guard systemControls, self.language != language else { return }
        self.language = language
        catalog = YTMusicClient(language: language)
    }

    private static func playable(_ item: MusicItem) -> Bool { item.kind == .song || item.kind == .video }
    func play(_ item: MusicItem) {
        if Self.playable(item) { playRadio(from: item); return }
        select(continueWithRadio: item.kind != .album && item.kind != .single) { catalog in
            switch item.kind {
            case .album, .single:
                let page = try await catalog.album(item.id)
                return (page.tracks.map { $0.withArtwork(from: page.item) }, nil)
            case .playlist:
                let page = try await catalog.playlist(item.id)
                return (page.tracks, nil)
            case .artist:
                let page = try await catalog.artist(item.id)
                guard let seed = page.radioVideoId ?? page.shelves.flatMap(\.items).first(where: Self.playable)?.id else { throw MusicError.notFound }
                let radio = try await catalog.radio(for: seed, playlistId: page.radioPlaylistId)
                return (radio.tracks, radio.continuation)
            case .station:
                let page = try await catalog.playlist(item.playlistId ?? item.id)
                return (page.tracks, nil)
            default: throw MusicError.notFound
            }
        } source: { item.title }
    }

    func playRadio(from item: MusicItem) {
        guard Self.playable(item) else { play(item); return }
        play(queue: [item], startAt: 0, source: item.title)
        extendRadioIfNeeded(force: true, explicit: true)
    }
    private func select(continueWithRadio: Bool, _ operation: @escaping (any MusicCatalogProviding) async throws -> ([MusicItem], String?), source: @escaping () -> String) {
        selectionTask?.cancel()
        let id = UUID()
        selectionID = id
        lastError = nil
        let catalog = catalog
        selectionTask = Task { [weak self] in
            do {
                let (tracks, continuation) = try await operation(catalog)
                guard let self, self.selectionID == id, !Task.isCancelled else { return }
                self.selectionTask = nil
                self.startQueue(tracks, startAt: 0, source: source(), radioContinuation: continuation, continueWithRadio: continueWithRadio)
            } catch {
                guard let self, self.selectionID == id, !Task.isCancelled else { return }
                self.selectionTask = nil
                self.lastError = L("Unable to load music")
            }
        }
    }

    func play(queue: [MusicItem], startAt: Int, source: String, continueWithRadio: Bool = true) {
        cancelSelection()
        startQueue(queue, startAt: startAt, source: source, radioContinuation: nil, continueWithRadio: continueWithRadio)
    }
    private func startQueue(_ items: [MusicItem], startAt: Int, source: String, radioContinuation: String?, continueWithRadio: Bool) {
        let playable = items.filter(Self.playable)
        guard !playable.isEmpty else { lastError = L("Unable to load music"); return }
        cancelRadio()
        discardPrefetch()
        loadTask?.cancel()
        engine.stop()
        orderedQueue = playable
        queue = playable
        let chosenID = items.indices.contains(startAt) ? items[startAt].id : nil
        index = chosenID.flatMap { id in playable.firstIndex { $0.id == id } } ?? 0
        self.source = source
        lastError = nil
        consecutiveErrors = 0
        radioToken = radioContinuation
        usedRadioTokens.removeAll()
        radioExhausted = !continueWithRadio || playable.contains { MusicCatalog.isCatalog($0) || MusicServerLibrary.isDisk($0) }
        videoPaused = false
        isPlaying = true
        if shuffle { reorderQueue() }
        activateAudioSession()
        registerRemoteCommands()
        startTrack(at: index, position: 0, retry: 0)
        extendRadioIfNeeded()
    }

    func playNext(_ item: MusicItem) {
        guard Self.playable(item) else { return }
        if current == nil { play(queue: [item], startAt: 0, source: item.title); return }
        queue.insert(item, at: min(index + 1, queue.count))
        let canonicalIndex = orderedQueue.firstIndex(where: { $0.id == current?.id }) ?? orderedQueue.count - 1
        orderedQueue.insert(item, at: min(canonicalIndex + 1, orderedQueue.count))
        radioExhausted = false
        discardPrefetch()
        prepareNextIfNeeded()
    }
    func addToQueue(_ item: MusicItem) {
        guard Self.playable(item) else { return }
        if current == nil { play(queue: [item], startAt: 0, source: item.title); return }
        queue.append(item)
        orderedQueue.append(item)
        radioExhausted = false
        discardPrefetch()
        prepareNextIfNeeded()
    }

    func togglePlayPause() {
        if isPlaying { pause() } else { resume() }
    }
    private func resume() {
        guard current != nil else { return }
        videoPaused = false
        isPlaying = true
        activateAudioSession()
        registerRemoteCommands()
        if loaded { engine.play(); checkForMissingEnd() }
        else { isBuffering = true }
        publishNowPlaying()
        extendRadioIfNeeded()
    }
    private func pause() {
        cancelEndCheck()
        isPlaying = false
        actualPlaying = false
        isBuffering = false
        engine.pause()
        publishNowPlaying()
    }
    func pauseForVideo() {
        guard current != nil || selectionTask != nil else { return }
        cancelSelection()
        interruptedPlaying = false
        videoPaused = true
        audioSessionActive = false
        pause()
        unregisterRemoteCommands()
        if systemControls { MPNowPlayingInfoCenter.default().nowPlayingInfo = nil }
        // Do not resume automatically when the video closes.
    }
    func next() { advance(automatic: false) }
    func previous() {
        guard current != nil else { return }
        if clock.elapsed > 3 { seek(to: 0); return }
        if index > 0 { startTrack(at: index - 1, position: 0, retry: 0) }
        else if repeatMode == .all && queue.count > 1 { startTrack(at: queue.count - 1, position: 0, retry: 0) }
        else { seek(to: 0) }
    }
    func seek(to seconds: TimeInterval) {
        guard current != nil, seconds.isFinite else { return }
        let target = min(max(0, seconds), duration > 0 ? duration : max(0, seconds))
        cancelEndCheck()
        clock.elapsed = target
        if loaded { engine.seek(to: target) }
        publishNowPlaying()
        prepareNextIfNeeded()
    }
    func stop() {
        cancelEndCheck()
        cancelSelection()
        cancelRadio()
        discardPrefetch()
        loadTask?.cancel()
        loadTask = nil
        token = UUID()
        engine.stop()
        queue = []
        orderedQueue = []
        index = 0
        clock.elapsed = 0
        duration = 0
        isPlaying = false
        isBuffering = false
        actualPlaying = false
        loaded = false
        source = ""
        artworkTask?.cancel()
        artwork = nil
        unregisterRemoteCommands()
        if systemControls { MPNowPlayingInfoCenter.default().nowPlayingInfo = nil }
    }

    private func cancelSelection() {
        selectionTask?.cancel()
        selectionTask = nil
        selectionID = UUID()
    }
    private func startTrack(at target: Int, position: TimeInterval, retry: Int) {
        guard queue.indices.contains(target) else { return }
        cancelEndCheck()
        let oldItem = current
        discardPrefetch()
        loadTask?.cancel()
        engine.stop()
        index = target
        let item = queue[target]
        let generation = UUID()
        token = generation
        retryCount = retry
        handledFailure = nil
        loaded = false
        actualPlaying = false
        clock.elapsed = position
        duration = item.duration ?? 0
        isBuffering = isPlaying
        if oldItem?.id != item.id || retry == 0 { loadArtwork(item) }
        publishNowPlaying()
        let nextItems = Array(queue.dropFirst(target + 1).prefix(2)).filter { MusicCatalog.isCatalog($0) }
        let matchLanguage = language
        if !nextItems.isEmpty {
            catalogLookahead = Task(priority: .utility) {
                for candidate in nextItems {
                    guard !Task.isCancelled else { return }
                    _ = try? await MusicCatalogMatches.shared.match(candidate, language: matchLanguage)
                }
            }
        }
        let resolve = resolveAudio
        let invalidate = invalidateAudio
        let language = language
        loadTask = Task { [weak self] in
            do {
                let url: URL
                if MusicServerLibrary.isDisk(item) {
                    url = try await MusicServerLibrary.audioURL(item)
                } else {
                    let matched = try await MusicCatalogMatches.shared.match(item, language: language)
                    if retry > 0 { await invalidate(matched.id) }
                    url = try await resolve(matched.id)
                }
                guard let self, self.token == generation, !Task.isCancelled else { return }
                self.loaded = true
                self.engine.load(url, token: generation, position: self.clock.elapsed, playing: self.isPlaying)
                self.prepareNextIfNeeded()
            } catch {
                guard let self, self.token == generation, !Task.isCancelled else { return }
                let unplayable: Bool
                if case MusicError.unplayable = error { unplayable = true } else { unplayable = false }
                if MusicCatalog.isCatalog(item), case MusicError.notFound = error {
                    self.lastError = L("Unable to play track")
                    if self.index + 1 < self.queue.count { self.startTrack(at: self.index + 1, position: 0, retry: 0) }
                    else { self.stop() }
                } else { self.failCurrent(unplayable: unplayable) }
            }
        }
    }
    private func nextIndex(automatic: Bool) -> Int? {
        guard current != nil else { return nil }
        if automatic && repeatMode == .one { return index }
        if index + 1 < queue.count { return index + 1 }
        if repeatMode == .all && !queue.isEmpty { return 0 }
        return nil
    }
    private func advance(automatic: Bool, skippingError: Bool = false) {
        guard current != nil else { return }
        cancelEndCheck()
        let target: Int?
        if skippingError { target = index + 1 < queue.count ? index + 1 : (repeatMode == .all && queue.count > 1 ? 0 : nil) }
        else { target = nextIndex(automatic: automatic) }
        if let target {
            waitingForRadio = false
            if let p = prepared, p.index == target, queue[target].id == p.id {
                prefetchTask?.cancel()
                prefetchTask = nil
                prefetchID = nil
                prepared = nil
                preloadFailedFor = nil
                loadTask?.cancel()
                token = p.token
                if engine.advance(to: p.token, playing: isPlaying) {
                    index = target
                    retryCount = 0
                    handledFailure = nil
                    clock.elapsed = 0
                    duration = queue[target].duration ?? 0
                    actualPlaying = false
                    isBuffering = isPlaying
                    loaded = true
                    loadArtwork(queue[target])
                    publishNowPlaying()
                    extendRadioIfNeeded()
                    return
                }
            }
            startTrack(at: target, position: 0, retry: 0)
            extendRadioIfNeeded()
        } else if autoplay && !radioExhausted {
            actualPlaying = false
            waitingForRadio = true
            isBuffering = isPlaying
            extendRadioIfNeeded(force: true)
        } else {
            stop()
        }
    }
    private func engineFailed(_ failed: UUID) {
        if let p = prepared, p.token == failed {
            preloadFailedFor = p.index
            engine.discardPrepared()
            prepared = nil
            return
        }
        guard failed == token, current != nil, handledFailure != failed else { return }
        handledFailure = failed
        failCurrent(unplayable: false)
    }
    private func failCurrent(unplayable: Bool) {
        guard current != nil else { return }
        if retryCount == 0 && !unplayable {
            startTrack(at: index, position: clock.elapsed, retry: 1)
            return
        }
        lastError = L("Unable to play track")
        consecutiveErrors += 1
        if consecutiveErrors >= 3 { stop(); return }
        advance(automatic: true, skippingError: true)
    }

    private func tick(elapsed: TimeInterval, duration: TimeInterval) {
        guard current != nil, loaded else { return }
        clock.elapsed = max(0, elapsed)
        if duration > 0, duration.isFinite {
            // Some YouTube AAC streams report twice their real length (6:37 shown
            // as 13:11). The catalog length is right: keep it, or the progress bar,
            // the next-track preload and the lyric timing all run at half speed.
            let known = current?.duration ?? 0
            let value = known > 0 && duration > known * 1.6 ? known : duration
            if abs(self.duration - value) > 0.5 {
                self.duration = value
                publishNowPlaying()
            }
        }
        // The stream can report twice the catalogue duration and continue
        // ticking through silence. The normal end notification then arrives late.
        if isPlaying, !waitingForRadio, self.duration > 0, elapsed >= self.duration,
           duration > self.duration * 1.6 {
            advance(automatic: true)
            return
        }
        checkForMissingEnd()
        prepareNextIfNeeded()
    }

    private func cancelEndCheck() {
        endCheck?.cancel()
        endCheck = nil
        endCheckToken = nil
    }

    // Some items pause or stall at the last audio sample without delivering
    // didPlayToEndTime. Only consider that an end if the clock stops there.
    private func checkForMissingEnd() {
        guard loaded, isPlaying, !waitingForRadio, duration > 0, clock.elapsed > 0,
              duration - clock.elapsed <= 1, endCheckToken != token else { return }
        let generation = token
        endCheckToken = generation
        endCheck = Task { [weak self] in
            var previous = self?.clock.elapsed
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(1250)) } catch { return }
                guard let self, self.token == generation, self.isPlaying, self.loaded,
                      !self.waitingForRadio else { return }
                guard self.duration - self.clock.elapsed <= 1 else {
                    self.cancelEndCheck()
                    return
                }
                if previous == self.clock.elapsed || self.clock.elapsed >= self.duration {
                    self.advance(automatic: true)
                    return
                }
                previous = self.clock.elapsed
            }
        }
    }

    private func engineState(playing: Bool, buffering: Bool) {
        guard current != nil, loaded else { return }
        actualPlaying = playing && isPlaying
        isBuffering = isPlaying && buffering
        if actualPlaying { consecutiveErrors = 0 }
        if !playing { checkForMissingEnd() }
        publishNowPlaying()
    }

    private func prepareNextIfNeeded() {
        guard loaded, isPlaying, duration > 0, duration - clock.elapsed <= 30, let target = nextIndex(automatic: true),
              preloadFailedFor != target, prepared?.index != target, prefetchTask == nil else { return }
        let item = queue[target]
        let id = item.id
        let language = language
        let generation = UUID()
        let nextToken = UUID()
        prefetchID = generation
        let resolve = resolveAudio
        prefetchTask = Task { [weak self] in
            let url: URL?
            if MusicServerLibrary.isDisk(item) { url = try? await MusicServerLibrary.audioURL(item) }
            else if let matched = try? await MusicCatalogMatches.shared.match(item, language: language) { url = try? await resolve(matched.id) }
            else { url = nil }
            guard let self, self.prefetchID == generation, !Task.isCancelled else { return }
            self.prefetchTask = nil
            self.prefetchID = nil
            guard self.nextIndex(automatic: true) == target, self.queue.indices.contains(target), self.queue[target].id == id else { return }
            if let url, self.engine.enqueue(url, token: nextToken) {
                self.prepared = Prepared(index: target, id: id, token: nextToken)
            } else { self.preloadFailedFor = target }
        }
    }
    private func discardPrefetch() {
        catalogLookahead?.cancel()
        catalogLookahead = nil
        prefetchTask?.cancel()
        prefetchTask = nil
        prefetchID = nil
        prepared = nil
        preloadFailedFor = nil
        engine.discardPrepared()
    }

    private func reorderQueue() {
        guard let current else { return }
        if shuffle {
            let history = Array(queue.prefix(index + 1))
            queue = history + Array(queue.dropFirst(index + 1)).shuffled()
        } else {
            queue = orderedQueue
            index = queue.firstIndex(where: { $0.id == current.id }) ?? 0
        }
        discardPrefetch()
        prepareNextIfNeeded()
    }

    private func cancelRadio() {
        radioTask?.cancel()
        radioTask = nil
        radioID = UUID()
        radioToken = nil
        usedRadioTokens.removeAll()
        waitingForRadio = false
        radioExhausted = false
    }
    private func extendRadioIfNeeded(force: Bool = false, explicit: Bool = false) {
        guard autoplay || explicit, !radioExhausted, radioTask == nil, let seed = queue.last,
              force || queue.count - index - 1 <= 2 else { return }
        guard !MusicCatalog.isCatalog(seed), !MusicServerLibrary.isDisk(seed) else { radioExhausted = true; return }
        let generation = UUID()
        radioID = generation
        let candidate = radioToken.flatMap { usedRadioTokens.contains($0) ? nil : $0 }
        if let candidate { usedRadioTokens.insert(candidate) }
        let catalog = catalog
        radioTask = Task { [weak self] in
            do {
                let result: (tracks: [MusicItem], continuation: String?)
                if let candidate { result = try await catalog.radioContinuation(candidate) }
                else { result = try await catalog.radio(for: seed.id, playlistId: nil) }
                guard let self, self.radioID == generation, !Task.isCancelled else { return }
                self.radioTask = nil
                self.radioToken = result.continuation
                var seen = Set(self.queue.map(\.id))
                let fresh = result.tracks.filter { Self.playable($0) && seen.insert($0.id).inserted }
                self.queue += fresh
                self.orderedQueue += fresh
                if fresh.isEmpty {
                    if candidate != nil, self.radioToken != nil, !self.usedRadioTokens.contains(self.radioToken!) {
                        self.extendRadioIfNeeded(force: true)
                        return
                    }
                    self.radioExhausted = true
                }
                if self.waitingForRadio {
                    self.waitingForRadio = false
                    if fresh.isEmpty { self.stop() } else { self.advance(automatic: false) }
                } else { self.prepareNextIfNeeded() }
            } catch {
                guard let self, self.radioID == generation, !Task.isCancelled else { return }
                self.radioTask = nil
                if self.waitingForRadio {
                    self.lastError = L("Unable to load music")
                    self.stop()
                }
            }
        }
    }

    private func activateAudioSession() {
        guard systemControls, !audioSessionActive else { return }
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback)
            try AVAudioSession.sharedInstance().setActive(true)
            audioSessionActive = true
        } catch { lastError = L("Unable to play track") }
    }
    private func interruption(type: UInt?, options: UInt) {
        guard let type, let value = AVAudioSession.InterruptionType(rawValue: type) else { return }
        switch value {
        case .began:
            interruptedPlaying = isPlaying
            audioSessionActive = false
            pause()
        case .ended:
            let shouldResume = AVAudioSession.InterruptionOptions(rawValue: options).contains(.shouldResume)
            if interruptedPlaying && shouldResume && !videoPaused { resume() }
            interruptedPlaying = false
        @unknown default: break
        }
    }

    private func registerRemoteCommands() {
        guard systemControls, remoteTargets.isEmpty else { return }
        let center = MPRemoteCommandCenter.shared()
        func add(_ command: MPRemoteCommand, _ action: @escaping (MusicPlayer, MPRemoteCommandEvent) -> Void) {
            let enabled = command.isEnabled
            command.isEnabled = true
            let target = command.addTarget { [weak self] event in
                guard let self else { return .commandFailed }
                Task { @MainActor in action(self, event) }
                return .success
            }
            remoteTargets.append((command, target, enabled))
        }
        add(center.playCommand) { player, _ in player.resume() }
        add(center.pauseCommand) { player, _ in player.pause() }
        add(center.togglePlayPauseCommand) { player, _ in player.togglePlayPause() }
        add(center.nextTrackCommand) { player, _ in player.next() }
        add(center.previousTrackCommand) { player, _ in player.previous() }
        add(center.changePlaybackPositionCommand) { player, event in
            if let change = event as? MPChangePlaybackPositionCommandEvent { player.seek(to: change.positionTime) }
        }
    }
    private func unregisterRemoteCommands() {
        for (command, target, enabled) in remoteTargets { command.removeTarget(target); command.isEnabled = enabled }
        remoteTargets.removeAll()
    }
    private func loadArtwork(_ item: MusicItem) {
        if let historyKey { MusicRecentHistory.record(item, key: historyKey); MusicAlbumActivity.record(item, historyKey: historyKey) }
        guard systemControls else { return }
        artworkTask?.cancel()
        artwork = nil
        let key = historyKey
        let language = Localizer.language
        artworkTask = Task { [weak self] in
            var resolved = item
            if MusicRecentHistory.needsRepair(item), let repaired = await MusicCoverLookup.shared.resolve(item),
               !Task.isCancelled {
                resolved = repaired
                if let key { MusicRecentHistory.repair(repaired, key: key) }
            }
            let url = await MusicCatalogArtwork.shared.displayArtwork(resolved, language: language)
            var entry: RemoteImageCache.Entry?
            if let url { entry = await RemoteImageCache.shared.image(url, maxPixel: 600) }
            if entry == nil, let fallback = resolved.thumbnail, fallback != url {
                entry = await RemoteImageCache.shared.image(fallback, maxPixel: 600)
            }
            guard let self, !Task.isCancelled, self.current?.id == item.id, let image = entry?.image else { return }
            self.artwork = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
            self.publishNowPlaying()
        }
    }
    private func publishNowPlaying() {
        guard systemControls, !videoPaused, let item = current else { return }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: item.title,
            MPMediaItemPropertyArtist: item.artists.map(\.name).joined(separator: ", "),
            MPMediaItemPropertyAlbumTitle: item.album?.title ?? "",
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: clock.elapsed,
            MPNowPlayingInfoPropertyPlaybackRate: actualPlaying ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue
        ]
        if let artwork { info[MPMediaItemPropertyArtwork] = artwork }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }
}
