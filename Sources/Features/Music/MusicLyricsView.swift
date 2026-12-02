import SwiftUI
import UIKit

/// The parent player does not observe elapsed time. Only this small observer
/// reads the clock, and the column receives new state on line/word changes.
private struct LyricsClockObserver: View {
    let clock: MusicClock
    let update: (TimeInterval) -> Void
    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
            .onChange(of: clock.elapsed, initial: true) { _, time in update(time) }
    }
}

/// Focus keys shared with the player header.
enum MusicLyricsFocus {
    static let tab = "tab-lyrics"
    static let linePrefix = "lyrics-line-"
    static func isLine(_ key: String?) -> Bool { key?.hasPrefix(linePrefix) == true }
    static func index(_ key: String?) -> Int? {
        guard let key, key.hasPrefix(linePrefix) else { return nil }
        return Int(key.dropFirst(linePrefix.count))
    }
}

struct MusicLyricsColumn: View {
    let lyrics: TrackLyrics
    let clock: MusicClock
    let duration: TimeInterval
    let focus: FocusState<String?>.Binding
    let seek: (TimeInterval) -> Void

    private var mode: String {
        switch lyrics {
        case .synced: return "synced"
        case .plain, .youtube: return "plain"
        case .unavailable: return "unavailable"
        }
    }

    private var credit: String {
        if case .youtube(_, let source) = lyrics { return L("Lyrics: %@", source) }
        return L("Lyrics: LRCLIB")
    }

    var body: some View {
        VStack(alignment: .trailing, spacing: 8) {
            switch lyrics {
            case .synced(let lines):
                SyncedLyricsView(timeline: LyricsTimeline(lines: lines), estimated: false, clock: clock,
                                 duration: duration, focus: focus, seek: seek)
                    .accessibilityIdentifier("music.lyrics.synced")
            case .plain(let text), .youtube(let text, _):
                // Untimed text uses the same engine with estimated line times,
                // so it scrolls and highlights instead of sitting as a white wall.
                SyncedLyricsView(timeline: .estimated(text, duration: duration), estimated: true, clock: clock,
                                 duration: duration, focus: focus, seek: seek)
                    .accessibilityIdentifier("music.lyrics.plain")
            case .unavailable:
                // Loading placeholder: keeps the layout stable while the next
                // track's lyrics are resolved.
                Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if lyrics != .unavailable {
                Text(credit)
                    .font(Theme.Typography.detailItemMeta)
                    .foregroundStyle(.white.opacity(0.45))
                    .accessibilityIdentifier("music.lyrics.credit")
                    .accessibilityValue(mode)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .focusSection()
        .task {
            guard PerfProbe.enabled, ProcessInfo.processInfo.environment["CINE_PERF_LYRICS"] == "1" else { return }
            if let target = ProcessInfo.processInfo.environment["CINE_LYRICS_TEST_SEEK"].flatMap(Double.init) {
                for _ in 0..<120 {
                    guard !Task.isCancelled else { return }
                    if clock.elapsed >= target { break }
                    try? await Task.sleep(for: .milliseconds(250))
                }
                guard clock.elapsed >= target else { print("PERF music-lyrics seek timeout"); return }
            }
            try? await Task.sleep(for: .milliseconds(750))
            guard !Task.isCancelled else { return }
            PerfProbe.shared.mark("music-lyrics")
            try? await Task.sleep(for: .seconds(10))
            guard !Task.isCancelled else { return }
            PerfProbe.shared.mark("music-lyrics-done")
        }
    }
}

/// Apple Music–style column: the playing line is white and sung word by word,
/// every other line is gray and softly blurred by distance. Focus is driven by
/// the system focus engine only (no manual up/down focus jumps): while focus is
/// outside the lyrics only the playing line is focusable, so Down from the
/// header always lands on it; inside, the neighbours become focusable.
private struct SyncedLyricsView: View {
    let timeline: LyricsTimeline
    let estimated: Bool
    let clock: MusicClock
    let duration: TimeInterval
    let focus: FocusState<String?>.Binding
    let seek: (TimeInterval) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var playback = LyricsTimeline.Position(line: -1, word: -1, pauseStep: 0)
    @State private var browseIndex: Int?
    @State private var rowHeights: [CGFloat] = []
    private var anchor: Int { browseIndex ?? max(0, playback.line) }
    private var visible: Range<Int> {
        max(0, anchor - 3)..<min(timeline.lines.count, anchor + 6)
    }

    var body: some View {
        GeometryReader { geo in
            let contentWidth = geo.size.width
            let anchorY = max(120, min(geo.size.height - 100, 400 - geo.frame(in: .global).minY))
            let inLyrics = MusicLyricsFocus.isLine(focus.wrappedValue)
            ZStack(alignment: .topLeading) {
                ForEach(Array(visible), id: \.self) { index in
                    let distance = index - playback.line
                    let focused = focus.wrappedValue == key(index)
                    Button {
                        browseIndex = nil
                        seek(timeline.lines[index].time)
                    } label: {
                        label(index, active: distance == 0)
                            .frame(width: contentWidth, height: height(index), alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .disabled(!(inLyrics || index == max(0, playback.line)))
                    .focused(focus, equals: key(index))
                    .accessibilityIdentifier("music.lyrics.line.\(index)")
                    .accessibilityLabel(timeline.lines[index].text.isEmpty ? L("Instrumental pause") : timeline.lines[index].text)
                    .blur(radius: focused || abs(distance) <= 1 ? 0 : min(CGFloat(abs(distance) - 1) * 1.2, 3))
                    .opacity(opacity(distance, focused: focused))
                    .position(x: (contentWidth + 80) / 2, y: anchorY + offset(to: index))
                    .animation(reduceMotion ? nil : .timingCurve(0.22, 0.9, 0.24, 1, duration: 0.7)
                        .delay(Double(max(0, index - anchor)) * 0.05), value: anchor)
                    // Line-level lyrics light the whole line exactly at its time.
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: distance == 0)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.35), value: focused)
                }
            }
            .frame(width: contentWidth + 80, height: geo.size.height)
            // The mask extends 40pt past the text on each side, so only its
            // vertical edges fade; the horizontal glow is never cropped.
            .mask(LinearGradient(stops: [
                .init(color: .clear, location: 0), .init(color: .black, location: 0.2),
                .init(color: .black, location: 0.8), .init(color: .clear, location: 1)
            ], startPoint: .top, endPoint: .bottom))
            .offset(x: -40)
            .task(id: contentWidth) {
                let font = UIFont.systemFont(ofSize: 56, weight: .heavy)
                rowHeights = timeline.lines.map { line in
                    let bounds = (line.text as NSString).boundingRect(
                        with: CGSize(width: contentWidth, height: .greatestFiniteMagnitude),
                        options: [.usesLineFragmentOrigin, .usesFontLeading],
                        attributes: [.font: font], context: nil)
                    return max(100, min(232, ceil(bounds.height) + 24))
                }
            }
        }
        .background {
            LyricsClockObserver(clock: clock) { elapsed in
                let raw = timeline.position(at: elapsed, duration: duration)
                // Only line changes (and pause dots) re-render the column; word
                // progress is drawn by the active line itself at display rate.
                let next = LyricsTimeline.Position(line: raw.line, word: 0, pauseStep: raw.pauseStep)
                guard next != playback else { return }
                let previous = playback.line
                playback = next
                if browseIndex == nil, previous != next.line, next.line >= 0,
                   focus.wrappedValue == key(max(0, previous)) {
                    focus.wrappedValue = key(next.line)
                }
            }
        }
        .onChange(of: focus.wrappedValue) { _, value in
            guard let index = MusicLyricsFocus.index(value) else {
                browseIndex = nil
                return
            }
            if index == playback.line { browseIndex = nil }
            else if abs(index - anchor) > 1 { browseIndex = index }
        }
        .focusSection()
    }

    @ViewBuilder private func label(_ index: Int, active: Bool) -> some View {
        let words = timeline.words[index]
        if words.isEmpty {
            LyricPauseDots(active: active, step: active ? playback.pauseStep : 0)
        } else if active && !estimated && timeline.isWordTimed(index) {
            // Real word times: fill word by word, letters revealed smoothly.
            ActiveLyricLine(timeline: timeline, index: index, clock: clock, duration: duration)
        } else {
            LyricText(text: timeline.lines[index].text)
        }
    }

    private func opacity(_ distance: Int, focused: Bool) -> Double {
        if distance == 0 { return 1 }
        if focused { return 0.85 }
        if distance < 0 { return max(0.14, 0.3 - Double(-distance - 1) * 0.05) }
        return max(0.2, 0.42 - Double(distance - 1) * 0.05)
    }

    private func height(_ index: Int) -> CGFloat {
        rowHeights.indices.contains(index) ? rowHeights[index] : 100
    }

    private func offset(to index: Int) -> CGFloat {
        if index == anchor { return 0 }
        let start = min(index, anchor), end = max(index, anchor)
        let distance = (start..<end).reduce(CGFloat.zero) { total, row in
            total + max(100, (height(row) + height(row + 1)) / 2)
        }
        return index < anchor ? -distance : distance
    }

    private func key(_ index: Int) -> String { MusicLyricsFocus.linePrefix + String(index) }
}

/// Draws word progress at display rate between the player's 0.25 s clock
/// ticks, so the white fill glides instead of stepping.
private struct ActiveLyricLine: View {
    let timeline: LyricsTimeline
    let index: Int
    let clock: MusicClock
    let duration: TimeInterval
    @Environment(MusicPlayer.self) private var player
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var tickElapsed: TimeInterval = 0
    @State private var tickDate = Date()

    var body: some View {
        let playing = player.isPlaying
        TimelineView(.animation(minimumInterval: nil, paused: !playing || reduceMotion)) { context in
            let ahead = playing ? min(0.4, max(0, context.date.timeIntervalSince(tickDate))) : 0
            let position = timeline.position(at: tickElapsed + ahead, duration: duration)
            let progress: Double = position.line == index
                ? Double(max(0, position.word)) + (position.word >= 0 ? position.wordProgress : 0)
                : (position.line > index ? Double(timeline.words[index].count) : 0)
            LyricWordsText(words: timeline.words[index])
                .textRenderer(KaraokeTextRenderer(progress: progress))
        }
        .onChange(of: clock.elapsed, initial: true) { _, value in
            tickElapsed = value
            tickDate = .now
        }
    }
}

private struct LyricWordIndex: TextAttribute {
    let index: Int
}

private struct LyricText: View {
    let text: String
    var body: some View {
        Text(text).lyricLineStyle()
    }
}

private struct LyricWordsText: View {
    let words: [String]
    var body: some View {
        words.enumerated().reduce(Text("")) { result, pair in
            result + Text(pair.offset == 0 ? "" : " ") + Text(pair.element).customAttribute(LyricWordIndex(index: pair.offset))
        }
        .lyricLineStyle()
    }
}

private extension View {
    /// One fixed size for every lyric line: no scaling, up to three lines.
    func lyricLineStyle() -> some View {
        font(Theme.Typography.lyricsLine)
            .foregroundStyle(.white)
            .lineLimit(3)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Unsung words of the playing line are gray, sung words are white, and the
/// word being sung is revealed by a soft-edged gradient with a light glow.
private struct KaraokeTextRenderer: TextRenderer {
    var progress: Double
    var displayPadding: EdgeInsets { EdgeInsets(top: 20, leading: 24, bottom: 20, trailing: 24) }

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        for line in layout {
            for run in line {
                guard let word = run[LyricWordIndex.self] else {
                    context.draw(run)
                    continue
                }
                let fill = min(1, max(0, progress - Double(word.index)))
                let current = progress >= Double(word.index) && progress < Double(word.index + 1)
                if fill >= 1 && !current {
                    context.draw(run)
                    continue
                }
                var base = context
                base.opacity = 0.42
                base.draw(run)
                guard fill > 0 else { continue }
                let rect = run.typographicBounds.rect
                guard rect.width > 0 else { continue }
                var bright = context
                bright.addFilter(.shadow(color: .white.opacity(0.55), radius: 12))
                let edge = min(0.18, 14 / rect.width)
                bright.clipToLayer { mask in
                    mask.fill(Path(rect.insetBy(dx: -24, dy: -24)), with: .linearGradient(
                        Gradient(stops: [
                            .init(color: .white, location: max(0, fill - edge)),
                            .init(color: .clear, location: min(1, fill + edge))
                        ]),
                        startPoint: CGPoint(x: rect.minX, y: rect.midY),
                        endPoint: CGPoint(x: rect.maxX, y: rect.midY)))
                }
                bright.draw(run)
            }
        }
    }
}

private struct LyricPauseDots: View {
    let active: Bool
    let step: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 16) {
            ForEach(0..<3) { index in
                let value = active ? min(1, max(0.35, Double(step) / 4 - Double(index) + 0.35)) : 0.35
                Circle().fill(.white).frame(width: 18, height: 18)
                    .opacity(value)
                    .scaleEffect(0.75 + value * 0.25)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.28), value: step)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
