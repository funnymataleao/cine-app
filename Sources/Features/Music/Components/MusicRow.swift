import SwiftUI

struct MusicRow: View, Equatable {
    static let listInset: CGFloat = 16
    static let rowInset: CGFloat = 22
    static func numberWidth(trackCount: Int) -> CGFloat {
        CGFloat(max(2, String(max(1, trackCount)).count)) * 18
    }
    // The first glyph and the last duration share the same content inset.
    static let numberLeadingInset: CGFloat = listInset + rowInset
    let item: MusicItem
    let number: Int
    var trackCount: Int = 99
    var active = false
    var showsArtwork = false
    /// Board 2b: cover 60, title + artist, no number, 84 high.
    var queueStyle = false
    var onMoveLeft: (() -> Void)? = nil
    var externalFocus: FocusState<String?>.Binding? = nil
    var focusKey: String? = nil
    var menuLanguage: AppLanguage = .en
    var openRelated: ((MusicItem) -> Void)? = nil
    var remove: (() -> Void)? = nil
    let action: () -> Void
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.item == rhs.item && lhs.number == rhs.number && lhs.trackCount == rhs.trackCount &&
        lhs.active == rhs.active && lhs.showsArtwork == rhs.showsArtwork && lhs.queueStyle == rhs.queueStyle &&
        lhs.focusKey == rhs.focusKey && lhs.menuLanguage == rhs.menuLanguage &&
        (lhs.openRelated != nil) == (rhs.openRelated != nil) && (lhs.remove != nil) == (rhs.remove != nil) &&
        (lhs.onMoveLeft != nil) == (rhs.onMoveLeft != nil)
    }
    @FocusState private var focused: Bool

    private var hasFocus: Bool {
        if let externalFocus, let focusKey { return externalFocus.wrappedValue == focusKey }
        return focused
    }

    var body: some View {
        Group {
            if let externalFocus, let focusKey {
                actionButton.focused(externalFocus, equals: focusKey)
            } else {
                actionButton.focused($focused)
            }
        }
        .onMoveCommand(perform: onMoveLeft.map { moveLeft in
            { direction in
                // The command is delivered to the focused row. The focus engine
                // may already have cleared its binding during this transition.
                if direction == .left { moveLeft() }
            }
        })
    }

    @ViewBuilder private var actionButton: some View {
        if let openRelated {
            rowButton.musicTrackLinks(item, language: menuLanguage, open: openRelated, remove: remove, restore: {
                if let externalFocus, let focusKey { externalFocus.wrappedValue = focusKey }
                else { focused = true }
            })
        } else { rowButton }
    }

    private var rowButton: some View {
        Button(action: action) {
            if queueStyle {
                MusicQueueRowLabel(item: item, active: active, focused: hasFocus)
            } else {
                MusicRowLabel(item: item, number: number, numberWidth: Self.numberWidth(trackCount: trackCount), active: active, showsArtwork: showsArtwork)
            }
        }
        // No platter at rest (board 9); the focused row is the one white element.
        .buttonStyle(LabelOnlyButtonStyle())
        .focusEffectDisabled()
        .accessibilityIdentifier("music.track." + String(number))
        .accessibilityLabel([item.title, MusicCatalogMatch.artist(item)].filter { !$0.isEmpty }.joined(separator: ", "))
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

/// Board 2b queue row: 60 cover, title 28 (bold when playing), artist 22
/// («Now playing · Artist» for the current track), duration 25.
private struct MusicQueueRowLabel: View {
    let item: MusicItem
    let active: Bool
    var focused = false

    var body: some View {
        let artist = MusicCatalogMatch.artist(item)
        let subtitle = active ? [L("Now Playing"), artist].filter { !$0.isEmpty }.joined(separator: " · ") : artist
        HStack(spacing: 24) {
            MusicArtwork(item: item, size: 120)
                .frame(width: 60, height: 60)
                .clipShape(.rect(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 2) {
                Marquee(item.title, active: focused)
                    .font(.system(size: 28, weight: active ? .bold : .medium))
                    .foregroundStyle(focused ? Color.black : Color.primary)
                if !subtitle.isEmpty {
                    Marquee(subtitle, active: false)
                        .font(.system(size: 22))
                        .foregroundStyle(focused ? AnyShapeStyle(Color.black.opacity(0.55)) : AnyShapeStyle(.tertiary))
                }
            }
            Spacer(minLength: 12)
            if active {
                MusicNowPlayingIndicator(size: 22)
                    .foregroundStyle(focused ? Color.black.opacity(0.55) : Color.primary)
            }
            if item.explicit { Image(systemName: "e.square.fill").foregroundStyle(.secondary) }
            Text(musicTime(item.duration ?? 0))
                .font(.system(size: 25).monospacedDigit())
                .foregroundStyle(focused ? AnyShapeStyle(Color.black.opacity(0.55)) : AnyShapeStyle(.tertiary))
        }
        .padding(.horizontal, 20)
        .frame(height: 84)
        .background { MusicRowPlate(focused: focused, active: active) }
        .scaleEffect(focused ? 1.02 : 1)
        .animation(.easeOut(duration: 0.15), value: focused)
        .contentShape(.rect(cornerRadius: 18))
    }
}

private struct MusicRowLabel: View {
    let item: MusicItem
    let number: Int
    let numberWidth: CGFloat
    let active: Bool
    let showsArtwork: Bool
    @Environment(\.isFocused) private var focused

    var body: some View {
        HStack(spacing: 8) {
            Group {
                if active {
                    MusicNowPlayingIndicator(size: 22)
                } else {
                    Text(String(number)).font(.system(size: 24).monospacedDigit())
                        .lineLimit(1).fixedSize(horizontal: true, vertical: false)
                }
            }
            .foregroundStyle(focused ? Color.black.opacity(0.55) : (active ? Color.primary : Color.secondary))
            .frame(width: numberWidth, alignment: .leading)
            if showsArtwork {
                MusicArtwork(item: item, size: 116)
                    .frame(width: 58, height: 58)
                    .clipShape(.rect(cornerRadius: 8))
                    .padding(.trailing, 4)
            }
            Marquee(item.title, active: focused)
                .font(.system(size: 28, weight: .medium))
                .padding(.leading, 16)
                .foregroundStyle(focused ? Color.black : Color.primary)
            Spacer(minLength: 12)
            if item.explicit { Image(systemName: "e.square.fill").foregroundStyle(.secondary) }
            Text(musicTime(item.duration ?? 0))
                .font(.system(size: 25).monospacedDigit())
                .foregroundStyle(focused ? AnyShapeStyle(Color.black.opacity(0.55)) : AnyShapeStyle(.tertiary))
        }
        .padding(.horizontal, MusicRow.rowInset)
        .frame(height: 72)
        .background { MusicRowPlate(focused: focused, active: active) }
        .scaleEffect(focused ? 1.02 : 1)
        .animation(.easeOut(duration: 0.15), value: focused)
        .contentShape(.rect(cornerRadius: 18))

    }
}

func musicTime(_ value: TimeInterval) -> String {
    guard value.isFinite, value >= 0 else { return "0:00" }
    let seconds = Int(value)
    return String(format: "%d:%02d", seconds / 60, seconds % 60)
}

/// Behind a track row: the white focus platter only on the focused row (one
/// focus on screen, Apple TV rule); the playing row gets a barely visible
/// plate instead, no shadow and no lift.
private struct MusicRowPlate: View {
    let focused: Bool
    let active: Bool
    var body: some View {
        RoundedRectangle(cornerRadius: 18, style: .continuous)
            .fill(focused ? AnyShapeStyle(Color.white) : AnyShapeStyle(Color.primary.opacity(active ? 0.07 : 0)))
            .shadow(color: .black.opacity(focused ? 0.3 : 0), radius: 18, y: 10)
    }
}

/// The animated «now playing» bars. Reads the player itself, so play/pause
/// re-renders only this icon, never the row or the page.
struct MusicNowPlayingIndicator: View {
    let size: CGFloat
    @Environment(MusicPlayer.self) private var player
    var body: some View {
        Image(systemName: "waveform")
            .font(.system(size: size, weight: .semibold))
            .symbolEffect(.variableColor.iterative, options: .repeating, isActive: player.actualPlaying)
            .accessibilityLabel(L("Now Playing"))
    }
}
