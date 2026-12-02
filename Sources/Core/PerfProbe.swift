import Foundation
import OSLog
import QuartzCore
import UIKit

/// Frame-pacing probe for real devices. Launch with CINE_PERF=1 (devicectl --console):
/// prints frame stats per phase. With CINE_PERF_AUTOPILOT=1 it also drives the home
/// screen (hero slides, then focus down the shelves and right along a row).
@MainActor final class PerfProbe: NSObject {
    static let enabled = ProcessInfo.processInfo.environment["CINE_PERF"] == "1"
    static let autopilot = enabled && ProcessInfo.processInfo.environment["CINE_PERF_AUTOPILOT"] == "1"
    static let homeHorizontal = enabled && ProcessInfo.processInfo.environment["CINE_PERF_AUTOPILOT"] == "home-horizontal"
    static let musicAutopilot = enabled && ProcessInfo.processInfo.environment["CINE_PERF_AUTOPILOT"] == "music"
    /// One launch: 3 rows on the movie Home, then 3 rows on the Music home,
    /// right and back left along each (CINE_PERF=1 CINE_PERF_AUTOPILOT=rows).
    static let rowsAutopilot = enabled && ProcessInfo.processInfo.environment["CINE_PERF_AUTOPILOT"] == "rows"
    /// Perf runs are silent: every trailer / preview volume goes through this.
    nonisolated static func volume(_ value: Float) -> Float { enabled ? 0 : value }
    /// Work counted per phase (body evaluations, decodes, downloads, fetches).
    nonisolated static func count(_ name: String, ms: Double = 0) {
        guard enabled else { return }
        PerfCounters.shared.add(name, ms: ms)
    }
    static let shared = PerfProbe()

    enum Step: Equatable { case heroNext, focusShelf(Int), focusRight(Int), homeHorizontalSetup, homeHorizontalRight(Int), musicOpen, musicRight(Int), musicDown(Int), musicAlbum, musicBack, musicRail(Bool), homeRowSetup(Int), musicHomeFocus(row: String, index: Int), libraryOpen, libraryFocus(Int), libraryTabs }
    static let steps = NotificationCenter.default.publisher(for: Notification.Name("CinePerfStep"))
    static func post(_ step: Step) {
        NotificationCenter.default.post(name: Notification.Name("CinePerfStep"), object: nil, userInfo: ["step": step])
    }

    private var link: CADisplayLink?
    private var last: CFTimeInterval = 0
    private var phase = "idle"
    private var frames = 0, hitches = 0, hitchTime: CFTimeInterval = 0, maxFrame: CFTimeInterval = 0, total: CFTimeInterval = 0
    private var expected: CFTimeInterval = 1.0 / 60
    private var musicOpenedAt: CFTimeInterval?
    private var musicFirstRow: String?
    private var musicCoverKeys = Set<String>()
    private var pendingMusicCovers: [String: [Int: CFTimeInterval]] = [:]
    private var musicExpectedCovers = 0
    private var musicRows: [(String, [MusicItem])] = []
    private var musicRowsReady = false
    private var libraryCount: Int?
    func libraryReady(count: Int) {
        guard Self.rowsAutopilot, count > 0 else { return }
        libraryCount = count
    }
    func libraryFocusLog(_ text: String) {
        guard Self.rowsAutopilot else { return }
        print("PERF library focus " + text)
    }
    private var albumReady = false
    private var mountedMusicCards: [String: Set<Int>] = [:]
    private var homeHorizontalCount: Int?
    func homeHorizontalReady(row: String, count: Int) {
        homeHorizontalCount = count
        print("PERF home-horizontal row=\(row) count=\(count)")
    }

    func musicCardMounted(row: String, index: Int) {
        guard Self.musicAutopilot else { return }
        mountedMusicCards[row, default: []].insert(index)
    }

    func setMusicRows(_ rows: [(String, [MusicItem])]) {
        guard Self.musicAutopilot || Self.rowsAutopilot else { return }
        musicRows = rows.filter { !$0.1.isEmpty }
        musicRowsReady = !musicRows.isEmpty
        if musicFirstRow == nil, let row = musicRows.first {
            musicFirstRow = row.0
            musicExpectedCovers = min(6, row.1.count)
        }
        finishFirstCoversIfReady()
    }

    func musicCoverShown(row: String, index: Int, key: String) {
        guard Self.musicAutopilot, musicOpenedAt != nil, index < 6 else { return }
        if pendingMusicCovers[row]?[index] == nil {
            pendingMusicCovers[row, default: [:]][index] = CACurrentMediaTime()
        }
        finishFirstCoversIfReady()
    }

    private func finishFirstCoversIfReady() {
        guard let row = musicFirstRow, let start = musicOpenedAt,
              musicExpectedCovers > 0 else { return }
        let shown = (pendingMusicCovers[row] ?? [:]).filter { $0.key < musicExpectedCovers }
        musicCoverKeys = Set(shown.keys.map(String.init))
        guard shown.count == musicExpectedCovers, let end = shown.values.max() else { return }
        print(String(format: "PERF music-first-covers ms=%.0f count=%d", max(0, end-start)*1000, shown.count))
        musicOpenedAt = nil
    }
    func musicAlbumReady() { if Self.musicAutopilot { albumReady = true } }
    func musicTarget(row: Int, column: Int) -> (String, Int)? {
        guard !musicRows.isEmpty else { return nil }
        let row = musicRows[min(max(row, 0), musicRows.count-1)]
        return (row.0, min(max(column, 0), min(row.1.count, MusicPerfOptions.previewLimit)-1))
    }
    func musicHorizontalTarget(column: Int) -> (String, Int)? {
        // The baseline was the likes shelf. New releases can appear between runs
        // and have fewer than 21 items; measure the same row whenever available.
        guard let row = musicRows.first(where: { $0.0 == "likes" && $0.1.count >= 21 })
                ?? musicRows.first(where: { $0.1.count >= 21 })
                ?? musicRows.first else { return nil }
        let limit = min(row.1.count, MusicPerfOptions.previewLimit)
        // The 12-card experiment reverses direction after the end to keep 20 moves.
        let index = MusicPerfOptions.off("lazy") && column >= limit
            ? max(0, 2 * (limit - 1) - column) : min(max(column, 0), limit - 1)
        return (row.0, index)
    }
    func musicAlbumTarget() -> MusicItem? {
        musicRows.flatMap { $0.1 }.first { $0.kind == .album || $0.kind == .single }
    }

    func start() {
        guard Self.enabled, link == nil else { return }
        // Autopilot steps are not remote input: keep the TV awake for the run.
        UIApplication.shared.isIdleTimerDisabled = true
        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        self.link = link
        let screen = UIScreen.main
        print("PERF display maxFPS=\(screen.maximumFramesPerSecond) mode=\(screen.currentMode.map { "\($0.size)" } ?? "-") scale=\(screen.scale)")
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1))
            print("PERF display link duration=\(String(format: "%.2f", link.duration * 1000))ms target=\(String(format: "%.2f", (link.targetTimestamp - link.timestamp) * 1000))ms")
        }
        print("PERF probe started off=\(MusicPerfOptions.disabled.sorted().joined(separator: ","))")
        if Self.autopilot { Task { await runAutopilot() } }
        if Self.musicAutopilot { Task { await runMusicAutopilot() } }
        if Self.homeHorizontal { Task { await runHomeHorizontal() } }
        if Self.rowsAutopilot { Task { await runRows() } }
    }

    func mark(_ name: String) {
        report()
        phase = name
    }

    @objc private func tick(_ link: CADisplayLink) {
        let now = link.timestamp
        expected = max(1.0 / 120, link.targetTimestamp - link.timestamp)
        defer { last = now }
        guard last > 0 else { return }
        let delta = now - last
        frames += 1
        total += delta
        maxFrame = max(maxFrame, delta)
        if delta > expected * 1.5 { hitches += 1; hitchTime += delta - expected }
    }

    private func report() {
        guard frames > 0 else { return }
        let fps = Double(frames) / max(total, 0.001)
        let summary = String(format: "PERF phase=%@ secs=%.1f fps=%.1f hitches=%d hitchMs/s=%.1f maxFrameMs=%.0f",
                     phase, total, fps, hitches, hitchTime * 1000 / max(total, 0.001), maxFrame * 1000)
        print(summary)
        Logger(subsystem: AppIdentity.bundleID, category: "performance").notice("\(summary, privacy: .public)")
        let work = PerfCounters.shared.drain()
        if !work.isEmpty {
            let line = "PERF work phase=" + phase + " " + work.sorted { $0.key < $1.key }
                .map { String(format: "%@=%d/%.0fms", $0.key, $0.value.count, $0.value.ms) }.joined(separator: " ")
            print(line)
            Logger(subsystem: AppIdentity.bundleID, category: "performance").notice("\(line, privacy: .public)")
        }
        frames = 0; hitches = 0; hitchTime = 0; maxFrame = 0; total = 0
    }

    private func runMusicAutopilot() async {
        try? await Task.sleep(for: .seconds(12))
        mark("music-open")
        musicOpenedAt = CACurrentMediaTime()
        Self.post(.musicOpen)
        if ProcessInfo.processInfo.environment["CINE_PERF_OPEN_ONLY"] == "1" {
            try? await Task.sleep(for: .seconds(1))
            mark("done")
            print("PERF music-open-only finished")
            return
        }
        for _ in 0..<120 {
            if musicRowsReady && (musicOpenedAt == nil || MusicPerfOptions.off("art")) { break }
            try? await Task.sleep(for: .milliseconds(250))
        }
        if musicOpenedAt != nil {
            if MusicPerfOptions.off("art") { print("PERF music-first-covers SKIPPED art disabled") }
            else { print("PERF music-first-covers TIMEOUT count=\(musicCoverKeys.count)/\(musicExpectedCovers)") }
            musicOpenedAt = nil
        }
        print("PERF music-rows count=\(musicRows.count) firstItems=\(musicRows.first?.1.count ?? 0)")
        let shots = ProcessInfo.processInfo.environment["CINE_PERF_SHOTS"] == "1"
        if shots {
            print("PERF shot=feed")
            try? await Task.sleep(for: .seconds(8))
        }
        Self.post(.musicRight(0))
        try? await Task.sleep(for: .milliseconds(500))
        print("PERF music-horizontal row=\(musicHorizontalTarget(column: 0)?.0 ?? "unavailable") lastIndex=\(musicHorizontalTarget(column: 20)?.1 ?? -1)")
        if let row = musicHorizontalTarget(column: 0)?.0 {
            print("PERF music-mounted row=\(row) before=\(mountedMusicCards[row]?.count ?? 0)")
        }
        mark("music-swipe-right")
        for column in 1...20 {
            Self.post(.musicRight(column))
            try? await Task.sleep(for: .milliseconds(400))
            if shots && column == 10 {
                print("PERF shot=swipe-10")
                try? await Task.sleep(for: .seconds(8))
            }
        }
        mark("music-swipe-down")
        if let row = musicHorizontalTarget(column: 0)?.0 {
            print("PERF music-mounted row=\(row) cumulative=\(mountedMusicCards[row]?.count ?? 0)")
        }
        if ProcessInfo.processInfo.environment["CINE_PERF_HORIZONTAL_ONLY"] == "1" {
            print("PERF music-autopilot finished")
            return
        }
        let count = musicRows.count
        for row in 0..<count {
            Self.post(.musicDown(row))
            try? await Task.sleep(for: .milliseconds(700))
        }
        mark("music-album-open")
        albumReady = false
        if musicAlbumTarget() != nil {
            Self.post(.musicAlbum)
            for _ in 0..<40 {
                if albumReady { break }
                try? await Task.sleep(for: .milliseconds(250))
            }
            print("PERF music-album-ready=\(albumReady)")
            if shots && albumReady {
                print("PERF shot=album")
                try? await Task.sleep(for: .seconds(8))
            }
            try? await Task.sleep(for: .seconds(2))
            Self.post(.musicBack)
            try? await Task.sleep(for: .seconds(2))
        } else {
            print("PERF music-album-unavailable")
        }
        mark("music-rail")
        Self.post(.musicRail(true))
        try? await Task.sleep(for: .seconds(2))
        Self.post(.musicRail(false))
        try? await Task.sleep(for: .seconds(2))
        mark("done")
        print("PERF music-autopilot finished")
    }

    private var homeRowReady: (row: String, count: Int)?
    func homeRowReady(row: String, count: Int) {
        homeRowReady = (row, count)
        print("PERF rows home row=\(row) count=\(count)")
    }

    private func runRows() async {
        try? await Task.sleep(for: .seconds(14))
        for row in 0..<3 {
            homeRowReady = nil
            Self.post(.homeRowSetup(row))
            for _ in 0..<40 where homeRowReady == nil { try? await Task.sleep(for: .milliseconds(250)) }
            guard let ready = homeRowReady, ready.count > 1 else { print("PERF rows home row=\(row) unavailable"); continue }
            try? await Task.sleep(for: .milliseconds(800))
            let last = min(ready.count - 1, 15)
            mark("home-row\(row)-right")
            for index in 1...last { Self.post(.homeHorizontalRight(index)); try? await Task.sleep(for: .milliseconds(400)) }
            mark("home-row\(row)-left")
            for index in stride(from: last - 1, through: 0, by: -1) { Self.post(.homeHorizontalRight(index)); try? await Task.sleep(for: .milliseconds(400)) }
            mark("home-row\(row)-idle")
        }
        mark("music-open")
        Self.post(.musicOpen)
        for _ in 0..<80 where !musicRowsReady { try? await Task.sleep(for: .milliseconds(250)) }
        try? await Task.sleep(for: .seconds(2))
        print("PERF rows music count=\(musicRows.count)")
        for row in musicRows.prefix(3) {
            Self.post(.musicHomeFocus(row: row.0, index: 0))
            try? await Task.sleep(for: .milliseconds(800))
            let last = min(row.1.count - 1, 15)
            guard last > 0 else { continue }
            mark("music-\(row.0)-right")
            for index in 1...last { Self.post(.musicHomeFocus(row: row.0, index: index)); try? await Task.sleep(for: .milliseconds(400)) }
            mark("music-\(row.0)-left")
            for index in stride(from: last - 1, through: 0, by: -1) { Self.post(.musicHomeFocus(row: row.0, index: index)); try? await Task.sleep(for: .milliseconds(400)) }
            mark("music-\(row.0)-idle")
        }
        // Аудиотека: albums grid, 6 per row. Right along the first row, then down
        // the first column and back up, then the category bar.
        mark("library-open")
        Self.post(.libraryOpen)
        for _ in 0..<40 where libraryCount == nil { try? await Task.sleep(for: .milliseconds(250)) }
        try? await Task.sleep(for: .seconds(2))
        if let count = libraryCount, count > 12 {
            print("PERF rows library count=\(count)")
            Self.post(.libraryFocus(0))
            try? await Task.sleep(for: .milliseconds(800))
            mark("library-right")
            for index in 1...5 { Self.post(.libraryFocus(index)); try? await Task.sleep(for: .milliseconds(400)) }
            mark("library-down")
            let rows = min(count / 6, 12)
            for row in 1..<rows { Self.post(.libraryFocus(row * 6)); try? await Task.sleep(for: .milliseconds(400)) }
            mark("library-up")
            for row in stride(from: rows - 2, through: 0, by: -1) { Self.post(.libraryFocus(row * 6)); try? await Task.sleep(for: .milliseconds(400)) }
            mark("library-idle")
            Self.post(.libraryTabs)
            try? await Task.sleep(for: .seconds(1))
        } else { print("PERF rows library unavailable") }
        mark("done")
        print("PERF rows finished")
    }

    private func runHomeHorizontal() async {
        try? await Task.sleep(for: .seconds(12))
        Self.post(.homeHorizontalSetup)
        for _ in 0..<40 {
            if homeHorizontalCount != nil { break }
            try? await Task.sleep(for: .milliseconds(250))
        }
        guard let count = homeHorizontalCount, count >= 21 else {
            print("PERF home-horizontal unavailable")
            return
        }
        try? await Task.sleep(for: .milliseconds(500))
        mark("home-swipe-right")
        for index in 1...20 {
            Self.post(.homeHorizontalRight(index))
            try? await Task.sleep(for: .milliseconds(400))
        }
        mark("done")
        print("PERF home-horizontal finished")
    }

    private func runAutopilot() async {
        try? await Task.sleep(for: .seconds(14))
        mark("idle-hero")
        try? await Task.sleep(for: .seconds(4))
        mark("hero-swipe")
        for _ in 0..<8 {
            Self.post(.heroNext)
            try? await Task.sleep(for: .milliseconds(1300))
        }
        mark("feed-down")
        for shelf in 0..<14 {
            Self.post(.focusShelf(shelf))
            try? await Task.sleep(for: .milliseconds(700))
        }
        mark("row-right")
        for item in 1...12 {
            Self.post(.focusRight(item))
            try? await Task.sleep(for: .milliseconds(400))
        }
        mark("feed-up")
        for shelf in stride(from: 13, through: 0, by: -1) {
            Self.post(.focusShelf(shelf))
            try? await Task.sleep(for: .milliseconds(500))
        }
        mark("done")
        report()
        print("PERF autopilot finished")
    }
}

/// Thread-safe per-phase work counters for PerfProbe (only used when CINE_PERF=1).
final class PerfCounters: @unchecked Sendable {
    static let shared = PerfCounters()
    private let lock = NSLock()
    private var values: [String: (count: Int, ms: Double)] = [:]
    func add(_ name: String, ms: Double) {
        lock.lock(); defer { lock.unlock() }
        let old = values[name] ?? (0, 0)
        values[name] = (old.count + 1, old.ms + ms)
    }
    func drain() -> [String: (count: Int, ms: Double)] {
        lock.lock(); defer { lock.unlock() }
        let result = values
        values = [:]
        return result
    }
}
