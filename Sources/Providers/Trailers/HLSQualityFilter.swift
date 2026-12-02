import AVFoundation

/// YouTube's HLS master playlist lists 144p…1080p+ and AVPlayer starts on a low
/// variant, ramping up only after many seconds, so short trailers looked blurry.
/// The master playlist is loaded through a custom scheme and rewritten to keep only
/// variants of 720p and above, best first, so playback starts at full quality; segments and
/// media playlists still load directly over https.
final class HLSQualityFilter: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    static let shared = HLSQualityFilter()
    private static let scheme = "cinehls"
    private static let maxScheme = "cinemax"
    private let queue = DispatchQueue(label: "cine.hls-filter")
    private let minHeight = 720

    static func playerItem(_ url: URL, maximumQuality: Bool = false) -> AVPlayerItem {
        guard url.scheme == "https",
              !["mp4", "m4v", "mov"].contains(url.pathExtension.lowercased()),
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return AVPlayerItem(url: url)
        }
        parts.scheme = maximumQuality ? maxScheme : scheme
        guard let custom = parts.url else { return AVPlayerItem(url: url) }
        let asset = AVURLAsset(url: custom)
        asset.resourceLoader.setDelegate(shared, queue: shared.queue)
        let item = AVPlayerItem(asset: asset)
        item.startsOnFirstEligibleVariant = true
        if PerfProbe.enabled {
            NotificationCenter.default.addObserver(forName: AVPlayerItem.newAccessLogEntryNotification, object: item, queue: .main) { note in
                guard let event = (note.object as? AVPlayerItem)?.accessLog()?.events.last else { return }
                print("HLS access indicated=\(Int(event.indicatedBitrate / 1000))kbps observed=\(Int(event.observedBitrate / 1000))kbps switches=\(event.numberOfDroppedVideoFrames)")
            }
        }
        return item
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader,
                        shouldWaitForLoadingOfRequestedResource request: AVAssetResourceLoadingRequest) -> Bool {
        guard let url = request.request.url, (url.scheme == Self.scheme || url.scheme == Self.maxScheme),
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return false }
        parts.scheme = "https"
        guard let original = parts.url else { return false }
        let maximumQuality = url.scheme == Self.maxScheme
        let task = URLSession.shared.dataTask(with: URLRequest(url: original, timeoutInterval: 8)) { [minHeight] data, response, error in
            guard let data, error == nil, (response as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? false,
                  let text = String(data: data, encoding: .utf8) else {
                request.finishLoading(with: error ?? URLError(.badServerResponse))
                return
            }
            guard let filtered = Self.filter(text, base: original, minHeight: minHeight, maximumQuality: maximumQuality) else {
                request.finishLoading(with: URLError(.unsupportedURL))
                return
            }
            request.contentInformationRequest?.contentType = "public.m3u-playlist"
            request.contentInformationRequest?.contentLength = Int64(filtered.utf8.count)
            request.contentInformationRequest?.isByteRangeAccessSupported = false
            request.dataRequest?.respond(with: Data(filtered.utf8))
            request.finishLoading()
        }
        task.resume()
        return true
    }

    static func filter(_ text: String, base: URL, minHeight: Int = 720, maximumQuality: Bool = false) -> String? {
        let lines = text.components(separatedBy: "\n")
        struct Variant { let info: String; let uri: String; let height: Int; let width: Int; let bitrate: Int }
        var header: [String] = []
        var variants: [Variant] = []
        var i = 0
        func absolute(_ uri: String) -> String { URL(string: uri, relativeTo: base)?.absoluteString ?? uri }
        while i < lines.count {
            let line = lines[i].trimmingCharacters(in: .whitespacesAndNewlines)
            if line.hasPrefix("#EXT-X-STREAM-INF"), i + 1 < lines.count {
                var height = 0
                var width = 0
                var bitrate = 0
                if let range = line.range(of: "RESOLUTION=") {
                    let value = line[range.upperBound...].prefix { $0 != "," }
                    height = Int(value.split(separator: "x").last ?? "") ?? 0
                    width = Int(value.split(separator: "x").first ?? "") ?? 0
                }
                if let range = line.range(of: ",BANDWIDTH=") ?? line.range(of: ":BANDWIDTH=") { bitrate = Int(line[range.upperBound...].prefix { $0.isNumber }) ?? 0 }
                variants.append(Variant(info: line, uri: absolute(lines[i + 1].trimmingCharacters(in: .whitespaces)), height: height, width: width, bitrate: bitrate))
                i += 2
                continue
            }
            if line.hasPrefix("#EXT-X-MEDIA"), let range = line.range(of: "URI=\"") {
                let rest = line[range.upperBound...]
                if let end = rest.firstIndex(of: "\"") {
                    let uri = String(rest[..<end])
                    header.append(line.replacingOccurrences(of: "URI=\"" + uri + "\"", with: "URI=\"" + absolute(uri) + "\""))
                    i += 1
                    continue
                }
            }
            if line.hasPrefix("#EXT-X-I-FRAME-STREAM-INF") { i += 1; continue }
            if !line.isEmpty { header.append(line) }
            i += 1
        }
        // YouTube lists 1440p/4K only as VP9, which AVPlayer on tvOS cannot play:
        // pinning that variant left the hero without a trailer. Keep H.264/HEVC.
        let playable = variants.filter { v in
            let info = v.info.lowercased()
            return !info.contains("codecs=") || info.contains("avc1") || info.contains("hvc1") || info.contains("hev1")
        }
        if !playable.isEmpty { variants = playable }
        let good = variants.filter { $0.height >= minHeight }
        // Highest first: the item starts on the first variant (startsOnFirstEligibleVariant).
        let kept: [Variant]
        if maximumQuality {
            let hd = good.filter { Double($0.width) / Double(max(1, $0.height)) >= 1.33 }
            // No landscape HD variant: play the best landscape one rather than nothing
            // (vertical clips are still rejected).
            let pool = hd.isEmpty ? variants.filter { Double($0.width) / Double(max(1, $0.height)) >= 1.33 } : hd
            guard let best = pool.max(by: { ($0.height, $0.width, $0.bitrate) < ($1.height, $1.width, $1.bitrate) }) else { return nil }
            kept = [best]
        } else {
            kept = (good.isEmpty ? variants : good).sorted {
                ($0.height, $0.width, $0.bitrate) > ($1.height, $1.width, $1.bitrate)
            }
        }
        if ProcessInfo.processInfo.environment["CINE_PERF"] == "1" {
            print("HLS variants all=\(variants.map(\.height)) kept=\(kept.map(\.height))")
            kept.prefix(2).forEach { print("HLS info " + $0.info.prefix(220)) }
        }
        return (header + kept.flatMap { [$0.info, $0.uri] }).joined(separator: "\n") + "\n"
    }
}
