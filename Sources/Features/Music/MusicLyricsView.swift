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
    /// The track, so untimed text can be timed from its vocals (LyricsVoiceSync).
    var item: MusicItem? = nil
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
        let source: String
        if case .youtube(_, let name) = lyrics { source = name } else { source = "LRCLIB" }
        if let item, let text = untimedText, LyricsVoiceSync.shared.isWorking(on: item, text: text) {
            return L("Lyrics: %@ · syncing to the voice…", source)
        }
        if case .youtube = lyrics { return L("Lyrics: %@", source) }
        return L("Lyrics: LRCLIB")
    }

    /// Text without timings from every source.
    private var untimedText: String? {
        switch lyrics {
        case .plain(let text), .youtube(let text, _): return text
        default: return nil
        }
    }

    /// Line times found in the vocals for untimed text, once ready.
    private var voiceLines: [LyricLine]? {
        guard let item, let text = untimedText else { return nil }
        return LyricsVoiceSync.shared.lines(for: item, text: text)
    }

    var body: some View {
        VStack(alignment: .trailing, spacing: 8) {
            switch lyrics {
            case .synced(let lines):
                SyncedLyricsView(timeline: LyricsTimeline(lines: lines), estimated: false, clock: clock,
                                 duration: duration, focus: focus, seek: seek)
                    .accessibilityIdentifier("music.lyrics.synced")
            case .plain(let text), .youtube(let text, _):
                if let lines = voiceLines {
                    // Timed from the vocals on this device.
                    SyncedLyricsView(timeline: LyricsTimeline(lines: lines), estimated: false, clock: clock,
                                     duration: duration, focus: focus, seek: seek)
                        .id("voice")
                        .accessibilityIdentifier("music.lyrics.synced")
                } else {
                    // Until then: line times estimated from the text length over
                    // the real track length.
                    SyncedLyricsView(timeline: .estimated(text, duration: duration), estimated: true, clock: clock,
                                     duration: duration, focus: focus, seek: seek)
                        .accessibilityIdentifier("music.lyrics.plain")
                }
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
        .task(id: (item?.id ?? "") + (untimedText == nil ? "" : "#untimed")) {
            guard let item, let text = untimedText else { return }
            LyricsVoiceSync.shared.request(item, text: text, duration: duration,
                                           language: MusicPlayer.shared.catalogLanguage)
        }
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
/// every other line is gray and softly blurred by distance.
///
/// All lines live in ONE vertical stack with a fixed gap and move by the same
/// offset in a wave (lower lines start a moment later, so gaps only open and a
/// line can never slide over its neighbour). Every line keeps the same view
/// (no view swap when it becomes the playing line), so nothing cross-fades on
/// top of anything else. Lines are text only, never focusable: focus stays on
/// the player and the tabs.
private struct SyncedLyricsView: View {
    let timeline: LyricsTimeline
    let estimated: Bool
    let clock: MusicClock
    let duration: TimeInterval
    let focus: FocusState<String?>.Binding
    let seek: (TimeInterval) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var playback = LyricsTimeline.Position(line: -1, word: -1, pauseStep: 0)
    /// Height of every line, from the real layout (an offset never changes it).
    @State private var heights: [Int: CGFloat] = [:]
    /// A seek over many lines snaps instead of sliding the whole column.
    @State private var jump = false
    @State private var forward = true
    private var anchor: Int { max(0, playback.line) }
    private static let lineGap: CGFloat = 44

    private func prepareMove(to target: Int) {
        guard target != anchor else { return }
        forward = target > anchor
        jump = abs(target - anchor) > 4
    }

    /// Apple Music–like spring (response 0.63 s, slightly under-damped).
    private var moveAnimation: Animation? {
        reduceMotion || jump ? nil : .spring(response: 0.63, dampingFraction: 0.83)
    }

    /// The wave: moving on, the line that just ended and everything above it
    /// start together, and each line below follows 50 ms after the one above.
    /// Lower lines always lag, so gaps only open, lines never close in.
    private func rowAnimation(_ index: Int) -> Animation? {
        guard let base = moveAnimation else { return nil }
        guard forward else { return base }
        let step = min(max(index - (anchor - 1), 0), 8)
        return step == 0 ? base : base.delay(Double(step) * 0.05)
    }

    private func top(of index: Int) -> CGFloat {
        (0..<index).reduce(CGFloat.zero) { $0 + (heights[$1] ?? 0) + Self.lineGap }
    }

    var body: some View {
        GeometryReader { geo in
            let contentWidth = geo.size.width
            // The playing line starts a fifth down the column, with a sung line
            // visible above it (Apple Music). The first lines start right at the
            // top: the stack never sits lower than the column's top edge.
            let anchorY = max(90, geo.size.height * 0.2)
            let shift = min(0, anchorY - top(of: anchor))
            // The top edge fades only once lines have moved up past it.
            let fadeTop = min(geo.size.height * 0.12, -shift)
            VStack(alignment: .leading, spacing: Self.lineGap) {
                ForEach(timeline.lines.indices, id: \.self) { index in
                    let distance = index - playback.line
                    row(index, distance: distance)
                        .frame(width: contentWidth, alignment: .leading)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { value in
                            if heights[index] != value { heights[index] = value }
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityIdentifier("music.lyrics.line.\(index)")
                        .accessibilityLabel(timeline.lines[index].text.isEmpty ? L("Instrumental pause") : timeline.lines[index].text)
                        .blur(radius: blur(distance))
                        .opacity(opacity(distance))
                        // Every line moves by the same amount, each on its own
                        // slightly later start (rowAnimation).
                        .offset(y: shift)
                        .animation(rowAnimation(index), value: anchor)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 40)
            .frame(width: contentWidth + 80, height: geo.size.height, alignment: .top)
            // The mask extends 40pt past the text on each side, so only its
            // vertical edges fade; the horizontal glow is never cropped.
            .mask {
                VStack(spacing: 0) {
                    LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                        .frame(height: fadeTop)
                    Rectangle().fill(.black)
                    LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                        .frame(height: geo.size.height * 0.18)
                }
            }
            .animation(moveAnimation, value: anchor)
            .offset(x: -40)
        }
        .background {
            LyricsClockObserver(clock: clock) { elapsed in
                let raw = timeline.position(at: elapsed, duration: duration)
                // Only line changes (and pause dots) re-render the column; word
                // progress is drawn by the playing line itself at display rate.
                let next = LyricsTimeline.Position(line: raw.line, word: 0, pauseStep: raw.pauseStep)
                guard next != playback else { return }
                prepareMove(to: max(0, next.line))
                playback = next
            }
        }
    }

    @ViewBuilder private func row(_ index: Int, distance: Int) -> some View {
        if timeline.words[index].isEmpty {
            LyricPauseDots(active: distance == 0, step: distance == 0 ? playback.pauseStep : 0)
        } else {
            // Karaoke: a soft gradient edge moves through the letters. Word
            // times from the source when it has them, otherwise spread over the
            // line by characters (LyricsTimeline.position).
            LyricLineView(timeline: timeline, index: index, active: distance == 0, sung: distance < 0,
                          clock: clock, duration: duration)
        }
    }

    private func opacity(_ distance: Int) -> Double {
        if distance == 0 { return 1 }
        // Apple Music: only the playing line is lit; sung and coming lines are
        // the same dim grey, fading a little with distance.
        return max(0.16, 0.3 - Double(abs(distance) - 1) * 0.035)
    }

    private func blur(_ distance: Int) -> CGFloat {
        let value = abs(distance)
        guard value >= 2, value <= 6 else { return 0 }
        return min(CGFloat(value - 1) * 1.2, 3)
    }
}

/// One lyric line. The same view whether it is playing, sung or coming, so a
/// line never swaps views (and never cross-fades two copies of itself). Only
/// the playing line follows the clock and redraws at display rate.
private struct LyricLineView: View {
    let timeline: LyricsTimeline
    let index: Int
    let active: Bool
    let sung: Bool
    let clock: MusicClock
    let duration: TimeInterval
    @Environment(MusicPlayer.self) private var player
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var tickElapsed: TimeInterval = 0
    @State private var tickDate = Date()

    var body: some View {
        let running = active && player.isPlaying && !reduceMotion
        let words = timeline.words[index]
        TimelineView(.animation(minimumInterval: nil, paused: !running)) { context in
            let progress: Double = {
                guard active else { return sung ? Double(words.count) : 0 }
                let ahead = running ? min(0.4, max(0, context.date.timeIntervalSince(tickDate))) : 0
                let position = timeline.position(at: tickElapsed + ahead, duration: duration)
                if position.line == index {
                    return Double(max(0, position.word)) + (position.word >= 0 ? position.wordProgress : 0)
                }
                return position.line > index ? Double(words.count) : 0
            }()
            LyricWordsText(words: words)
                .textRenderer(KaraokeTextRenderer(progress: progress, unsungOpacity: active ? 0.3 : 1))
        }
        // Only the playing line reads the clock.
        .onChange(of: active ? clock.elapsed : -1, initial: true) { _, value in
            guard value >= 0 else { return }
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
    /// Unsung words of the playing line are dim; other lines draw at full
    /// strength (the row itself is dimmed). Animated, so a line that starts
    /// or stops playing changes smoothly together with the row's opacity.
    var unsungOpacity: Double = 0.3
    var animatableData: Double {
        get { unsungOpacity }
        set { unsungOpacity = newValue }
    }
    var displayPadding: EdgeInsets { EdgeInsets(top: 20, leading: 24, bottom: 20, trailing: 24) }

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        for line in layout {
            for run in line {
                guard let word = run[LyricWordIndex.self] else {
                    context.draw(run)
                    continue
                }
                let fill = min(1, max(0, progress - Double(word.index)))
                // A sung word rises a few points as it lights up, like Apple Music.
                let lift = -3 * CGFloat(fill * fill * (3 - 2 * fill))
                if fill >= 1 {
                    var sung = context
                    sung.translateBy(x: 0, y: lift)
                    sung.draw(run)
                    continue
                }
                var base = context
                base.opacity = unsungOpacity
                base.translateBy(x: 0, y: lift)
                base.draw(run)
                guard fill > 0 else { continue }
                let rect = run.typographicBounds.rect
                guard rect.width > 0 else { continue }
                var bright = context
                bright.translateBy(x: 0, y: lift)
                bright.addFilter(.shadow(color: .white.opacity(0.5), radius: 10))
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
