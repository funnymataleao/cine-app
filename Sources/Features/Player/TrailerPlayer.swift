import SwiftUI
import AVKit

struct TrailerPlayer: UIViewControllerRepresentable {
    let url: URL?
    /// A trailer that is already playing inline: shown full screen without
    /// restarting, and left playing when the full-screen view closes.
    let shared: AVPlayer?

    init(url: URL) { self.url = url; self.shared = nil }
    init(player: AVPlayer) { self.url = nil; self.shared = player }

    final class Coordinator {
        var shared = false
        private var status: NSKeyValueObservation?
        private var stall: NSObjectProtocol?
        func observe(_ player: AVPlayer) {
            // Kick playback once the item is ready, and resume after a stall.
            status = player.currentItem?.observe(\.status, options: [.new]) { item, _ in
                if item.status == .readyToPlay { DispatchQueue.main.async { player.play() } }
            }
            stall = NotificationCenter.default.addObserver(forName: AVPlayerItem.playbackStalledNotification,
                                                           object: player.currentItem, queue: .main) { _ in
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { player.play() }
            }
        }
        deinit { if let stall { NotificationCenter.default.removeObserver(stall) } }
    }
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        MusicPlayer.shared.pauseForVideo()
        let controller = AVPlayerViewController()
        if let shared {
            context.coordinator.shared = true
            controller.player = shared
            shared.volume = PerfProbe.volume(1)
            shared.play()
        } else if let url {
            // Adaptive HD (like the hero). Forcing the top variant failed on some trailers.
            // Let AVPlayer buffer before starting: with stalling-minimisation off,
            // an empty buffer stalls on the first frame and never resumes.
            let player = AVPlayer(playerItem: HLSQualityFilter.playerItem(url))
            controller.player = player
            player.play()
            context.coordinator.observe(player)
        }
        return controller
    }
    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {}
    static func dismantleUIViewController(_ controller: AVPlayerViewController, coordinator: Coordinator) {
        if !coordinator.shared { controller.player?.pause() }
        controller.player = nil
    }
}
