import SwiftUI
import UIKit
import Observation

/// Tracks the last remote interaction. After a minute without input, while
/// music plays, the «Now Playing» screensaver appears; the first press or
/// swipe only dismisses it (it is never passed on to the screen below).
@MainActor @Observable final class MusicIdleMonitor {
    static let shared = MusicIdleMonitor()
    static let delay: TimeInterval = 60
    private(set) var showing = false
    @ObservationIgnored private(set) var lastInteraction = Date()

    /// Returns true when the press was consumed to dismiss the screensaver.
    func touch() -> Bool {
        lastInteraction = Date()
        guard showing else { return false }
        withAnimation(.easeOut(duration: 0.35)) { showing = false }
        return true
    }
    func show() {
        guard !showing else { return }
        withAnimation(.easeIn(duration: 1.2)) { showing = true }
    }
    func hide() {
        lastInteraction = Date()
        showing = false
    }
}

/// Window-level recognizer: notes every press and touch without blocking it,
/// except the one that dismisses the screensaver.
private final class MusicIdleRecognizer: UIGestureRecognizer {
    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        cancelsTouchesInView = true
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        requiresExclusiveTouchType = false
        // Every remote button and the clickpad, not only the default select.
        allowedPressTypes = [UIPress.PressType.menu, .select, .playPause, .upArrow, .downArrow, .leftArrow, .rightArrow,
                             .pageUp, .pageDown, .tvRemoteOneTwoThree, .tvRemoteFourColors]
            .map { NSNumber(value: $0.rawValue) }
        allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirect.rawValue), NSNumber(value: UITouch.TouchType.direct.rawValue)]
    }
    private func handle() {
        let consumed = MainActor.assumeIsolated { MusicIdleMonitor.shared.touch() }
        state = consumed ? .recognized : .failed
    }
    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent) { handle() }
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) { handle() }
    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { state == .recognized }
    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }
}

/// Installs the recognizer on the window that hosts it (once).
struct MusicIdleInstaller: UIViewRepresentable {
    final class Probe: UIView {
        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard let window, !(window.gestureRecognizers ?? []).contains(where: { $0 is MusicIdleRecognizer }) else { return }
            window.addGestureRecognizer(MusicIdleRecognizer(target: nil, action: nil))
        }
    }
    func makeUIView(context: Context) -> Probe {
        let view = Probe()
        view.isUserInteractionEnabled = false
        return view
    }
    func updateUIView(_ view: Probe, context: Context) {}
}

/// The screensaver as shown: it takes focus itself, so any remote input
/// reaches it and closes it, even when the window recognizer above misses the
/// press. Before, the cover was a non-focusable layer over a still-focused
/// page: presses went to the hidden page (Back closed the player under it)
/// and the screensaver stayed, so nothing seemed to work.
struct MusicIdleOverlay: View {
    let item: MusicItem
    @FocusState private var focused: Bool

    var body: some View {
        MusicIdleScreen(item: item)
            .overlay {
                Color.clear
                    .contentShape(Rectangle())
                    .focusable()
                    .focused($focused)
                    .focusEffectDisabled()
                    .onTapGesture(perform: close)
                    .onExitCommand(perform: close)
                    .onMoveCommand { _ in close() }
                    .onPlayPauseCommand(perform: close)
                    .accessibilityLabel(Text(item.title))
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { close() }
            }
            .ignoresSafeArea()
            .defaultFocus($focused, true)
            .onAppear {
                focused = true
                Task { @MainActor in
                    for _ in 0..<5 where !focused {
                        try? await Task.sleep(for: .milliseconds(60))
                        focused = true
                    }
                }
            }
    }

    private func close() {
        if !MusicIdleMonitor.shared.touch() { MusicIdleMonitor.shared.hide() }
    }
}

/// Apple-style screensaver: the cover centred with equal space above and below,
/// the title in the bottom margin, a slowly turning blurred copy of the cover
/// behind it with drifting colour patches taken from the cover itself.
struct MusicIdleScreen: View {
    let item: MusicItem
    @State private var turning = false
    @State private var drifting = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            // Oversized layers live in their own fixed 1920×1080 box so they
            // never size (and shift) the cover and the title.
            ZStack {
                // No fill of its own: the app's shared background (as on Home)
                // shows through, with the soft blurred cover over it.
                MusicArtwork(item: item, size: 120)
                    .frame(width: 2400, height: 2400)
                    .blur(radius: 60)
                    .saturation(1.5)
                    .scaleEffect(drifting ? 1.12 : 1)
                    .rotationEffect(.degrees(turning ? 360 : 0))
                    .opacity(0.6)
                ForEach(0..<4, id: \.self) { i in
                    patch(i)
                }
                // Board 16 vignette: clear at the left-centre, darker towards the edges.
                RadialGradient(colors: [.clear, Color(red: 10 / 255, green: 4 / 255, blue: 18 / 255).opacity(0.3)],
                               center: UnitPoint(x: 0.3, y: 0.5), startRadius: 0, endRadius: 1300)
            }
            .frame(width: 1920, height: 1080)
            .clipped()
            VStack(spacing: 0) {
                MusicArtwork(item: item, size: 1480)
                    .frame(width: 740, height: 740)
                    .clipShape(.rect(cornerRadius: 30, style: .continuous))
                    .shadow(color: .black.opacity(0.5), radius: 45, y: 30)
                    .id(item.id)
                    .transition(.opacity)
                // Board 16: title 38 bold, artist 28 at 66 %, no «…» (marquee).
                VStack(spacing: 6) {
                    Marquee(item.title, active: true)
                        .font(.system(size: 38, weight: .bold))
                    Marquee(MusicCatalogMatch.artist(item), active: true)
                        .font(.system(size: 28))
                        .foregroundStyle(.white.opacity(0.66))
                }
                .padding(.top, 26)
                .frame(maxWidth: 1400)
                Spacer(minLength: 0)
            }
            .padding(.top, 170)
            .foregroundStyle(.white)
        }
        .frame(width: 1920, height: 1080)
        .clipped()
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .animation(.easeInOut(duration: 1.5), value: item.id)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.linear(duration: 120).repeatForever(autoreverses: false)) { turning = true }
            withAnimation(.easeInOut(duration: 14).repeatForever(autoreverses: true)) { drifting = true }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(L("Now Playing") + ": " + item.title + ", " + MusicCatalogMatch.artist(item))
    }

    /// A small, heavily blurred crop of the cover drifting around the screen.
    private func patch(_ i: Int) -> some View {
        let start: [CGSize] = [.init(width: -620, height: -300), .init(width: 640, height: -260),
                               .init(width: -520, height: 340), .init(width: 600, height: 320)]
        let end: [CGSize] = [.init(width: -360, height: 120), .init(width: 300, height: 160),
                             .init(width: -180, height: -120), .init(width: 420, height: -160)]
        let durations: [Double] = [26, 31, 34, 37]
        return MusicArtwork(item: item, size: 60)
            .frame(width: 760, height: 760)
            .scaleEffect(x: i.isMultiple(of: 2) ? 1.4 : -1.4, y: 1.4)
            // Clip first, then blur, so the patch has soft edges.
            .clipShape(Circle())
            .blur(radius: 90)
            .opacity(0.55)
            .offset(drifting ? end[i] : start[i])
            .animation(reduceMotion ? nil : .easeInOut(duration: durations[i]).repeatForever(autoreverses: true), value: drifting)
            .blendMode(.screen)
    }
}
