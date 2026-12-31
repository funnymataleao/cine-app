import Foundation
import AVFoundation

@MainActor
protocol MusicPlaybackEngine: AnyObject {
    var onTick: ((TimeInterval, TimeInterval) -> Void)? { get set }
    var onState: ((Bool, Bool) -> Void)? { get set }
    var onEnd: ((UUID) -> Void)? { get set }
    var onFailure: ((UUID) -> Void)? { get set }
    func load(_ url: URL, token: UUID, position: TimeInterval, playing: Bool)
    func enqueue(_ url: URL, token: UUID) -> Bool
    func advance(to token: UUID, playing: Bool) -> Bool
    func discardPrepared()
    func play()
    func pause()
    func seek(to seconds: TimeInterval)
    func stop()
}

/// AVQueuePlayer retains the following item and can buffer it before the
/// current one ends. We advance explicitly so repeat, shuffle and errors
/// cannot race the logical queue.
@MainActor
final class AVMusicPlaybackEngine: MusicPlaybackEngine {
    var onTick: ((TimeInterval, TimeInterval) -> Void)?
    var onState: ((Bool, Bool) -> Void)?
    var onEnd: ((UUID) -> Void)?
    var onFailure: ((UUID) -> Void)?
    private let player = AVQueuePlayer()
    private var currentToken: UUID?
    private var preparedToken: UUID?
    private var tokens: [ObjectIdentifier: UUID] = [:]
    private var itemObservations: [UUID: NSKeyValueObservation] = [:]
    private var stateObservation: NSKeyValueObservation?
    private var timeObserver: Any?
    private var notifications: [NSObjectProtocol] = []

    init() {
        player.actionAtItemEnd = .pause
        player.automaticallyWaitsToMinimizeStalling = true
        #if targetEnvironment(simulator)
        // The simulator runs on the developer's Mac: never play sound there.
        player.isMuted = true
        #endif
        stateObservation = player.observe(\.timeControlStatus, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in
                guard let self else { return }
                self.onState?(self.player.timeControlStatus == .playing, self.player.timeControlStatus == .waitingToPlayAtSpecifiedRate)
            }
        }
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main) { [weak self] _ in
            // Read position and duration from the same current item. A queued
            // callback from the previous song must never finish its successor.
            MainActor.assumeIsolated {
                guard let self, let item = self.player.currentItem,
                      self.tokens[ObjectIdentifier(item)] == self.currentToken else { return }
                let elapsed = item.currentTime().seconds
                let duration = item.duration.seconds
                guard elapsed.isFinite else { return }
                self.onTick?(elapsed, duration.isFinite ? duration : 0)
            }
        }
        let center = NotificationCenter.default
        notifications.append(center.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: nil, queue: .main) { [weak self] note in
            guard let item = note.object as? AVPlayerItem else { return }
            Task { @MainActor in
                guard let self, let token = self.tokens[ObjectIdentifier(item)], token == self.currentToken else { return }
                self.onEnd?(token)
            }
        })
        notifications.append(center.addObserver(forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: nil, queue: .main) { [weak self] note in
            guard let item = note.object as? AVPlayerItem else { return }
            Task { @MainActor in
                guard let self, let token = self.tokens[ObjectIdentifier(item)] else { return }
                self.onFailure?(token)
            }
        })
    }

    private func makeItem(_ url: URL, token: UUID) -> AVPlayerItem {
        let item = AVPlayerItem(url: url)
        item.preferredForwardBufferDuration = 30
        tokens[ObjectIdentifier(item)] = token
        itemObservations[token] = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            if item.status == .failed {
                Task { @MainActor in self?.onFailure?(token) }
            }
        }
        return item
    }
    func load(_ url: URL, token: UUID, position: TimeInterval, playing: Bool) {
        stop()
        currentToken = token
        player.insert(makeItem(url, token: token), after: nil)
        if position > 0 { seek(to: position) }
        if playing { player.play() }
    }
    func enqueue(_ url: URL, token: UUID) -> Bool {
        discardPrepared()
        let item = makeItem(url, token: token)
        guard player.canInsert(item, after: player.currentItem) else {
            tokens[ObjectIdentifier(item)] = nil
            itemObservations[token] = nil
            return false
        }
        player.insert(item, after: player.currentItem)
        preparedToken = token
        return true
    }
    func advance(to token: UUID, playing: Bool) -> Bool {
        guard token == preparedToken, player.items().contains(where: { tokens[ObjectIdentifier($0)] == token }) else { return false }
        if let old = player.currentItem, let oldToken = currentToken {
            tokens[ObjectIdentifier(old)] = nil
            itemObservations[oldToken] = nil
        }
        player.advanceToNextItem()
        currentToken = token
        preparedToken = nil
        if playing { player.play() } else { player.pause() }
        return player.currentItem != nil
    }
    func discardPrepared() {
        guard let token = preparedToken else { return }
        if let item = player.items().first(where: { tokens[ObjectIdentifier($0)] == token }) {
            player.remove(item)
            tokens[ObjectIdentifier(item)] = nil
        }
        itemObservations[token] = nil
        preparedToken = nil
    }
    func play() { player.play() }
    func pause() { player.pause() }
    func seek(to seconds: TimeInterval) {
        player.seek(to: CMTime(seconds: max(0, seconds), preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }
    func stop() {
        player.pause()
        player.removeAllItems()
        currentToken = nil
        preparedToken = nil
        tokens.removeAll()
        itemObservations.removeAll()
    }
    deinit {
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        for observer in notifications { NotificationCenter.default.removeObserver(observer) }
    }
}
