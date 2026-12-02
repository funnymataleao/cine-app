import SwiftUI

/// Sizes of the YouTube Music style home (tvOS points, 1920 × 1080).
enum MusicHomeMetrics {
    static let margin = Theme.Spacing.screenH
    /// Rows are pinned to this width (see HomeView: a wider ideal width stretched the whole feed).
    @MainActor static var screenWidth: CGFloat { UIScreen.main.bounds.width }
    static let contentWidth: CGFloat = 1920 - 2 * Theme.Spacing.screenH
    /// From the bottom of the captions to the next shelf's header.
    static let betweenShelves: CGFloat = 100
    /// Header to covers.
    static let underHeader: CGFloat = 36
    /// Chips to the first shelf's header.
    static let underChips: CGFloat = 40
    /// Covers loaded before the row has had focus (the first screen and a bit).
    static let eagerCovers = 6
    /// Caption block under a cover: two title lines and one subtitle line,
    /// always this tall so every row has the same height (no overflow into the gap).
    static let captionHeight: CGFloat = 112
    /// The caption steps down this much while its cover is focused.
    static let captionFocusDrop: CGFloat = 18

    static let cardSide: CGFloat = 308
    static let cardGap: CGFloat = 32
    static let cardRowLimit = 20
    /// YouTube Music rounds covers only slightly.
    static let corner: CGFloat = 12
}

// MARK: Chips

/// Mood chips under the top bar. Selecting the selected chip returns to the default feed.
struct MusicHomeChipsRow: View, Equatable {
    let chips: [MusicHomeChip]
    let selected: String?
    let select: (MusicHomeChip) -> Void
    @FocusState private var focus: String?
    /// Room above and below the capsules for their focus zoom.
    static let verticalInset: CGFloat = 14

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.chips == rhs.chips && lhs.selected == rhs.selected }

    var body: some View {
        let _ = CineRenderTrace.log("MusicHomeChipsRow")
        ScrollView(.horizontal) {
            HStack(spacing: 20) {
                ForEach(chips) { chip in
                    Button { select(chip) } label: {
                        MusicHomeChipLabel(title: chip.title, selected: chip.id == selected)
                    }
                    .buttonStyle(LabelOnlyButtonStyle())
                    .focusEffectDisabled()
                    .focused($focus, equals: chip.id)
                    .accessibilityIdentifier("music.chip." + chip.id)
                    .accessibilityAddTraits(chip.id == selected ? .isSelected : [])
                }
            }
            .padding(.horizontal, MusicHomeMetrics.margin)
            .padding(.vertical, Self.verticalInset)
        }
        // Pinned to the screen: an unconstrained row's ideal width widens the whole page.
        .frame(width: MusicHomeMetrics.screenWidth)
        .scrollClipDisabled()
        .focusSection()
        .onChange(of: focus) { _, value in MusicChromeFocus.shared.heroFocused = value != nil }
        .onReceive(NotificationCenter.default.publisher(for: .musicFocusHero)) { _ in
            focus = selected ?? chips.first?.id
        }
    }
}

private struct MusicHomeChipLabel: View {
    let title: String
    let selected: Bool
    @Environment(\.isFocused) private var focused

    var body: some View {
        Text(title)
            .font(Theme.Typography.cardGenre)
            .lineLimit(1)
            .foregroundStyle(focused ? Color.black : Color.primary)
            .padding(.horizontal, 30)
            .frame(height: 68)
            .background {
                if focused { Capsule().fill(.white) }
                else {
                    FrostedPanelSurface(focused: selected, radius: 34, alwaysVisible: true)
                }
            }
            .scaleEffect(focused ? 1.08 : 1)
            .animation(.spring(response: 0.28, dampingFraction: 0.82), value: focused)
            .contentShape(Capsule())
    }
}

// MARK: Skeleton

/// The home before its first composition: chips and three shelves as still
/// grey shapes, at the real sizes (no shimmer).
struct MusicHomeSkeleton: View {
    var body: some View {
        let fill = Color.white.opacity(0.08)
        VStack(alignment: .leading, spacing: MusicHomeMetrics.betweenShelves) {
            HStack(spacing: 20) {
                ForEach(0..<6, id: \.self) { _ in Capsule().fill(fill).frame(width: 170, height: 68) }
            }
            .padding(.vertical, MusicHomeChipsRow.verticalInset)
            ForEach(0..<3, id: \.self) { _ in
                VStack(alignment: .leading, spacing: MusicHomeMetrics.underHeader) {
                    RoundedRectangle(cornerRadius: 8).fill(fill).frame(width: 420, height: 48)
                    HStack(alignment: .top, spacing: MusicHomeMetrics.cardGap) {
                        // Five whole cards: never wider than the screen.
                        ForEach(0..<5, id: \.self) { _ in
                            VStack(alignment: .leading, spacing: 0) {
                                RoundedRectangle(cornerRadius: MusicHomeMetrics.corner).fill(fill)
                                    .frame(width: MusicHomeMetrics.cardSide, height: MusicHomeMetrics.cardSide)
                                VStack(alignment: .leading, spacing: 10) {
                                    RoundedRectangle(cornerRadius: 6).fill(fill).frame(width: 220, height: 26)
                                    RoundedRectangle(cornerRadius: 6).fill(fill).frame(width: 160, height: 22)
                                }
                                .frame(height: MusicHomeMetrics.captionHeight, alignment: .topLeading)
                                .padding(.top, 22)
                                Color.clear.frame(height: MusicHomeMetrics.captionFocusDrop)
                            }
                        }
                    }
                }
            }
        }
        .padding(.horizontal, MusicHomeMetrics.margin)
        .frame(width: MusicHomeMetrics.screenWidth, alignment: .leading)
        .clipped()
        .accessibilityLabel(L("Loading"))
    }
}

// MARK: Shelf

/// What a home row needs from the page: focus memory (Back from an album
/// returns to the same card) and the navigation rail. Scrolling is the plain
/// system focus scroll, like the film Home.
struct MusicHomeRowFocus {
    let memory: MusicHomeFocusMemory
    /// Left from the first card of a row opens the navigation rail.
    let openNavigation: (() -> Void)?
}

/// Last focused card of the home (per row and overall), so returning from an
/// album or the player lands on the same card.
@MainActor final class MusicHomeFocusMemory {
    static let restore = Notification.Name("cine.music.home.restoreCard")
    private(set) var lastRow: String?
    private(set) var lastCard: [String: String] = [:]
    private(set) var target: (row: String, card: String)?

    func remember(row: String, card: String) {
        lastRow = row
        lastCard[row] = card
    }

    /// Asks the row that had focus last to focus its card again.
    func restoreLast() {
        guard let row = lastRow, let card = lastCard[row] else { return }
        target = (row, card)
        NotificationCenter.default.post(name: Self.restore, object: self)
    }

    func finish() { target = nil }
}

/// One home shelf. Equality ignores focus and closures, so a focus move
/// never re-renders the other shelves.
struct MusicHomeShelfView: View, Equatable {
    let shelf: MusicHomeShelf
    let title: String
    let language: AppLanguage
    let focus: MusicHomeRowFocus
    let select: (MusicItem, [MusicItem]) -> Void
    let openRelated: (MusicItem) -> Void

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.shelf == rhs.shelf && lhs.title == rhs.title && lhs.language == rhs.language
    }

    var body: some View {
        let _ = CineRenderTrace.log("MusicHomeShelfView")
        VStack(alignment: .leading, spacing: MusicHomeMetrics.underHeader) {
            MusicHomeShelfHeader(title: title, strapline: shelf.strapline, avatar: shelf.avatar)
            // Every shelf, songs included, is one row of big square cards.
            MusicHomeCardRow(rowKey: shelf.key, items: Array(shelf.items.prefix(MusicHomeMetrics.cardRowLimit)),
                             language: language, focus: focus, select: select, openRelated: openRelated)
        }
        .id(shelf.key)
        .accessibilityIdentifier("music.home." + shelf.key)
    }
}

/// YouTube Music shelf header: strapline in caps, big bold title, the
/// channel avatar on the left when YouTube sends one. No arrows on TV.
struct MusicHomeShelfHeader: View {
    let title: String
    let strapline: String?
    let avatar: URL?

    var body: some View {
        HStack(alignment: .center, spacing: 24) {
            if let avatar {
                RemoteImage(url: avatar, fit: .fill, maxPixelOverride: 128, size: CGSize(width: 64, height: 64)) {
                    Circle().fill(.white.opacity(0.08))
                }
                .frame(width: 64, height: 64)
                .clipShape(Circle())
                .accessibilityHidden(true)
            }
            // Only the title: no strapline above it (YouTube's small caps line is dropped).
            VStack(alignment: .leading, spacing: 0) {
                Text(title)
                    .font(Theme.Typography.shelfTitle)
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
            }
        }
        .padding(.horizontal, MusicHomeMetrics.margin)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct MusicHomeItemEntry: Identifiable {
    let id: String
    let index: Int
    let item: MusicItem

    static func entries(_ items: [MusicItem]) -> [MusicHomeItemEntry] {
        var occurrences: [String: Int] = [:]
        return items.enumerated().map { index, item in
            let key = item.kind.rawValue + ":" + item.id
            let count = occurrences[key, default: 0]
            occurrences[key] = count + 1
            return MusicHomeItemEntry(id: key + ":" + String(count), index: index, item: item)
        }
    }
}

// MARK: Cards

/// One row of cards, like the film shelves (HomeView.ShelfSection): a lazy
/// RowStack (eager rows cost ~80 ms per focus move on Office), its own focus
/// section, no paddings that eat the spacing.
struct MusicHomeCardRow: View {
    let rowKey: String
    let items: [MusicItem]
    let language: AppLanguage
    let focus: MusicHomeRowFocus
    let select: (MusicItem, [MusicItem]) -> Void
    let openRelated: (MusicItem) -> Void
    /// Built once per row, not on every focus move.
    private let entries: [MusicHomeItemEntry]
    @FocusState private var focused: String?
    /// The page is eager (every row exists for focus), so a row only loads its
    /// covers once it has come on screen; then they stay.
    @State private var shown = false

    init(rowKey: String, items: [MusicItem], language: AppLanguage, focus: MusicHomeRowFocus,
         select: @escaping (MusicItem, [MusicItem]) -> Void, openRelated: @escaping (MusicItem) -> Void) {
        self.rowKey = rowKey
        self.items = items
        self.language = language
        self.focus = focus
        self.select = select
        self.openRelated = openRelated
        self.entries = MusicHomeItemEntry.entries(items)
    }

    var body: some View {
        let _ = CineRenderTrace.log("MusicHomeCardRow")
        let entries = entries
        // Right / Left: the native focus scroll keeps the focused card whole on screen.
        ScrollView(.horizontal) {
            RowStack(alignment: .top, spacing: MusicHomeMetrics.cardGap) {
                ForEach(entries) { entry in
                    MusicHomeCard(item: entry.item, side: MusicHomeMetrics.cardSide, language: language,
                                  focused: focused == entry.id,
                                  loadsCover: shown,
                                  action: { select(entry.item, items) }, openRelated: openRelated,
                                  restore: { focused = entry.id })
                        .equatable()
                        .focused($focused, equals: entry.id)
                        .onMoveCommand { direction in
                            if entry.index == 0, direction == .left { focus.openNavigation?() }
                        }
                        .id(entry.id)
                }
            }
            .padding(.horizontal, MusicHomeMetrics.margin)
        }
        .frame(width: MusicHomeMetrics.screenWidth)
        .scrollClipDisabled()
        // No shelf prefetch here: it fetched every row's covers at another size
        // (640 px / 520 decode) than the cards (616 px), twice the downloads
        // and decodes, restarted on each visibility change while scrolling.
        .onScrollVisibilityChange(threshold: 0.01) { visible in
            if visible && !shown { shown = true }
        }
        .focusSection()
        .onChange(of: focused) { _, value in
            guard let value else { return }
            focus.memory.remember(row: rowKey, card: value)
        }
        .onReceive(PerfProbe.steps) { note in
            // Perf autopilot only: moves focus along this row like a remote swipe.
            guard PerfProbe.rowsAutopilot, case .musicHomeFocus(let row, let index)? = note.userInfo?["step"] as? PerfProbe.Step,
                  row == rowKey, entries.indices.contains(index) else { return }
            focused = entries[index].id
        }
        .onReceive(NotificationCenter.default.publisher(for: MusicHomeFocusMemory.restore)) { note in
            guard note.object as? MusicHomeFocusMemory === focus.memory,
                  let target = focus.memory.target, target.row == rowKey,
                  entries.contains(where: { $0.id == target.card }) else { return }
            focused = target.card
        }
    }
}

/// Cover card with the film posters' focus: native tilt and highlight, lift,
/// shadow; the caption steps down while the cover is raised.
struct MusicHomeCard: View, Equatable {
    /// Closures are left out: a focus move re-renders only the two cards whose
    /// `focused` changed, not the whole row.
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.item == rhs.item && lhs.focused == rhs.focused && lhs.loadsCover == rhs.loadsCover &&
            lhs.side == rhs.side && lhs.language == rhs.language
    }

    let item: MusicItem
    let side: CGFloat
    let language: AppLanguage
    let focused: Bool
    var loadsCover = true
    let action: () -> Void
    let openRelated: (MusicItem) -> Void
    let restore: () -> Void

    private var round: Bool { item.kind == .artist }

    var body: some View {
        let _ = CineRenderTrace.log("MusicHomeCard")
        VStack(alignment: round ? .center : .leading, spacing: 0) {
            button
                .musicTrackLinks(item, language: language, open: openRelated, restore: restore)
                .accessibilityLabel(item.title + ", " + subtitle)
                .accessibilityIdentifier("music.item." + item.id)
            VStack(alignment: round ? .center : .leading, spacing: 4) {
                Text(item.title)
                    .font(Theme.Typography.musicTrackTitle)
                    .lineLimit(2)
                    .multilineTextAlignment(round ? .center : .leading)
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(Theme.Typography.cardOverview)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .multilineTextAlignment(round ? .center : .leading)
                }
            }
            .frame(width: side, height: MusicHomeMetrics.captionHeight, alignment: round ? .top : .topLeading)
            .padding(.top, 22)
            .offset(y: focused ? MusicHomeMetrics.captionFocusDrop : 0)
            .animation(.spring(response: 0.3, dampingFraction: 0.8), value: focused)
        }
        // Fixed height: cover, caption and the focus drop, so the 100 pt gap is real.
        .frame(width: side, height: side + 22 + MusicHomeMetrics.captionHeight + MusicHomeMetrics.captionFocusDrop,
               alignment: .top)
    }

    /// YouTube Music card line: «Album • Artist», «Playlist • …», «Song • Artist».
    var subtitle: String { Self.subtitle(item) }

    static func subtitle(_ item: MusicItem) -> String {
        if MusicHomeMix.isMix(item) { return item.subtitle }
        let parts = item.subtitle.components(separatedBy: " • ").filter { !$0.isEmpty }
        let typed = parts.count > 1 && typeWords.contains(parts[0].lowercased())
        switch item.kind {
        case .song, .video:
            let artist = MusicCatalogMatch.artist(item)
            let name = artist.isEmpty ? (parts.first ?? "") : artist
            let type = L(item.kind == .video ? "Video" : "Song")
            return name.isEmpty ? type : type + " • " + name
        case .album, .single:
            if typed || item.subtitle.isEmpty { return item.subtitle }
            return L(item.kind == .single ? "Single" : "Album") + " • " + item.subtitle
        default:
            return item.subtitle
        }
    }

    /// Type words YouTube Music already puts first («Альбом • Artist»).
    private static let typeWords: Set<String> = [
        "album", "single", "ep", "playlist", "song", "video", "artist", "podcast",
        "альбом", "сингл", "мини-альбом", "плейлист", "песня", "видео", "исполнитель", "подкаст",
    ]

    @ViewBuilder private var cover: some View {
        if MusicHomeMix.isMix(item) {
            MusicHomeMixCover(item: item, side: side, loads: loadsCover)
        } else if let url = Self.youtubeCover(item, pixels: Int(side * 2)) {
            // YouTube artwork straight at twice the display size (square crop).
            RemoteImage(url: url, fit: .fill, maxPixelOverride: side * 2, loadEnabled: loadsCover,
                        size: CGSize(width: side, height: side)) {
                MusicArtworkPlaceholder(side: side / 2)
            }
        } else {
            MusicArtwork(item: item, size: Int(side * 2), deferOffscreen: true, displaySize: CGSize(width: side, height: side))
        }
    }

    static func youtubeCover(_ item: MusicItem, pixels: Int) -> URL? {
        guard item.kind != .artist, let host = item.thumbnail?.host?.lowercased(),
              host.hasSuffix("googleusercontent.com") || host.hasSuffix("ggpht.com") || host.hasSuffix("ytimg.com") else { return nil }
        return item.artwork(size: max(616, pixels))
    }

    @ViewBuilder private var button: some View {
        if round {
            Button(action: action) {
                MusicRoundTilt {
                    cover.frame(width: side, height: side).clipShape(Circle()).contentShape(Circle())
                }
            }
            .buttonStyle(LabelOnlyButtonStyle())
        } else {
            Button(action: action) {
                cover
                    .frame(width: side, height: side)
                    .clipShape(.rect(cornerRadius: MusicHomeMetrics.corner, style: .continuous))
                    .contentShape(.rect(cornerRadius: MusicHomeMetrics.corner, style: .continuous))
                    .cardDepth(cornerRadius: MusicHomeMetrics.corner)
                    .contentShape(.hoverEffect, .rect(cornerRadius: MusicHomeMetrics.corner, style: .continuous))
                    .hoverEffect(.highlight, isEnabled: !MusicPerfOptions.off("hover"))
            }
            .buttonStyle(.borderless)
        }
    }
}

/// «Mix 01» cover: the artist photo (or album art) filling the square and a
/// big white label at the bottom left, like YouTube Music's «My Mix».
struct MusicHomeMixCover: View {
    let item: MusicItem
    let side: CGFloat
    var loads = true

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            RemoteImage(url: item.artwork(size: Int(side * 2)) ?? item.thumbnail, fit: .fill,
                        maxPixelOverride: side * 2, loadEnabled: loads, size: CGSize(width: side, height: side)) {
                MusicArtworkPlaceholder(side: side / 2)
            }
            LinearGradient(colors: [.clear, .black.opacity(0.62)], startPoint: .center, endPoint: .bottom)
            Text(item.title)
                .font(Theme.Typography.musicCollectionTitle)
                .foregroundStyle(Theme.heroText)
                .lineLimit(2)
                .minimumScaleFactor(0.6)
                .shadow(color: .black.opacity(0.35), radius: 6, y: 2)
                .padding(22)
        }
        .frame(width: side, height: side)
        .environment(\.colorScheme, .dark)
    }
}
