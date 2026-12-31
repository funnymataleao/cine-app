import SwiftUI

@MainActor private enum MusicLyricsSession {
    static var prefersLyrics = true
}

struct MusicNowPlayingView: View {
    @Environment(MusicPlayer.self) private var player
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var focus: String?
    @Namespace private var playerFocus
    @State private var showOptions = false
    @State private var lyrics: TrackLyrics = .unavailable
    @State private var lyricsTrackID: String?
    @State private var lyricsResolvedDuration: TimeInterval = 0
    @State private var prefersLyrics = MusicLyricsSession.prefersLyrics
    private var lyricsReady: Bool { lyricsTrackID == player.current?.id }
    private var hasLyrics: Bool { lyricsReady && lyrics != .unavailable }
    private var lyricsUnavailable: Bool { lyricsReady && lyrics == .unavailable }
    /// The tabs never appear or disappear (only dim when a track has no
    /// lyrics), so a focus target is always on screen and nothing jumps.
    private var showsTabs: Bool { !showOptions && !choosingPlaylist }
    private var displayingLyrics: Bool { showsTabs && prefersLyrics && !lyricsUnavailable }
    private static let transportKeys: Set<String> = ["like", "prev", "play", "next", "more", "collapse"]
    @State private var showingClip = false
    private var lyricsDuration: TimeInterval { player.current?.duration.flatMap { $0 > 0 ? $0 : nil } ?? player.duration }
    private var lyricsRequestID: String { (player.current?.id ?? "") + ":" + String(Int(lyricsDuration.rounded())) }

    @State private var lastControlFocus: String?
    @State private var scrubbing = false
    @State private var relatedUnavailable = false
    @State private var relatedLookup: Task<Void, Never>?
    @State private var downloadNotice = false
    let profileID: UUID
    let close: () -> Void
    let openRelated: (MusicItem) -> Void
    @MusicProfileValue private var savedLikes: String
    @MusicProfileValue private var libraryData: Data
    @State private var choosingPlaylist = false
    @State private var playlistName = ""
    @State private var creatingPlaylist = false
    private var library: MusicLocalLibrary { MusicLocalLibrary.forProfile(profileID, data: libraryData) }

    init(profileID: UUID, close: @escaping () -> Void, openRelated: @escaping (MusicItem) -> Void = { _ in }) {
        self.profileID = profileID
        self.close = close
        self.openRelated = openRelated
        _savedLikes = MusicProfileValue("music.localLikes." + profileID.uuidString, fallback: "")
        _libraryData = MusicProfileValue(MusicLocalLibrary.key(profileID), fallback: Data())
    }

    var body: some View {
        ZStack {
            if let item = player.current {
                // One player: the page background behind it is the same as on the
                // album page (set by the presenter), and the left column sits
                // exactly where the album page's player is, so «Lyrics» only
                // changes the right column.
                HStack(alignment: .top, spacing: 120) {
                    VStack(alignment: .leading, spacing: 0) {
                        MusicArtwork(item: item, size: 600, deferOffscreen: false)
                            .frame(width: 540, height: 540)
                            .clipShape(.rect(cornerRadius: 28))
                            .scaleEffect(player.isPlaying || reduceMotion ? 1 : 0.86)
                            .shadow(color: .black.opacity(0.35), radius: 25, y: 12)
                            .animation(reduceMotion ? nil : .spring(response: 0.45, dampingFraction: 0.83), value: player.isPlaying)
                            .padding(.bottom, 56)
                        Marquee(item.title, active: player.isPlaying)
                            .font(Theme.Typography.musicTrackTitle)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.bottom, 6)
                        MusicProgress(scrubbing: $scrubbing, onExitDown: { focus = "play" }, acceptFocus: {
                            // Geometric navigation from the right column sometimes lands
                            // on the seek bar. Enter the transport first instead.
                            if let last = lastControlFocus, !Self.transportKeys.contains(last) {
                                focus = "play"
                                return false
                            }
                            return true
                        })
                            .padding(.bottom, 16)
                        HStack(spacing: 0) {
                            control("like", isLiked(item) ? "heart.fill" : "heart", label: L("Like"), tint: isLiked(item) ? Theme.musicAccent : .white) {
                                toggleLike(item)
                            }
                            .accessibilityIdentifier("music.player.favorite")
                            .accessibilityValue(isLiked(item) ? "1" : "0")
                            Spacer(minLength: 0)
                            control("prev", "backward.fill", label: L("Previous")) { player.previous() }
                            Spacer(minLength: 0)
                            control("play", player.isPlaying ? "pause.fill" : "play.fill", label: L(player.isPlaying ? "Pause" : "Listen"), main: true) { player.togglePlayPause() }
                                .accessibilityIdentifier("music.player.toggle")
                            Spacer(minLength: 0)
                            control("next", "forward.fill", label: L("Next")) { player.next() }
                                .accessibilityIdentifier("music.player.next")
                            Spacer(minLength: 0)
                            control("collapse", "arrow.down.right.and.arrow.up.left", label: L("Close")) { close() }
                                .accessibilityIdentifier("music.player.collapse")
                        }
                    }
                    .frame(width: 540, alignment: .leading)
                    // Same place as the album page's player (MusicLayout.playerTop):
                    // equal space above the cover and below the controls.
                    .padding(.top, MusicLayout.playerTop)
                    .frame(maxHeight: .infinity, alignment: .topLeading)
                    .focusSection()
                    VStack(alignment: .leading, spacing: 28) {
                        playerHeader
                        if choosingPlaylist {
                            playlistPicker
                        } else if showOptions {
                            ScrollView { options }
                        } else if displayingLyrics {
                            MusicLyricsColumn(lyrics: hasLyrics ? lyrics : .unavailable, item: item, clock: player.clock,
                                              duration: player.duration > 0 ? player.duration : lyricsDuration,
                                              focus: $focus, seek: { player.seek(to: $0) })
                                .id(item.id)
                        } else {
                            queueList
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .focusSection()
                    .disabled(scrubbing)
                    .accessibilityHidden(scrubbing)
                }
                .padding(EdgeInsets(top: MusicLayout.contentTop, leading: 120, bottom: 0, trailing: 120))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .ignoresSafeArea()
                .environment(\.musicArtworkActive, true)
                .opacity(showingClip ? 0 : 1)
                .disabled(showingClip)
                .accessibilityHidden(showingClip)
                if showingClip {
                    MusicClipView(track: item, selectTab: { id in
                        showingClip = false
                        selectLyrics(id != "tab-queue")
                        focusSoon(id == "tab-queue" ? "tab-queue" : MusicLyricsFocus.tab)
                    }, close: {
                        showingClip = false
                        focusSoon(MusicClipAvailability.shared.hasClip(item) ? "tab-clip" : "play")
                    })
                    .transition(.opacity)
                    .zIndex(2)
                }
            } else {
                VStack(spacing: 24) {
                    Text(L("Now Playing")).font(Theme.Typography.musicPlayerTitle)
                    if let error = player.lastError { Text(error) }
                    else { Text(L("No tracks")) }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onExitCommand {
            if scrubbing { scrubbing = false }
            else if choosingPlaylist { choosingPlaylist = false; creatingPlaylist = false }
            else if showOptions { showOptions = false }
            else if MusicLyricsFocus.isLine(focus) { focus = MusicLyricsFocus.tab }
            else { close() }
        }
        .alert(L("Download unavailable"), isPresented: $downloadNotice) {
            Button(L("OK"), role: .cancel) {}
        } message: {
            Text(L("Music download source not configured"))
        }
        .alert(L("Music page unavailable"), isPresented: $relatedUnavailable) {
            Button(L("OK"), role: .cancel) {}
        } message: { Text(L("No verified music relationship")) }
        .onDisappear { relatedLookup?.cancel() }
        .focusScope(playerFocus)
        // Like Apple Music: the player opens on Play/Pause. The right column can
        // then load and switch freely without ever taking focus away.
        .defaultFocus($focus, "play", priority: .userInitiated)
        .onAppear {
            // The player is an overlay over a now-disabled page: default focus
            // alone does not pull focus in, so assign it once it is on screen.
            focusSoon("play")
            #if DEBUG
            switch ProcessInfo.processInfo.environment["CINE_DEBUG_MUSIC"] {
            case "queue": selectLyrics(false)
            case "clip": showingClip = true
            default: break
            }
            #endif
        }
        .onChange(of: focus) { old, value in
            if let value { lastControlFocus = value }
            if let old, Self.transportKeys.contains(old), let value, value.hasPrefix("track-"),
               value != "track-\(player.index)", player.queue.indices.contains(player.index) {
                redirectFocus(to: "track-\(player.index)", fallback: value)
            }
        }
        .onChange(of: MusicIdleMonitor.shared.showing) { _, showing in
            // Back from the screensaver: the player again, on Play/Pause.
            if !showing { focusSoon("play") }
        }
        .onChange(of: displayingLyrics) { _, showing in
            // The focused view disappears when the column switches; move focus
            // to a tab, which always exists (never to a view not yet built).
            guard !scrubbing else { return }
            let was = focus ?? lastControlFocus
            if showing, was?.hasPrefix("track-") == true { focusSoon(MusicLyricsFocus.tab) }
            if !showing, MusicLyricsFocus.isLine(was) { focusSoon("tab-queue") }
        }
        .onChange(of: player.current?.id) { _, _ in
            // Every new track opens on its lyrics (the queue only on request);
            // without lyrics the column falls back to the queue by itself.
            if !prefersLyrics { selectLyrics(true) }
            // A new track rebuilds the lyrics column; keep focus on the tabs.
            if MusicLyricsFocus.isLine(focus ?? lastControlFocus), !scrubbing { focusSoon(MusicLyricsFocus.tab) }
        }
        .task(id: lyricsRequestID) {
            guard let item = player.current else { return }
            if lyricsTrackID == item.id, lyricsResolvedDuration > 0 || lyricsDuration <= 0 { return }
            let duration = lyricsDuration
            do {
                let result = try await LyricsClient.shared.lyrics(for: item, duration: duration)
                guard !Task.isCancelled, player.current?.id == item.id else { return }
                lyrics = result
                lyricsTrackID = item.id
                lyricsResolvedDuration = duration
                // A track with lyrics opens on the Lyrics tab, even after «Queue»
                // was picked for an earlier track (it stayed for the session).
                if result != .unavailable, !prefersLyrics { selectLyrics(true) }
                #if DEBUG
                if ProcessInfo.processInfo.environment["CINE_LYRICS_TEST_QUERY"] != nil {
                    let mode: String
                    switch result {
                    case .synced: mode = "synced"
                    case .plain, .youtube: mode = "plain"
                    case .unavailable: mode = "unavailable"
                    }
                    print("M3_LYRICS resolved mode=\(mode)")
                }
                #endif
            } catch {
                // Transport failures are not cached as missing lyrics; show the
                // queue for this track instead of an endless empty column.
                guard !Task.isCancelled, player.current?.id == item.id else { return }
                lyrics = .unavailable
                lyricsTrackID = item.id
                lyricsResolvedDuration = 0
            }
        }
        .task(id: player.current?.id) {
            if let item = player.current,
               savedLikes.split(separator: "\n").contains(Substring(item.id)),
               !library.favorites.contains(where: { $0.id == item.id }) {
                var value = library
                value.favorites.insert(item, at: 0)
                libraryData = value.data
            }
            // Look up the official clip so the «Клип» tab shows only when there is one.
            if let item = player.current {
                _ = await MusicClipAvailability.shared.clip(for: item)
            }
        }
        .onChange(of: MusicClipAvailability.shared.hasClip(player.current)) { _, has in
            // Keep focus on screen when the next track has no clip.
            if !has && focus == "tab-clip" { focus = "tab-queue" }
        }
    }

    private func selectLyrics(_ value: Bool) {
        prefersLyrics = value
        MusicLyricsSession.prefersLyrics = value
    }

    private var queueFavoritesSaved: Bool {
        let ids = Set(library.favorites.map(\.id))
        return !player.queue.isEmpty && player.queue.allSatisfy { ids.contains($0.id) }
    }

    private func revealQueue() {
        showOptions = false
        choosingPlaylist = false
        creatingPlaylist = false
    }

    /// Move focus after the current focus update has finished (setting it
    /// inside the update can drop it to nothing); if the target is not on
    /// screen, stay where the system put it.
    private func redirectFocus(to key: String, fallback: String) {
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(30))
            focus = key
            try? await Task.sleep(for: .milliseconds(80))
            if focus == nil { focus = fallback }
        }
    }

    private func focusSoon(_ key: String) {
        Task { @MainActor in
            for _ in 0..<4 {
                try? await Task.sleep(for: .milliseconds(60))
                guard !Task.isCancelled else { return }
                focus = key
                if focus == key { return }
            }
        }
    }

    /// One row: the Lyrics/Queue tabs (only when the track has lyrics) and the
    /// queue actions, all in the same capsule style. Plain system navigation,
    /// no manual left/right focus jumps.
    /// «Сейчас играет», title, artist, album, then the Lyrics / Queue / Clip pills.
    private var playerHeader: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let item = player.current {
                Text(L("Now Playing").uppercased())
                    .font(.system(size: 22, weight: .bold)).tracking(3)
                    .foregroundStyle(.white.opacity(0.6))
                Marquee(item.title, active: true)
                    .font(.system(size: 60, weight: .heavy))
                    .padding(.top, 16)
                Marquee(MusicCatalogMatch.artist(item), active: false)
                    .font(.system(size: 31, weight: .semibold))
                    .padding(.top, 14)
                if let album = item.album?.title, !album.isEmpty {
                    Marquee(L("Album") + " «" + album + "»", active: false)
                        .font(.system(size: 24))
                        .foregroundStyle(.tertiary)
                        .padding(.top, 8)
                }
            }
            HStack(spacing: 20) {
                tabButton(MusicLyricsFocus.tab, symbol: "quote.bubble", title: L("Lyrics"),
                          selected: showsTabs && displayingLyrics, dimmed: lyricsUnavailable) { revealQueue(); selectLyrics(true) }
                tabButton("tab-queue", symbol: "list.bullet", title: L("Queue"),
                          selected: showsTabs && !displayingLyrics) { revealQueue(); selectLyrics(false) }
                // Only when the track has an official clip (checked in the background).
                if MusicClipAvailability.shared.hasClip(player.current) {
                    tabButton("tab-clip", symbol: "play.rectangle", title: L("Clip"), selected: false) { showingClip = true }
                }
                Spacer(minLength: 0)
            }
            .padding(.top, 44)
            .focusSection()
        }
    }

    private func tabButton(_ id: String, symbol: String, title: String, selected: Bool, dimmed: Bool = false,
                           action: @escaping () -> Void) -> some View {
        Button(action: action) {
            MusicTabPillLabel(symbol: symbol, title: title, selected: selected)
                .opacity(dimmed ? 0.45 : 1)
        }
        .buttonStyle(LabelOnlyButtonStyle())
        .focusEffectDisabled()
        .focused($focus, equals: id)
        .accessibilityIdentifier("music.player.header." + id)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func headerButton(_ id: String, symbol: String? = nil, title: String? = nil, label: String? = nil,
                              selected: Bool? = nil, dimmed: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            MusicQueueActionLabel(symbol: symbol, title: title, selected: selected, dimmed: dimmed)
        }
        .buttonStyle(LabelOnlyButtonStyle())
        .focusEffectDisabled()
        .focused($focus, equals: id)
        .accessibilityIdentifier("music.player.header." + id)
        .accessibilityLabel(label ?? title ?? "")
        .accessibilityAddTraits(selected == true ? .isSelected : [])
    }

    private var queueList: some View {
        let queue = player.queue
        let activeIndex = player.index
        // Board 2b: «Up next» starts at the playing track.
        let start = queue.indices.contains(activeIndex) ? activeIndex : 0
        let upcoming = max(0, queue.count - start - 1)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 24) {
                Text([L("Up next"), String(format: L("%d tracks"), upcoming), player.source.isEmpty ? nil : String(format: L("from «%@»"), player.source)]
                        .compactMap { $0 }.joined(separator: " · "))
                    .lineLimit(1)
                Spacer(minLength: 0)
                HStack(spacing: 4) {
                    inlineButton("queue-shuffle", title: L("Shuffle"), on: player.shuffle) { player.shuffle.toggle() }
                    Text("·")
                    inlineButton("queue-repeat", title: player.repeatMode == .one ? L("Repeat One") : L("Repeat"),
                                 on: player.repeatMode != .off) {
                        player.repeatMode = switch player.repeatMode { case .off: .all; case .all: .one; case .one: .off }
                    }
                }
                .padding(.trailing, -18)
            }
            .onMoveCommand { if $0 == .up { focus = "tab-queue" } }
            .font(.system(size: 24))
            .foregroundStyle(.white.opacity(0.68))
            .padding(.top, 8)
            .focusSection()
            queueRows(queue: Array(queue[start...]), offset: start, activeIndex: activeIndex)
                .padding(.top, 10)
        }
    }

    /// Board 2b «Shuffle · Repeat»: plain text links; white capsule only on focus.
    private func inlineButton(_ id: String, title: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            MusicInlineTextLabel(title: title, on: on)
        }
        .buttonStyle(LabelOnlyButtonStyle())
        .focusEffectDisabled()
        .focused($focus, equals: id)
        .accessibilityIdentifier("music.player.header." + id)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func queueRows(queue: [MusicItem], offset: Int, activeIndex: Int) -> some View {
        ScrollViewReader { reader in
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(Array(queue.enumerated()), id: \.offset) { position, track in
                        let index = offset + position
                        MusicRow(item: track, number: index + 1, trackCount: player.queue.count,
                                 active: activeIndex == index, showsArtwork: true, queueStyle: true, onMoveLeft: { focus = "play" },
                                 externalFocus: $focus, focusKey: "track-\(index)", menuLanguage: Localizer.language, openRelated: openRelated) {
                            // Choosing a track from the queue keeps the queue on
                            // screen (the Lyrics tab stays one click away).
                            prefersLyrics = false
                            let queue = player.queue
                            let source = player.source
                            player.shuffle = false
                            player.play(queue: queue, startAt: index, source: source)
                        }
                        .id(index)
                    }
                }
                // Covers line up 20 pt left of the column, as on board 2b.
                .padding(.horizontal, 28)
                .padding(.vertical, 12)
            }
            .padding(.horizontal, -48)
            .scrollClipDisabled()
            .frame(maxHeight: .infinity)
            .mask {
                LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.75),
                                       .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom)
                    .padding(.horizontal, -80)
                    .padding(.top, -40)
            }
            .focusSection()
            .task(id: offset) {
                // The list starts at the playing track; focus stays where the user is.
                reader.scrollTo(offset, anchor: .top)
            }
        }
    }

    private func isLiked(_ item: MusicItem) -> Bool {
        library.favorites.contains { $0.id == item.id } || savedLikes.split(separator: "\n").contains(Substring(item.id))
    }
    private func toggleLike(_ item: MusicItem) {
        var value = library
        var legacy = Set(savedLikes.split(separator: "\n").map(String.init))
        if isLiked(item) {
            value.favorites.removeAll { $0.id == item.id }
            legacy.remove(item.id)
        } else {
            value.toggleFavorite(item)
        }
        libraryData = value.data
        savedLikes = legacy.sorted().joined(separator: "\n")
    }

    private var playlistPicker: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                Text(L("Add to playlist")).font(Theme.Typography.shelfTitle)
                ForEach(library.playlists) { playlist in
                    MusicActionButton(title: playlist.name, symbol: "music.note.list") {
                        guard let item = player.current else { return }
                        var value = library
                        value.add(item, to: playlist.id)
                        libraryData = value.data
                        choosingPlaylist = false
                        showOptions = false
                    }
                }
                MusicActionButton(title: L("New playlist"), symbol: "plus") {
                    playlistName = ""
                    creatingPlaylist = true
                }
                if creatingPlaylist {
                    TextField(L("Playlist name"), text: $playlistName)
                    MusicActionButton(title: L("Save"), symbol: "checkmark") {
                        guard let item = player.current else { return }
                        var value = library
                        guard value.createPlaylist(playlistName, track: item) != nil else { return }
                        libraryData = value.data
                        creatingPlaylist = false
                        choosingPlaylist = false
                        showOptions = false
                    }
                }
                MusicActionButton(title: L("Cancel"), symbol: "xmark") {
                    creatingPlaylist = false
                    choosingPlaylist = false
                }
            }.padding(20)
        }
    }

    private func navigateRelated(_ target: MusicTrackLinks.Target) {
        guard let item = player.current else { return }
        relatedLookup?.cancel()
        relatedLookup = Task { @MainActor in
            let destination = await MusicTrackLinks.resolve(item, target: target, language: Localizer.language)
            guard !Task.isCancelled else { return }
            if let destination { openRelated(destination) }
            else { relatedUnavailable = true }
        }
    }

    private var options: some View {
        VStack(alignment: .leading, spacing: 22) {
            MusicActionButton(title: L("Go to album"), symbol: "square.stack") { navigateRelated(.album) }
                .accessibilityIdentifier("music.player.gotoAlbum")
            MusicActionButton(title: L("Go to artist"), symbol: "person.crop.circle") { navigateRelated(.artist) }
                .accessibilityIdentifier("music.player.gotoArtist")
            MusicActionButton(title: L("Add to playlist"), symbol: "text.badge.plus") { choosingPlaylist = true }
            MusicActionButton(title: L("Beginning"), symbol: "backward.end") { player.seek(to: 0); showOptions = false }
            MusicActionButton(title: L("Middle"), symbol: "arrow.left.and.right") { player.seek(to: player.duration / 2); showOptions = false }
            MusicActionButton(title: L("End"), symbol: "forward.end") { player.seek(to: max(0, player.duration - 1)); showOptions = false }
            MusicActionButton(title: L("Shuffle") + (player.shuffle ? " ✓" : ""), symbol: "shuffle") { player.shuffle.toggle() }
            MusicActionButton(title: L("Repeat") + (player.repeatMode == .all ? " ✓" : player.repeatMode == .one ? " 1" : ""), symbol: "repeat") {
                switch player.repeatMode {
                case .off: player.repeatMode = .all
                case .all: player.repeatMode = .one
                case .one: player.repeatMode = .off
                }
            }
            MusicActionButton(title: L("Seek backward"), symbol: "gobackward.15") { player.seek(to: player.clock.elapsed - 15) }
            MusicActionButton(title: L("Seek forward"), symbol: "goforward.15") { player.seek(to: player.clock.elapsed + 15) }
            MusicActionButton(title: L("Back"), symbol: "chevron.left") { revealQueue(); focus = "play" }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func control(_ id: String, _ symbol: String, label: String, main: Bool = false, tint: Color = .white, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            MusicTransportLabel(symbol: symbol, main: main, tint: tint)
        }
        .buttonStyle(LabelOnlyButtonStyle())
        .focusEffectDisabled()
        .focused($focus, equals: id)
        .accessibilityLabel(label)
    }
}

private struct MusicInlineTextLabel: View {
    let title: String
    let on: Bool
    @Environment(\.isFocused) private var focused
    var body: some View {
        Text(title)
            .font(.system(size: 24, weight: on ? .bold : .regular))
            .lineLimit(1).fixedSize()
            .foregroundStyle(focused ? Color.black : Color.white.opacity(on ? 1 : 0.68))
            .padding(.horizontal, 18)
            .frame(height: 48)
            .background { Capsule().fill(.white).opacity(focused ? 1 : 0) }
            .scaleEffect(focused ? 1.06 : 1)
            .animation(.easeOut(duration: 0.15), value: focused)
            .contentShape(.capsule)
    }
}

private struct MusicQueueActionLabel: View {
    let symbol: String?
    let title: String?
    /// Tabs only: the chosen tab is white, the other one gray. No fill, so
    /// the remote focus stays the only highlighted element.
    var selected: Bool? = nil
    /// The Lyrics tab of a track without lyrics.
    var dimmed = false
    @Environment(\.isFocused) private var focused
    var body: some View {
        HStack(spacing: 10) {
            if let symbol { Image(systemName: symbol).font(.system(size: 23, weight: .semibold)) }
            if let title { Text(title).font(.system(size: 24, weight: .semibold)).lineLimit(1).fixedSize() }
        }
        .foregroundStyle(focused ? Color.black : Color.white.opacity(dimmed ? 0.25 : selected == false ? 0.5 : 1))
        .padding(.horizontal, title == nil ? 0 : 22)
        .frame(minWidth: 60, minHeight: 60, maxHeight: 60)
        .background {
            if focused { Capsule().fill(.white) }
            else { FrostedPanelSurface(focused: false, radius: 30, alwaysVisible: true) }
        }
        .contentShape(.capsule)
    }
}

struct MusicTransportLabel: View {
    let symbol: String
    let main: Bool
    let tint: Color
    @Environment(\.isFocused) private var focused

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: main ? 28 : 23, weight: .semibold))
            .foregroundStyle(focused && main ? Color.black : tint.opacity(focused || main ? 1 : 0.75))
            .frame(width: main ? 104 : 60, height: main ? 104 : 60)
            .background {
                if focused && main { Circle().fill(.white) }
                else { FrostedPanelSurface(focused: focused, radius: main ? 52 : 30, alwaysVisible: main) }
            }
            .contentShape(.rect)
    }
}

struct MusicProgress: View {
    @Environment(MusicPlayer.self) private var player
    @FocusState private var focused: Bool
    @Binding var scrubbing: Bool
    var width: CGFloat = 540
    var enabled = true
    var idleDuration: TimeInterval = 0
    let onExitDown: () -> Void
    var acceptFocus: (() -> Bool)? = nil

    var body: some View {
        Button {
            // Directional input is captured on focus, not on Select.
        } label: {
        VStack(spacing: 6) {
            GeometryReader { geo in
                let progress = enabled && player.duration > 0 ? min(1, max(0, player.clock.elapsed / player.duration)) : 0
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(scrubbing ? 0.6 : 0.32)).frame(height: 8)
                    Capsule().fill(.white).frame(width: geo.size.width * progress, height: 8)
                    Circle().fill(.white)
                        .frame(width: 20, height: 20)
                        .offset(x: max(0, min(geo.size.width - 20, geo.size.width * progress - 10)))
                        .opacity(focused || scrubbing ? 1 : 0)
                }
            }.frame(height: 20)

            HStack {
                Text(musicTime(enabled ? player.clock.elapsed : 0))
                Spacer()
                Text("−" + musicTime(enabled ? max(0, player.duration - player.clock.elapsed) : idleDuration))
            }.font(Theme.Typography.detailItemMeta.monospacedDigit()).foregroundStyle(.white.opacity(0.7))
            Text(L("Move left or right to seek"))
                .font(Theme.Typography.detailItemMeta)
                .foregroundStyle(.white.opacity(0.8))
                .lineLimit(1)
                .frame(width: width, height: 26)
                .opacity(focused || scrubbing ? 1 : 0)
                .accessibilityHidden(true)
        }
        .frame(width: width, height: 90)
        .contentShape(Rectangle())
        }
        .buttonStyle(LabelOnlyButtonStyle())
        .focused($focused)
        .focusEffectDisabled()
        .accessibilityLabel(L("Playback position"))
        .accessibilityValue(musicTime(enabled ? player.clock.elapsed : 0))
        .accessibilityIdentifier("music.player.progress")
        .onMoveCommand { direction in
            guard focused, enabled else { return }
            switch direction {
            case .left: player.seek(to: player.clock.elapsed - 5)
            case .right: player.seek(to: player.clock.elapsed + 5)
            case .down, .up:
                scrubbing = false
                Task { @MainActor in
                    // The focus engine needs a rendered update after controls are enabled.
                    try? await Task.sleep(for: .milliseconds(150))
                    onExitDown()
                }
            default: break
            }
        }
        .onChange(of: focused) { _, value in
            if value, acceptFocus?() == false {
                scrubbing = false
                focused = false
                return
            }
            scrubbing = value && enabled
        }
        .onChange(of: enabled) { _, value in
            scrubbing = value && focused
        }
        .onDisappear { scrubbing = false }
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: player.seek(to: player.clock.elapsed + 5)
            case .decrement: player.seek(to: player.clock.elapsed - 5)
            @unknown default: break
            }
        }
    }
}

/// The approved boards' page background: near-black with soft green light,
/// the same tint as Settings (board 2 «bgblur»).
struct MusicBoardBackground: View {
    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            ZStack {
                Color(red: 0.039, green: 0.059, blue: 0.047)
                glow(Color(red: 132 / 255, green: 190 / 255, blue: 110 / 255).opacity(0.30), x: 0.15 * w, y: 0, rx: 0.7 * w, ry: 0.4 * h)
                glow(Color(red: 70 / 255, green: 130 / 255, blue: 95 / 255).opacity(0.26), x: 0.95 * w, y: 0.30 * h, rx: 0.6 * w, ry: 0.35 * h)
                glow(Color(red: 70 / 255, green: 130 / 255, blue: 95 / 255).opacity(0.26), x: 0.30 * w, y: 0.85 * h, rx: 0.7 * w, ry: 0.4 * h)
            }
        }
    }
    private func glow(_ color: Color, x: CGFloat, y: CGFloat, rx: CGFloat, ry: CGFloat) -> some View {
        // CSS «radial-gradient(ellipse rx ry at x y, color, transparent 70%)».
        Rectangle()
            .fill(RadialGradient(colors: [color, color.opacity(0)], center: .center, startRadius: 0, endRadius: 0.7 * rx))
            .frame(width: rx * 2, height: rx * 2)
            .scaleEffect(x: 1, y: ry / rx)
            .position(x: x, y: y)
    }
}
