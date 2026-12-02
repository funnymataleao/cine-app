import SwiftUI
import UIKit
import CryptoKit
import ImageIO

/// Decoded, display-sized images. Decoding happens off the main thread (ImageIO
/// thumbnail with immediate caching), so scrolling never pays for JPEG decode, and
/// memory hits are synchronous so a card that scrolls back shows its image at once.
final class RemoteImageCache: @unchecked Sendable {
    static let shared = RemoteImageCache()

    final class Entry {
        let image: UIImage
        private let lock = NSLock()
        private var measuredLuminance: Double?
        var luminance: Double {
            lock.lock()
            defer { lock.unlock() }
            if let measuredLuminance { return measuredLuminance }
            let value = RemoteImageCache.averageLuminance(image)
            measuredLuminance = value
            return value
        }
        init(image: UIImage) { self.image = image }
    }

    private let memory = NSCache<NSString, Entry>()
    private let work = ImageWorkCoordinator()
    private let downloads = ImageDownloadPool()
    private let decodeQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "cine.image.decode"
        queue.maxConcurrentOperationCount = 2
        queue.qualityOfService = .utility
        return queue
    }()
    private let directory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("images", isDirectory: true)

    init() { memory.totalCostLimit = 320 * 1024 * 1024 }

    /// Pixel sizes are bucketed so the hero prefetch and the hero view share entries.
    static func bucket(_ pixels: CGFloat) -> Int {
        // 560: a 260 pt cover at 2x. Decoding it at 800 cost twice the pixels.
        let sizes = [400, 560, 640, 800, 1200, 1920, 2560, 3840]
        return sizes.first { CGFloat($0) >= pixels } ?? 3840
    }

    private func key(_ url: URL, _ pixels: Int) -> NSString { "\(pixels)#\(url.absoluteString)" as NSString }

    func cached(_ url: URL, maxPixel: CGFloat) -> Entry? {
        memory.object(forKey: key(url, Self.bucket(maxPixel)))
    }

    func image(_ url: URL, maxPixel: CGFloat = 3840, background: Bool = false) async -> Entry? {
        let pixels = Self.bucket(maxPixel)
        let cacheKey = key(url, pixels)
        if let value = memory.object(forKey: cacheKey) { return value }
        let identifier = cacheKey as String
        return await work.run(key: identifier) { [self] in
            let key = identifier as NSString
            if let value = memory.object(forKey: key) { return value }
            return await loadImage(url, pixels: pixels, cacheKey: key, background: background)
        }
    }

    private func loadImage(_ url: URL, pixels: Int, cacheKey: NSString, background: Bool) async -> Entry? {
        let directory = self.directory
        let filename = SHA256.hash(data: Data(url.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined()
        let file = directory.appendingPathComponent(filename)
        let cachedData = await Task.detached(priority: background ? .utility : .userInitiated) {
            try? Data(contentsOf: url.isFileURL ? url : file)
        }.value
        guard !Task.isCancelled else { return nil }
        if let cachedData, let entry = await decodeEntry(cachedData, pixels: pixels) {
            remember(entry, for: cacheKey, bytes: cachedData.count)
            return entry
        }

        guard !url.isFileURL, !Task.isCancelled,
              let data = await downloads.data(for: url, background: background),
              !Task.isCancelled, let entry = await decodeEntry(data, pixels: pixels) else { return nil }
        remember(entry, for: cacheKey, bytes: data.count)
        Task.detached(priority: .utility) {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try? data.write(to: file, options: .atomic)
        }
        return entry
    }

    private func remember(_ entry: Entry, for key: NSString, bytes: Int) {
        let cost = (entry.image.cgImage?.bytesPerRow ?? 0) * (entry.image.cgImage?.height ?? 0)
        memory.setObject(entry, forKey: key, cost: max(cost, bytes))
    }

    private func decodeEntry(_ data: Data, pixels: Int) async -> Entry? {
        await withCheckedContinuation { continuation in
            decodeQueue.addOperation {
                let started = CACurrentMediaTime()
                let entry = Self.decode(data, maxPixel: pixels).map { Entry(image: $0) }
                PerfProbe.count("image.decode", ms: (CACurrentMediaTime() - started) * 1000)
                continuation.resume(returning: entry)
            }
        }
    }

    private static func decode(_ data: Data, maxPixel: Int) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: cg)
    }

    private static func averageLuminance(_ image: UIImage) -> Double {
        guard let cg = image.cgImage else { return 1 }
        let size = 32
        var pixels = [UInt8](repeating: 0, count: size * size * 4)
        return pixels.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(data: bytes.baseAddress, width: size, height: size, bitsPerComponent: 8,
                bytesPerRow: size * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return 1 }
            context.draw(cg, in: CGRect(x: 0, y: 0, width: size, height: size))
            let p = bytes.bindMemory(to: UInt8.self)
            var sum = 0.0, count = 0.0
            for i in stride(from: 0, to: p.count, by: 4) {
                let alpha = Double(p[i+3])
                if alpha > 127 {
                    sum += (0.2126 * Double(p[i]) + 0.7152 * Double(p[i+1]) + 0.0722 * Double(p[i+2])) / alpha
                    count += 1
                }
            }
            return count > 0 ? sum / count : 1
        }
    }
}

/// Share work between cards displaying the same album, and keep image decoding
/// from competing with tvOS focus animations. Never block the main thread.
private actor ImageWorkCoordinator {
    private struct Work {
        let generation: UUID
        let task: Task<RemoteImageCache.Entry?, Never>
        var waiters: Set<UUID>
    }
    private var active: [String: Work] = [:]

    func run(key: String, operation: @escaping @Sendable () async -> RemoteImageCache.Entry?) async -> RemoteImageCache.Entry? {
        guard !Task.isCancelled else { return nil }
        let waiter = UUID()
        let generation: UUID
        let task: Task<RemoteImageCache.Entry?, Never>
        if var existing = active[key] {
            existing.waiters.insert(waiter)
            active[key] = existing
            generation = existing.generation
            task = existing.task
        } else {
            generation = UUID()
            task = Task(priority: Task.currentPriority) { await operation() }
            active[key] = Work(generation: generation, task: task, waiters: [waiter])
        }
        let value = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            Task { await self.release(key: key, generation: generation, waiter: waiter, cancel: true) }
        }
        release(key: key, generation: generation, waiter: waiter, cancel: false)
        return Task.isCancelled ? nil : value
    }

    private func release(key: String, generation: UUID, waiter: UUID, cancel: Bool) {
        guard var work = active[key], work.generation == generation else { return }
        work.waiters.remove(waiter)
        if work.waiters.isEmpty {
            if cancel { work.task.cancel() }
            active.removeValue(forKey: key)
        } else {
            active[key] = work
        }
    }
}

/// Downloads, at most 6 at once (2 for background prefetch). Waiters sleep on a
/// continuation and are woken in request order (cards are built left to right,
/// so the visible covers go first). The old pool polled every 60 ms: with 40
/// covers queued that was ~650 actor wakeups a second during scrolling.
private actor ImageDownloadPool {
    private var inFlight: [URL: Task<Data?, Never>] = [:]
    private var running = 0
    private var backgroundRunning = 0
    private var waiting: [(id: UUID, background: Bool, resume: CheckedContinuation<Void, Never>)] = []
    private let limit = 6
    private let backgroundLimit = 2

    private func canStart(_ background: Bool) -> Bool {
        running < limit && (!background || backgroundRunning < backgroundLimit)
    }

    private func acquire(_ background: Bool) async -> Bool {
        if waiting.isEmpty && canStart(background) {
            running += 1; if background { backgroundRunning += 1 }
            return true
        }
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled { continuation.resume(); return }
                waiting.append((id, background, continuation))
            }
        } onCancel: {
            Task { await self.cancelWaiter(id) }
        }
        // Woken by wakeNext (slot granted and counted) or by cancellation (not counted).
        guard granted.remove(id) != nil else { return false }
        if Task.isCancelled { release(background); return false }
        return true
    }

    private func cancelWaiter(_ id: UUID) {
        guard let index = waiting.firstIndex(where: { $0.id == id }) else { return }
        waiting.remove(at: index).resume.resume()
    }
    private var granted = Set<UUID>()

    private func release(_ background: Bool) {
        running -= 1; if background { backgroundRunning -= 1 }
        wakeNext()
    }

    private func wakeNext() {
        while let index = waiting.firstIndex(where: { canStart($0.background) }) {
            let waiter = waiting.remove(at: index)
            running += 1; if waiter.background { backgroundRunning += 1 }
            granted.insert(waiter.id)
            waiter.resume.resume()
        }
    }

    func data(for url: URL, background: Bool) async -> Data? {
        guard url.scheme == "https" else { return nil }
        if let task = inFlight[url] { return await task.value }
        guard await acquire(background) else { return nil }
        if Task.isCancelled { release(background); return nil }
        if let task = inFlight[url] { release(background); return await task.value }
        let task = Task(priority: background ? .utility : .userInitiated) { () -> Data? in
            guard let (data, response) = try? await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 8)),
                  let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  data.count <= 20 * 1024 * 1024 else { return nil }
            return data
        }
        inFlight[url] = task
        PerfProbe.count("image.download")
        let result = await task.value
        inFlight[url] = nil
        release(background)
        return Task.isCancelled ? nil : result
    }
}

struct MusicPerfCover: Equatable {
    let row: String
    let index: Int
    let key: String
}
private struct MusicPerfCoverKey: EnvironmentKey {
    static let defaultValue: MusicPerfCover? = nil
}
extension EnvironmentValues {
    var musicPerfCover: MusicPerfCover? {
        get { self[MusicPerfCoverKey.self] }
        set { self[MusicPerfCoverKey.self] = newValue }
    }
}

struct RemoteImage<Placeholder: View>: View {
    let url: URL?
    var fit: ContentMode = .fill
    var whiteLogo = false
    var fitAlignment: Alignment = .bottomLeading
    var maxPixelOverride: CGFloat? = nil
    var loadEnabled = true
    var onFailure: (() -> Void)? = nil
    var size: CGSize? = nil
    @ViewBuilder var placeholder: () -> Placeholder
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale
    @Environment(\.musicPerfCover) private var perfCover
    @State private var loaded: RemoteImageCache.Entry?
    @State private var loadedURL: URL?

    private struct Request: Equatable { let url: URL?; let pixels: CGFloat; let enabled: Bool }

    var body: some View {
        if let size { artwork(size) }
        else { GeometryReader { geometry in artwork(geometry.size) } }
    }

    @ViewBuilder private func artwork(_ size: CGSize) -> some View {
            let pixels = maxPixelOverride ?? (max(size.width, size.height) * displayScale)
            let entry = (loadedURL == url ? loaded : nil) ?? url.flatMap { RemoteImageCache.shared.cached($0, maxPixel: pixels) }
            ZStack {
                if let entry {
                    Image(uiImage: entry.image)
                        .renderingMode(whiteLogo && entry.luminance < 0.25 ? .template : .original)
                        .resizable()
                        .aspectRatio(contentMode: fit)
                        .foregroundStyle(Theme.heroText)
                        .frame(width: size.width, height: size.height, alignment: fit == .fit ? fitAlignment : .center)
                        .transition(.opacity)
                        .onAppear {
                            if let perfCover { PerfProbe.shared.musicCoverShown(row: perfCover.row, index: perfCover.index, key: perfCover.key) }
                        }
                } else {
                    placeholder()
                }
            }
            .frame(width: size.width, height: size.height)
            .clipped()
            .task(id: Request(url: url, pixels: pixels, enabled: loadEnabled)) {
                guard loadEnabled, let url, pixels > 0 else { return }
                if let hit = RemoteImageCache.shared.cached(url, maxPixel: pixels) {
                    if loadedURL != url || loaded !== hit {
                        loaded = hit; loadedURL = url
                    }
                    return
                }
                let started = ContinuousClock().now
                let value = await RemoteImageCache.shared.image(url, maxPixel: pixels)
                guard !Task.isCancelled else { return }
                guard let value else { onFailure?(); return }
                PerfProbe.count("image.shown")
                if started.duration(to: .now) < .milliseconds(17) {
                    loaded = value; loadedURL = url
                } else {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { loaded = value; loadedURL = url }
                }
            }
    }
}


/// Keep the slot blank only while the actual logo lookup or image download
/// is in flight. A completed lookup without usable artwork must show the name.
struct TitleLogoArtwork: View {
    let title: Title
    let font: Font
    var alignment: Alignment = .bottomLeading
    var whiteLogo = true
    var imageSize: CGSize? = nil
    var imageVariant: String? = nil
    var lookupEnabled = true

    @State private var lookup: Lookup?
    @State private var failedImage: ImageKey?

    private struct Key: Hashable {
        let id: String
        let language: AppLanguage
        let needsLookup: Bool
    }
    private struct Lookup {
        let key: Key
        let title: Title
    }
    private struct ImageKey: Equatable {
        let id: String
        let url: URL
    }

    var body: some View {
        let language = Localizer.language
        let key = Key(id: title.id, language: language, needsLookup: title.logoURL == nil && !title.logoMetadataResolved)
        let artwork = key.needsLookup && lookup?.key == key ? (lookup?.title ?? title) : title
        let imageKey = artwork.logoURL.map { url in
            ImageKey(id: title.id, url: imageVariant.map { url.tmdbImage(size: $0) } ?? url)
        }
        // With lookup off, the shelf fills the logo in; until then the slot stays blank
        // instead of flashing the title text.
        let state = artwork.logoDisplay(lookupFinished: lookupEnabled ? lookup?.key == key : artwork.logoMetadataResolved,
                                        imageFailed: imageKey != nil && failedImage == imageKey)
        GeometryReader { geometry in
            switch state {
            case .image:
                if let imageKey {
                    RemoteImage(url: imageKey.url, fit: .fit, whiteLogo: whiteLogo && !(title.kind == .movie && title.tmdbID == 969681), fitAlignment: alignment,
                                onFailure: { failedImage = imageKey }) {
                        Color.clear
                    }
                    .id(imageKey.url)
                    .frame(width: min(geometry.size.width, imageSize?.width ?? geometry.size.width),
                           height: min(geometry.size.height, imageSize?.height ?? geometry.size.height))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment)
                }
            case .text:
                fallback
            case .loading:
                Color.clear
            }
        }
        .task(id: key) {
            guard lookupEnabled, key.needsLookup else { return }
            // Some catalog summaries are never enriched by their parent (e.g.
            // transition replicas). Resolve the logo here too, using the same
            // cached TMDB details request. A failed request ends the blank state.
            let resolved = try? await TMDBClient(language: language).details(title)
            guard !Task.isCancelled else { return }
            lookup = Lookup(key: key, title: resolved ?? title)
        }
        .accessibilityLabel(title.name)
    }

    private var fallback: some View {
        Text(title.name)
            .font(font)
            .lineLimit(2)
            .minimumScaleFactor(0.35)
            .multilineTextAlignment(alignment == .bottomTrailing ? .trailing : .leading)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment)
    }
}
