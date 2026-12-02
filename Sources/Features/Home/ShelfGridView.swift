import SwiftUI

/// "See All" page of a shelf: a lazy grid that keeps loading TMDB pages as you
/// scroll down. Home rows stop at 30 cards so the feed stays light.
struct ShelfGridView: View {
    let shelf: HomeShelf
    let language: AppLanguage
    let fixtures: Bool
    @State private var items: [Title]
    @State private var page: Int
    @State private var loading = false
    @State private var finished = false
    @State private var detail: DetailsSelection?
    @State private var frames = DetailsFrames()
    @State private var detailBackdrop = false
    @State private var transitionRowIDs: Set<String> = []
    @State private var gridPosition = ScrollPosition()
    @State private var gridLayout = GridTransitionLayout()
    @State private var returnFocusID: String?
    @FocusState private var focusedID: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let openSources: (SettingsView.Row) -> Void
    @Environment(\.dismiss) private var dismiss

    init(shelf: HomeShelf, language: AppLanguage, fixtures: Bool, initial: [Title], loadedPages: Int, openSources: @escaping (SettingsView.Row) -> Void = { _ in }) {
        self.openSources = openSources
        self.shelf = shelf
        self.language = language
        self.fixtures = fixtures
        _items = State(initialValue: initial)
        _page = State(initialValue: loadedPages)
    }

    private var landscape: Bool { shelf.style == .landscape }
    private var columnCount: Int { landscape ? 3 : 6 }
    private var columns: [GridItem] {
        Array(repeating: GridItem(.fixed(landscape ? 480 : 260), spacing: 40), count: columnCount)
    }

    private func rowIDs(for title: Title) -> Set<String> {
        guard let index = items.firstIndex(where: { $0.id == title.id }) else { return [] }
        let range = DetailsGridRow.indices(selectedIndex: index, count: items.count, columns: columnCount)
        return Set(items[range].map(\.id))
    }

    private func rowFrames(for title: Title) -> [String: CGRect] {
        let ids = rowIDs(for: title)
        return frames.values.filter { ids.contains($0.key) }
    }

    var body: some View {
        ScrollViewReader { reader in
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 30) {
                Text(L(shelf.titleKey))
                    .font(Theme.Typography.shelfTitle)
                LazyVGrid(columns: columns, alignment: .leading, spacing: 50) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, title in
                        Group {
                            if landscape {
                                LandscapeCard(title: title, language: language, rank: nil, fixtures: fixtures,
                                              focused: false, allowsPreview: false) { select(title) }
                            } else {
                                PosterCard(title: title) { select(title) }
                            }
                        }
                        .id(title.id)
                        .accessibilityIdentifier("grid.title." + title.id)
                        // Only the source row is replaced by the moving replicas.
                        // Other rows stay put and fade with the grid backdrop.
                        .opacity(transitionRowIDs.contains(title.id) ? 0 : 1)
                        .animation(nil, value: transitionRowIDs)
                        .focused($focusedID, equals: title.id)
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frames.values[title.id] = $0 }
                        .onAppear { if index >= items.count - 18 { Task { await loadMore() } } }
                    }
                }
                if loading { ProgressView().frame(maxWidth: .infinity) }
            }
            .padding(.horizontal, Theme.Spacing.screenH)
            .padding(.vertical, 60)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .scrollClipDisabled()
        .scrollIndicators(.hidden)
        .scrollPosition($gridPosition)
        .scrollTargetBehavior(GridTransitionScrollTarget(layout: gridLayout))
        .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y + $0.contentInsets.top } action: { _, value in
            gridLayout.offset = value
        }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
            gridLayout.viewport = $0
        }
        .defaultFocus($focusedID, returnFocusID, priority: returnFocusID == nil ? .automatic : .userInitiated)
        .accessibilityIdentifier("shelf.grid")
        .onExitCommand(perform: detail == nil ? { dismiss() } : nil)
        .task { if items.count < 30 { await loadMore() } }
        .coordinateSpace(name: "details.grid")
        .opacity(detailBackdrop ? 0 : 1)
        .disabled(detail != nil)
        .accessibilityHidden(detail != nil)
        .overlay {
            if let detail {
                TitleDetailsPager(selection: detail, language: language, fixtures: fixtures, openSources: openSources,
                    prepareClose: { title in
                        defer { withAnimation(DetailsMotion.row(reduceMotion)) { detailBackdrop = false } }
                        guard let targetIndex = items.firstIndex(where: { $0.id == title.id }) else {
                            transitionRowIDs = []
                            return nil
                        }
                        let sameRow = transitionRowIDs.contains(title.id)
                        let destination = rowIDs(for: title)
                        returnFocusID = title.id
                        var transaction = Transaction()
                        transaction.disablesAnimations = true
                        withTransaction(transaction) {
                            transitionRowIDs = destination
                            // Returning to the original row must never scroll the grid.
                            // For a different row, use the nearest edge only when needed.
                            if !sameRow {
                                let rowDelta = targetIndex / columnCount - detail.startIndex / columnCount
                                let rowPitch: CGFloat = landscape ? 320 : 440
                                let estimated = detail.sourceFrame.offsetBy(dx: 0, dy: CGFloat(rowDelta) * rowPitch)
                                let viewport = gridLayout.viewport
                                if !viewport.isEmpty, !estimated.isEmpty {
                                    let offset = DetailsGridRow.nearestOffset(
                                        current: gridLayout.lockedOffset ?? gridLayout.offset,
                                        frame: estimated, viewport: viewport
                                    )
                                    if abs(offset - gridLayout.offset) > 1 {
                                        gridLayout.lockedOffset = offset
                                        gridPosition.scrollTo(y: offset)
                                    }
                                } else {
                                    gridLayout.lockedOffset = nil
                                    reader.scrollTo(title.id, anchor: nil)
                                }
                            }
                        }
                        try? await Task.sleep(for: .milliseconds(100))
                        gridLayout.lockedOffset = gridLayout.offset
                        return frames.values[title.id]
                    }, onClose: { title in
                        let destination = items.contains(where: { $0.id == title.id }) ? title.id : detail.items[detail.startIndex].id
                        returnFocusID = destination
                        var transaction = Transaction()
                        transaction.disablesAnimations = true
                        withTransaction(transaction) {
                            self.detail = nil
                            detailBackdrop = false
                            transitionRowIDs = []
                            focusedID = destination
                        }
                        Task { @MainActor in
                            try? await Task.sleep(for: .milliseconds(100))
                            guard self.detail == nil else { return }
                            var transaction = Transaction()
                            transaction.disablesAnimations = true
                            withTransaction(transaction) { focusedID = destination }
                            try? await Task.sleep(for: .milliseconds(150))
                            guard self.detail == nil else { return }
                            gridLayout.lockedOffset = nil
                            returnFocusID = nil
                        }
                    }, currentFrames: { title in rowFrames(for: title) }, loadMore: { await loadMore(); return items })
                .onAppear { withAnimation(DetailsMotion.row(reduceMotion)) { detailBackdrop = true } }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea()
        }

    }

    private func select(_ title: Title) {
        guard detail == nil, let index = items.firstIndex(where: { $0.id == title.id }) else { return }
        gridLayout.lockedOffset = gridLayout.offset
        transitionRowIDs = rowIDs(for: title)
        detail = DetailsSelection(items: items, startIndex: index, sourceFrame: frames.values[title.id] ?? .zero,
                                  frames: rowFrames(for: title), shelf: shelf.id, isGrid: true)
    }
    @MainActor private func loadMore() async {
        guard !loading, !finished, !fixtures else { return }
        loading = true
        defer { loading = false }
        let client = TMDBClient(language: language)
        var added = false
        // At most five pages per request; an empty filtered page is not EOF.
        for _ in 0..<5 {
            guard !Task.isCancelled, !finished else { return }
            guard let response = try? await client.shelfPage(shelf.source, page: page + 1) else { return }
            page += 1
            var seen = Set(items.map(\.id))
            let newItems = response.titles.filter { (landscape ? $0.backdropURL != nil : $0.posterURL != nil) && seen.insert($0.id).inserted }
            items += newItems
            if !response.hasMore || page >= 500 { finished = true }
            added = !newItems.isEmpty
            if added { break }
        }
    }
}


/// Keep the focus engine from repositioning the background scroll view while
/// a details overlay owns focus. No changes to normal grid scrolling.
private final class GridTransitionLayout {
    var offset: CGFloat = 0
    var lockedOffset: CGFloat?
    var viewport: CGRect = .zero
}

private struct GridTransitionScrollTarget: ScrollTargetBehavior {
    let layout: GridTransitionLayout
    func updateTarget(_ target: inout ScrollTarget, context: TargetContext) {
        guard context.axes == .vertical, let offset = layout.lockedOffset else { return }
        let maxY = max(0, context.contentSize.height - context.containerSize.height)
        target.rect.origin.y = min(maxY, max(0, offset))
    }
}
