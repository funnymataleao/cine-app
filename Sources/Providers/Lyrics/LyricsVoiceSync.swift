import AVFoundation
import Foundation
import Observation
#if canImport(whisper)
import whisper
#endif

/// Lyrics that come without timings get their line times from the vocals: the
/// track's audio is transcribed on the device (Whisper with word timestamps)
/// and the known lyric lines are matched to the recognised words. A song is
/// processed once; the result is cached on disk.
@MainActor @Observable
final class LyricsVoiceSync {
    static let shared = LyricsVoiceSync()

    private struct Request {
        let item: MusicItem
        let text: String
        let duration: TimeInterval
        let language: AppLanguage
        var key: String { LyricsVoiceCache.key(item.id, text: text) }
    }

    private(set) var results: [String: [LyricLine]] = [:]
    private(set) var working: String?
    @ObservationIgnored private var failed: Set<String> = []
    @ObservationIgnored private var queue: [Request] = []
    @ObservationIgnored private var job: Task<Void, Never>?

    func lines(for item: MusicItem, text: String) -> [LyricLine]? {
        results[LyricsVoiceCache.key(item.id, text: text)]
    }

    func isWorking(on item: MusicItem, text: String) -> Bool {
        let key = LyricsVoiceCache.key(item.id, text: text)
        return working == key || queue.contains { $0.key == key }
    }

    /// Newest request first: the song on screen is processed before older ones.
    func request(_ item: MusicItem, text: String, duration: TimeInterval, language: AppLanguage) {
        let request = Request(item: item, text: text, duration: duration, language: language)
        let key = request.key
        guard results[key] == nil, !failed.contains(key), working != key else { return }
        if let cached = LyricsVoiceCache.load(key) {
            results[key] = cached
            return
        }
        queue.removeAll { $0.key == key }
        queue.insert(request, at: 0)
        if queue.count > 3 { queue.removeLast(queue.count - 3) }
        startNext()
    }

    private func startNext() {
        guard job == nil, !queue.isEmpty else { return }
        let next = queue.removeFirst()
        let key = next.key
        working = key
        job = Task.detached(priority: .utility) { [next] in
            let lines: [LyricLine]?
            do {
                lines = try await LyricsVoicePipeline.align(item: next.item, text: next.text,
                                                            duration: next.duration, language: next.language)
            } catch {
                LyricsVoiceLog.write("failed «\(next.item.title)»: \(error)")
                lines = nil
            }
            await LyricsVoiceSync.shared.finish(key, lines)
        }
    }

    private func finish(_ key: String, _ lines: [LyricLine]?) {
        if let lines {
            results[key] = lines
            LyricsVoiceCache.save(key, lines)
        } else {
            failed.insert(key)
        }
        working = nil
        job = nil
        startNext()
    }
}

/// Small rolling log in Caches/lyrics-voice/log.txt (pulled from the device
/// when a song does not sync).
enum LyricsVoiceLog {
    private static let queue = DispatchQueue(label: "lyrics-voice-log")
    static func write(_ message: String) {
        let line = ISO8601DateFormatter().string(from: Date()) + " " + message + "\n"
        queue.async {
            let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("lyrics-voice", isDirectory: true)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appendingPathComponent("log.txt")
            var data = (try? Data(contentsOf: file)) ?? Data()
            data.append(Data(line.utf8))
            if data.count > 64_000 { data = data.suffix(48_000) }
            try? data.write(to: file, options: .atomic)
        }
    }
}

enum LyricsVoiceCache {
    private static let version = 1

    /// Track id plus a stable hash of the text: new text means a new alignment.
    static func key(_ id: String, text: String) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return id + "#" + String(hash, radix: 16)
    }

    private static var folder: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("lyrics-voice", isDirectory: true)
    }

    private static func file(_ key: String) -> URL {
        let safe = key.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? String(key.hashValue)
        return folder.appendingPathComponent("v\(version)-\(safe).json")
    }

    static func load(_ key: String) -> [LyricLine]? {
        guard let data = try? Data(contentsOf: file(key)) else { return nil }
        return try? JSONDecoder().decode([LyricLine].self, from: data)
    }

    static func save(_ key: String, _ lines: [LyricLine]) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(lines) { try? data.write(to: file(key), options: .atomic) }
    }
}

enum LyricsVoicePipeline {
    static func align(item: MusicItem, text: String, duration: TimeInterval, language: AppLanguage) async throws -> [LyricLine] {
        let lyric = LyricsVoiceAligner.lines(from: text)
        guard lyric.count >= 2 else { throw MusicError.notFound }
        let started = Date()
        LyricsVoiceLog.write("start «\(item.title)» \(lyric.count) lines")
        let modelURL = try await WhisperModelStore.ensure()
        LyricsVoiceLog.write("model ready \(Int(Date().timeIntervalSince(started)))s")
        let audioURL = try await TrackAudio.url(for: item, language: language)
        let file = try await TrackAudio.download(audioURL)
        defer { try? FileManager.default.removeItem(at: file) }
        let samples = try await TrackAudio.decode(file)
        LyricsVoiceLog.write("audio \(file.pathExtension) \(samples.count / 16000)s at \(Int(Date().timeIntervalSince(started)))s")
        try Task.checkCancellation()
        let code = LyricsVoiceAligner.languageCode(for: text)
        // Whisper blocks its thread for the whole run: keep it off the
        // cooperative pool.
        let words: [RecognizedWord] = try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(with: Result { try WhisperTranscriber.transcribe(samples: samples, model: modelURL, language: code) })
            }
        }
        LyricsVoiceLog.write("heard \(words.count) words at \(Int(Date().timeIntervalSince(started)))s: "
                             + words.prefix(24).map(\.text).joined(separator: " "))
        let length = duration > 0 ? duration : Double(samples.count) / 16000
        guard let lines = LyricsVoiceAligner.align(lyrics: lyric, words: words, duration: length) else {
            throw MusicError.notFound
        }
        LyricsVoiceLog.write("aligned \(lines.count) lines: "
                             + lines.prefix(6).map { String(format: "%.1f", $0.time) + " " + $0.text }.joined(separator: " | "))
        return lines
    }
}

/// Whisper «small» multilingual, 5-bit (190 MB): downloaded once into Caches.
enum WhisperModelStore {
    static let name = "ggml-small-q5_1.bin"
    static let remote = URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-small-q5_1.bin")!
    static let expectedSize: Int64 = 190_085_487

    static var local: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("whisper", isDirectory: true)
            .appendingPathComponent(name)
    }

    static func ensure() async throws -> URL {
        let manager = FileManager.default
        let size = (try? manager.attributesOfItem(atPath: local.path)[.size] as? NSNumber)?.int64Value ?? 0
        if size == expectedSize { return local }
        try manager.createDirectory(at: local.deletingLastPathComponent(), withIntermediateDirectories: true)
        var request = URLRequest(url: remote)
        request.timeoutInterval = 120
        let (temp, response) = try await URLSession.shared.download(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        try? manager.removeItem(at: local)
        try manager.moveItem(at: temp, to: local)
        return local
    }
}

enum TrackAudio {
    static func url(for item: MusicItem, language: AppLanguage) async throws -> URL {
        if MusicServerLibrary.isDisk(item) { return try await MusicServerLibrary.audioURL(item) }
        let matched = try await MusicCatalogMatches.shared.match(item, language: language)
        return try await MusicStreamResolver.shared.audioURL(for: matched.id)
    }

    /// Ranged download (the way the player streams it), into a temporary file
    /// whose extension matches the audio type so AVFoundation can open it.
    static func download(_ url: URL) async throws -> URL {
        guard !url.absoluteString.contains(".m3u8") else { throw MusicError.notFound }
        let manager = FileManager.default
        let partial = manager.temporaryDirectory.appendingPathComponent("voice-" + UUID().uuidString)
        manager.createFile(atPath: partial.path, contents: nil)
        let handle = try FileHandle(forWritingTo: partial)
        var offset: Int64 = 0
        var total: Int64?
        var type: String?
        let chunk: Int64 = 4 << 20
        do {
            repeat {
                try Task.checkCancellation()
                var request = URLRequest(url: url, timeoutInterval: 30)
                request.setValue("bytes=\(offset)-\(offset + chunk - 1)", forHTTPHeaderField: "Range")
                let (data, response) = try await URLSession.shared.data(for: request)
                guard let http = response as? HTTPURLResponse, [200, 206].contains(http.statusCode), !data.isEmpty else {
                    throw URLError(.badServerResponse)
                }
                type = type ?? http.value(forHTTPHeaderField: "Content-Type")
                try handle.write(contentsOf: data)
                offset += Int64(data.count)
                if http.statusCode == 200 { break }
                if let range = http.value(forHTTPHeaderField: "Content-Range"), let slash = range.lastIndex(of: "/") {
                    total = Int64(range[range.index(after: slash)...])
                }
                guard let total, offset < total else { break }
            } while offset < 120 << 20
            try handle.close()
        } catch {
            try? handle.close()
            try? manager.removeItem(at: partial)
            throw error
        }
        let target = partial.appendingPathExtension(fileExtension(type: type, url: url))
        try manager.moveItem(at: partial, to: target)
        return target
    }

    private static func fileExtension(type: String?, url: URL) -> String {
        let mime = (type ?? "").lowercased()
        if mime.contains("flac") { return "flac" }
        if mime.contains("mpeg") || mime.contains("mp3") { return "mp3" }
        if mime.contains("wav") { return "wav" }
        if mime.contains("aac") && !mime.contains("mp4") { return "aac" }
        if mime.contains("ogg") || mime.contains("opus") || mime.contains("webm") { return "webm" }
        let ext = url.pathExtension.lowercased()
        return ext.isEmpty || ext.count > 5 ? "m4a" : ext
    }

    /// 16 kHz mono Float32, the input Whisper expects.
    static func decode(_ file: URL) async throws -> [Float] {
        let asset = AVURLAsset(url: file)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { throw MusicError.notFound }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 16000,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw MusicError.parse }
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? MusicError.parse }
        var samples: [Float] = []
        samples.reserveCapacity(16000 * 420)
        while let buffer = output.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            let length = CMBlockBufferGetDataLength(block)
            let count = length / MemoryLayout<Float>.size
            guard count > 0 else { continue }
            var chunk = [Float](repeating: 0, count: count)
            chunk.withUnsafeMutableBytes { raw in
                _ = CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: count * MemoryLayout<Float>.size,
                                               destination: raw.baseAddress!)
            }
            samples.append(contentsOf: chunk)
        }
        guard reader.status == .completed, samples.count > 16000 * 5 else { throw reader.error ?? MusicError.parse }
        return samples
    }
}

struct RecognizedWord: Sendable {
    let text: String
    let start: TimeInterval
    let end: TimeInterval
}

enum WhisperTranscriber {
    static func transcribe(samples: [Float], model: URL, language: String?) throws -> [RecognizedWord] {
        #if canImport(whisper)
        var contextParams = whisper_context_default_params()
        contextParams.use_gpu = true
        // DTW word timing needs plain attention.
        contextParams.flash_attn = false
        contextParams.dtw_token_timestamps = true
        contextParams.dtw_aheads_preset = WHISPER_AHEADS_SMALL
        guard let context = whisper_init_from_file_with_params(model.path, contextParams) else { throw MusicError.parse }
        defer { whisper_free(context) }

        var params = whisper_full_default_params(WHISPER_SAMPLING_GREEDY)
        params.print_realtime = false
        params.print_progress = false
        params.print_timestamps = false
        params.print_special = false
        params.translate = false
        params.no_context = true
        params.token_timestamps = true
        params.suppress_nst = true
        params.n_threads = Int32(max(2, min(4, ProcessInfo.processInfo.activeProcessorCount - 2)))
        let code = language ?? "auto"
        let status: Int32 = code.withCString { pointer in
            params.language = pointer
            return samples.withUnsafeBufferPointer { buffer in
                whisper_full(context, params, buffer.baseAddress, Int32(buffer.count))
            }
        }
        guard status == 0 else { throw MusicError.parse }

        let endOfText = whisper_token_eot(context)
        var words: [RecognizedWord] = []
        var bytes: [UInt8] = []
        var start: Int64 = -1
        var end: Int64 = 0
        func flush() {
            defer { bytes.removeAll(keepingCapacity: true); start = -1; end = 0 }
            let text = String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty, start >= 0 else { return }
            words.append(RecognizedWord(text: text, start: Double(start) / 100, end: Double(max(end, start)) / 100))
        }
        let segments = whisper_full_n_segments(context)
        for segment in 0..<segments {
            let tokens = whisper_full_n_tokens(context, segment)
            for index in 0..<tokens {
                let data = whisper_full_get_token_data(context, segment, index)
                guard data.id < endOfText, let raw = whisper_full_get_token_text(context, segment, index) else { continue }
                let piece = Array(UnsafeBufferPointer(start: UnsafeRawPointer(raw).assumingMemoryBound(to: UInt8.self),
                                                      count: strlen(raw)))
                if piece.first == 0x20 { flush() }
                let time = data.t_dtw >= 0 ? data.t_dtw : data.t0
                if start < 0 { start = time }
                end = max(end, data.t1)
                bytes += piece
            }
            flush()
        }
        return words
        #else
        throw MusicError.notFound
        #endif
    }
}

/// Matches lyric words to recognised words (global alignment, fuzzy word
/// similarity), then turns the matches into line start/end times.
enum LyricsVoiceAligner {
    static func lines(from text: String) -> [String] {
        text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && $0 != "♪" }
    }

    /// Whisper language from the script of the lyrics; nil = auto-detect.
    static func languageCode(for text: String) -> String? {
        let letters = text.unicodeScalars.filter { CharacterSet.letters.contains($0) }
        guard !letters.isEmpty else { return nil }
        let cyrillic = letters.filter { (0x0400...0x04FF).contains($0.value) }.count
        guard Double(cyrillic) / Double(letters.count) > 0.5 else { return nil }
        let ukrainian = text.unicodeScalars.filter { "іїєґІЇЄҐ".unicodeScalars.contains($0) }.count
        return ukrainian > 3 ? "uk" : "ru"
    }

    static func normalize(_ word: Substring) -> [Character] {
        Array(word.lowercased().replacingOccurrences(of: "ё", with: "е").filter { $0.isLetter || $0.isNumber })
    }

    static func similarity(_ a: [Character], _ b: [Character]) -> Double {
        if a == b { return 1 }
        if a.isEmpty || b.isEmpty { return 0 }
        var previous = Array(0...b.count)
        var current = [Int](repeating: 0, count: b.count + 1)
        for i in 1...a.count {
            current[0] = i
            for j in 1...b.count {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + cost)
            }
            swap(&previous, &current)
        }
        return 1 - Double(previous[b.count]) / Double(max(a.count, b.count))
    }

    static func align(lyrics: [String], words: [RecognizedWord], duration: TimeInterval) -> [LyricLine]? {
        struct LyricWord { let line: Int; let position: Int; let chars: [Character] }
        var lyricWords: [LyricWord] = []
        for (line, text) in lyrics.enumerated() {
            let tokens = text.split(whereSeparator: { $0.isWhitespace }).map(normalize).filter { !$0.isEmpty }
            for (position, chars) in tokens.enumerated() { lyricWords.append(LyricWord(line: line, position: position, chars: chars)) }
        }
        let heard = words.map { (normalize(Substring($0.text)), $0) }.filter { !$0.0.isEmpty }
        let n = lyricWords.count, m = heard.count
        guard n > 0, m > 0 else { return nil }

        // Global alignment. Skipping a heard word is cheap (repeats not written
        // in the text, misheard filler); skipping a lyric word costs more.
        let width = m + 1
        let skipLyric: Float = -0.5, skipHeard: Float = -0.15
        var score = [Float](repeating: 0, count: (n + 1) * width)
        var move = [UInt8](repeating: 0, count: (n + 1) * width)
        var similarities = [Float](repeating: 0, count: (n + 1) * width)
        for i in 1...n { score[i * width] = Float(i) * skipLyric; move[i * width] = 1 }
        for j in 1...m { score[j] = Float(j) * skipHeard; move[j] = 2 }
        for i in 1...n {
            for j in 1...m {
                let similar = Float(similarity(lyricWords[i - 1].chars, heard[j - 1].0))
                similarities[i * width + j] = similar
                let diagonal = score[(i - 1) * width + j - 1] + (similar >= 0.6 ? 2 * similar : -0.8)
                let up = score[(i - 1) * width + j] + skipLyric
                let left = score[i * width + j - 1] + skipHeard
                if diagonal >= up && diagonal >= left {
                    score[i * width + j] = diagonal; move[i * width + j] = 0
                } else if up >= left {
                    score[i * width + j] = up; move[i * width + j] = 1
                } else {
                    score[i * width + j] = left; move[i * width + j] = 2
                }
            }
        }
        // Matched (lyric word, heard word) pairs, in order.
        var matches: [(lyric: Int, heard: Int)] = []
        var i = n, j = m
        while i > 0 && j > 0 {
            switch move[i * width + j] {
            case 0:
                if similarities[i * width + j] >= 0.6 { matches.append((i - 1, j - 1)) }
                i -= 1; j -= 1
            case 1: i -= 1
            default: j -= 1
            }
        }
        matches.reverse()

        // Per line: start from its first matched word (minus the words before
        // it), end at its last matched word.
        let count = lyrics.count
        var starts = [TimeInterval?](repeating: nil, count: count)
        var ends = [TimeInterval?](repeating: nil, count: count)
        var matchedWords = [Int](repeating: 0, count: count)
        for match in matches {
            let word = lyricWords[match.lyric], heardWord = heard[match.heard].1
            matchedWords[word.line] += 1
            if starts[word.line] == nil { starts[word.line] = max(0, heardWord.start - Double(word.position) * 0.3) }
            ends[word.line] = heardWord.end
        }
        // A line anchored by one short word out of many is unreliable.
        for line in 0..<count where starts[line] != nil {
            let total = max(1, lyrics[line].split(whereSeparator: { $0.isWhitespace }).count)
            if matchedWords[line] == 1 && total >= 4 { starts[line] = nil; ends[line] = nil }
        }
        // Keep anchors strictly increasing.
        var last: TimeInterval = -1
        for line in 0..<count {
            guard let start = starts[line] else { continue }
            if start <= last + 0.25 { starts[line] = nil; ends[line] = nil } else { last = start }
        }
        let anchored = starts.compactMap { $0 }.count
        guard anchored >= max(2, Int(Double(count) * 0.3)) else { return nil }

        // Lines between anchors share the gap by length; before the first and
        // after the last anchor they get about three seconds each.
        let weights = lyrics.map { Double($0.count) + 8 }
        var resolved = starts
        var previous: Int?
        for line in 0...count {
            guard line == count || resolved[line] != nil else { continue }
            let from = (previous ?? -1) + 1
            if from < line {
                if let previous, line < count, let a = resolved[previous], let b = resolved[line] {
                    let span = weights[previous..<line].reduce(0, +)
                    var time = a
                    for gap in from..<line {
                        time += (b - a) * weights[gap - 1] / span
                        resolved[gap] = time
                    }
                } else if previous == nil, line < count, let b = resolved[line] {
                    for gap in from..<line { resolved[gap] = max(0, b - Double(line - gap) * 3) }
                } else if let previous, let a = resolved[previous] {
                    for gap in from..<count { resolved[gap] = min(max(0, duration - 1), a + Double(gap - previous) * 3) }
                }
            }
            previous = line < count ? line : previous
        }

        var result: [LyricLine] = []
        let firstStart = resolved.first.flatMap { $0 } ?? 0
        if firstStart > 4 { result.append(LyricLine(time: 0, text: "")) }
        for line in 0..<count {
            guard let start = resolved[line] else { continue }
            let next = line + 1 < count ? resolved[line + 1] : nil
            var end = ends[line].map { $0 + 0.25 }
            if let value = end, let next, value > next { end = next }
            if let value = end, value <= start { end = nil }
            result.append(LyricLine(time: start, text: lyrics[line], end: end))
            // Long instrumental gap: pause dots instead of a lit, finished line.
            if let next, next - (end ?? start + 4) > 7 {
                result.append(LyricLine(time: (end ?? start + 4) + 0.5, text: ""))
            }
        }
        return result.sorted { $0.time < $1.time }
    }
}
