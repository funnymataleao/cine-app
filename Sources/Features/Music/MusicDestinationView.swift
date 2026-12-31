import SwiftUI

struct MusicDestinationView: View {
    let item: MusicItem
    let profileID: UUID
    @MusicProfileValue private var libraryData: Data
    @MusicProfileValue private var savedLikes: String
    @Environment(\.musicArtworkActive) private var artworkActive
    @Environment(\.showMusicMenu) private var showMusicMenu
    @State private var scrubbing = false
    let client: YTMusicClient
    let televisionLibrary: Bool
    let initialArtistAlbums: [MusicItem]
    let initialArtistTracks: [MusicItem]
    let select: (MusicItem) -> Void
    let showPlayer: () -> Void
    @Environment(MusicPlayer.self) private var player
    @State private var collection: MusicCollectionPage?
    @State private var artist: MusicArtistPage?
    @State private var artistInfo: MusicArtistInfo?
    @State private var artistTopTracks: [MusicItem] = []
    @State private var artistShelf: MusicShelf?
    @State private var artistShelfItems: [MusicItem] = []
    @State private var artistShelfLoading = false
    @State private var artistShelfFailed = false
    @State private var artistBiographyExpanded = false
    @State private var failed = false
    @State private var downloadState: LibraryState = .unavailable
    @State private var downloadItem: MusicItem?
    @State private var downloadLookup: Task<Void, Never>?
    @FocusState private var focus: String?
    /// «Lyrics» on the album page swaps the track list for the lyrics in place:
    /// same header, same player, nothing else on screen changes.
    @State private var showingLyrics = false
    @State private var lastTrackFocus: String?
    @State private var pendingTrackFocus: String?
    @State private var inlineLyrics: TrackLyrics = .unavailable
    @State private var inlineLyricsTrack: String?
    @Namespace private var collectionFocus

    init(item: MusicItem, profileID: UUID, client: YTMusicClient, select: @escaping (MusicItem) -> Void, showPlayer: @escaping () -> Void, initialCollection: MusicCollectionPage? = nil, initialArtistAlbums: [MusicItem] = [], initialArtistTracks: [MusicItem] = [], televisionLibrary: Bool = false) {
        self.item = item
        self.profileID = profileID
        self.client = client
        self.televisionLibrary = televisionLibrary
        self.initialArtistAlbums = initialArtistAlbums
        self.initialArtistTracks = initialArtistTracks
        self.select = select
        self.showPlayer = showPlayer
        _collection = State(initialValue: initialCollection)
        _libraryData = MusicProfileValue(MusicLocalLibrary.key(profileID), fallback: Data())
        _savedLikes = MusicProfileValue("music.localLikes." + profileID.uuidString, fallback: "")
    }
    private var albumSaved: Bool {
        MusicLocalLibrary.forProfile(profileID, data: libraryData).albums.contains { $0.id == item.id }
    }
    private func toggleAlbum() {
        var library = MusicLocalLibrary.forProfile(profileID, data: libraryData)
        library.toggleAlbum(item)
        libraryData = library.data
    }

    var body: some View {
        Group {
            if MusicCatalog.isCatalog(item) && item.kind == .artist {
                savedArtistContent
            } else if let collection {
                collectionContent(collection)
                    .onAppear { PerfProbe.shared.musicAlbumReady() }
            } else if let artist {
                artistContent(artist)
                    .task(id: artist.artist.id + "-top-tracks") {
                        guard let shelf = artist.shelves.first(where: { $0.style == .songsGrid && $0.moreParams != nil }) else { return }
                        guard let full = try? await client.artistShelf(shelf), !Task.isCancelled else { return }
                        let verified = artist.ownTracks(full)
                        guard verified.count > artist.topTracks.count else { return }
                        artistTopTracks = verified
                        #if DEBUG
                        if ProcessInfo.processInfo.arguments.contains("-CINEArtistDiagnostics") {
                            print("CINE_ARTIST_TOP_TRACKS count=\(verified.count)")
                        }
                        #endif
                    }
                    .task(id: artist.artist.id) {
                        let info = await MusicArtistInfoService.shared.info(for: artist.artist, language: Localizer.language)
                        guard !Task.isCancelled else { return }
                        artistInfo = info
                    }
            } else {
                VStack(spacing: 24) {
                    Text(item.title).font(Theme.Typography.musicCollectionTitle)
                    if failed {
                        Text(L("Unable to load music")).foregroundStyle(.secondary)
                        Button(L("Retry")) { Task { await load() } }
                    } else { ProgressView() }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .focusSection()
        .task(id: item.id) { if collection == nil && artist == nil && !(MusicCatalog.isCatalog(item) && item.kind == .artist) { await load() } }
        .task(id: item.id + "-full") { await completeLibraryAlbum() }
    }

    private var savedArtistContent: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 48) {
                HStack(spacing: 32) {
                    MusicArtwork(item: item, size: 400).frame(width: 200, height: 200)
                        .clipShape(.rect(cornerRadius: 20))
                    Text(item.title).font(Theme.Typography.musicCollectionTitle)
                }.padding(.horizontal, Theme.Spacing.screenH)
                if !initialArtistAlbums.isEmpty {
                    Text(L("Albums")).font(Theme.Typography.shelfTitle).padding(.horizontal, Theme.Spacing.screenH)
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(260), spacing: 40), count: 6), alignment: .leading, spacing: 100) {
                        ForEach(initialArtistAlbums) { album in
                            MusicCatalogCard(item: album, language: Localizer.language, select: select)
                        }
                    }.padding(.horizontal, Theme.Spacing.screenH).focusSection()
                }
                if !initialArtistTracks.isEmpty {
                    Text(L("Songs")).font(Theme.Typography.shelfTitle).padding(.horizontal, Theme.Spacing.screenH)
                    LazyVStack(spacing: 12) {
                        ForEach(initialArtistTracks.enumerated(), id: \.element.id) { offset, track in
                            MusicRow(item: track, number: offset + 1, trackCount: initialArtistTracks.count, showsArtwork: true,
                                     menuLanguage: Localizer.language, openRelated: select) {
                                player.play(queue: initialArtistTracks, startAt: offset, source: item.title)
                                showPlayer()
                            }
                        }
                    }.padding(.horizontal, Theme.Spacing.screenH).focusSection()
                }
            }.padding(.top, 136).padding(.bottom, 132)
        }.scrollClipDisabled().musicBackToTop().focusSection()
    }

    private func collectionContent(_ page: MusicCollectionPage) -> some View {
        let activeID = player.current?.id
        // This page's tracks are the playing queue: «Listen» becomes Pause.
        let playingHere = activeID.map { id in page.tracks.contains { $0.id == id } } ?? false
        let playingNow = playingHere && player.isPlaying
        // Board 9: cover 540 at x 120, text column from x 780.
        return HStack(alignment: .top, spacing: 120) {
            VStack(alignment: .leading, spacing: 0) {
                MusicArtwork(item: page.item, size: 600, deferOffscreen: false)
                    .frame(width: 540, height: 540)
                    .clipShape(.rect(cornerRadius: 28))
                    .cardDepth(cornerRadius: 28)
                albumPlayer(page)
                    .padding(.top, 56)
            }
            .frame(width: 540, alignment: .leading)
            .padding(.top, MusicLayout.playerTop)
            .frame(maxHeight: .infinity, alignment: .topLeading)
            .focusSection()
            VStack(alignment: .leading, spacing: 20) {
                albumMetadata(page)
                    .padding(.leading, MusicRow.numberLeadingInset)
                    .padding(.trailing, MusicRow.listInset)
                HStack(spacing: 20) {
                    MusicActionButton(title: L(playingNow ? "Pause" : "Listen"), symbol: playingNow ? "pause.fill" : "play.fill") {
                        if playingHere {
                            player.togglePlayPause()
                        } else {
                            play(page, at: 0, shuffled: false)
                        }
                    }
                    .focused($focus, equals: "play")
                    .prefersDefaultFocus(true, in: collectionFocus)
                    .accessibilityIdentifier("music.album.play")
                    .onMoveCommand { direction in
                        if direction == .left { focus = "inlinePlay" }
                        if direction == .right { focus = "shuffle" }
                    }
                    MusicActionButton(title: L("Shuffle"), symbol: "shuffle") {
                        play(page, at: 0, shuffled: true)
                    }
                    .focused($focus, equals: "shuffle")
                    .accessibilityIdentifier("music.album.shuffle")
                    .onMoveCommand { direction in
                        if direction == .left { focus = "play" }
                    }
                    if isAlbum && (onDisk || MusicLibraryManager.configured != nil) {
                        Button { startDownload(page.item) } label: {
                            MusicDownloadLabel(state: onDisk ? .available : downloadState)
                        }
                        .buttonStyle(LabelOnlyButtonStyle())
                        .focusEffectDisabled()
                        .focused($focus, equals: "download")
                        .accessibilityIdentifier("music.album.download")
                    }
                    Spacer(minLength: 0)
                    MusicAlbumFavoriteButton(saved: false, symbol: showingLyrics ? "quote.bubble.fill" : "quote.bubble") {
                        showLyrics(page)
                    }
                    .accessibilityLabel(L("Lyrics"))
                    .focused($focus, equals: "lyrics")
                    .accessibilityIdentifier("music.album.lyrics")
                    MusicAlbumFavoriteButton(saved: false, symbol: "ellipsis") {
                        showMusicMenu?(MusicMenuRequest(item: page.item, language: Localizer.language, open: select, remove: nil,
                                                        restore: { focus = "more" }))
                    }
                    .accessibilityLabel(L("More"))
                    .focused($focus, equals: "more")
                    .accessibilityIdentifier("music.album.more")
                }
                .lineLimit(1)
                .minimumScaleFactor(0.78)
                .padding(.leading, MusicRow.numberLeadingInset)
                .padding(.trailing, MusicRow.listInset)
                if isAlbum, let status = sourceStatus {
                    HStack(spacing: 10) {
                        Image(systemName: onDisk ? "internaldrive.fill" : "dot.radiowaves.left.and.right")
                        Text(status).lineLimit(1)
                    }
                    .font(Theme.Typography.detailItemMeta)
                    .foregroundStyle(.secondary)
                    .padding(.leading, MusicRow.numberLeadingInset)
                }
                let lyricsReady = inlineLyricsTrack != nil && inlineLyricsTrack == player.current?.id
                if showingLyrics && playingHere && !(lyricsReady && inlineLyrics == .unavailable) {
                    MusicLyricsColumn(lyrics: lyricsReady ? inlineLyrics : .unavailable, item: player.current, clock: player.clock,
                                      duration: inlineLyricsDuration, focus: $focus, seek: { player.seek(to: $0) })
                        .id(player.current?.id)
                        .padding(.leading, MusicRow.numberLeadingInset)
                        .padding(.top, 12)
                        .frame(maxHeight: .infinity)
                        .layoutPriority(1)
                } else {
                ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(page.tracks.enumerated(), id: \.offset) { index, track in
                            MusicRow(item: track, number: index + 1, trackCount: page.tracks.count, active: activeID == track.id, onMoveLeft: { focus = "inlinePlay" },
                                     externalFocus: $focus, focusKey: "track-" + String(index),
                                     menuLanguage: Localizer.language, openRelated: select) {
                                lastTrackFocus = "track-" + String(index)
                                play(page, at: index, shuffled: false)
                            }
                            .id("track-" + String(index))
                            .task(id: pendingTrackFocus) {
                                let key = "track-" + String(index)
                                guard pendingTrackFocus == key else { return }
                                // A lazy row must be mounted before tvOS can give it focus.
                                await Task.yield()
                                guard !Task.isCancelled, pendingTrackFocus == key else { return }
                                focus = key
                                pendingTrackFocus = nil
                            }
                        }
                    }
                    .padding(.horizontal, MusicRow.listInset + 48)
                    .padding(.vertical, 24)
                }
                .padding(.horizontal, -48)
                .frame(maxHeight: .infinity)
                .layoutPriority(1)
                .focusSection()
                // The playing track stays in view as the queue moves on, unless
                // focus is in the list (then the list is the user's to scroll).
                .onChange(of: focus) { _, key in
                    guard let key else { return }
                    lastTrackFocus = key.hasPrefix("track-") ? key : nil
                }
                .onChange(of: MusicIdleMonitor.shared.showing) { _, showing in
                    guard !showing, let key = lastTrackFocus else { return }
                    pendingTrackFocus = key
                    reader.scrollTo(key, anchor: .center)
                }
                .onChange(of: playingHere ? activeID : nil, initial: true) { _, id in
                    guard let id, let focus, !focus.hasPrefix("track-"),
                          let index = page.tracks.firstIndex(where: { $0.id == id }) else { return }
                    withAnimation(.easeInOut(duration: 0.3)) { reader.scrollTo("track-" + String(index), anchor: .center) }
                }
                }
                }
            }
            .frame(width: 1020)
            .disabled(scrubbing)
            .accessibilityHidden(scrubbing)
        }
        .onExitCommand(perform: scrubbing ? { scrubbing = false; focus = "inlinePlay" }
                       : (showingLyrics ? { showingLyrics = false } : nil))
        .task(id: showingLyrics ? inlineLyricsKey : "") {
            guard showingLyrics, let item = player.current else { return }
            if inlineLyricsTrack == item.id, inlineLyrics != .unavailable { return }
            let result = (try? await LyricsClient.shared.lyrics(for: item, duration: inlineLyricsDuration)) ?? .unavailable
            guard !Task.isCancelled, player.current?.id == item.id else { return }
            inlineLyrics = result
            inlineLyricsTrack = item.id
        }
        .padding(EdgeInsets(top: MusicLayout.contentTop, leading: 120, bottom: 0, trailing: 120))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .focusScope(collectionFocus)
        .defaultFocus($focus, "play")
        .task(id: page.item.id) {
            try? await Task.sleep(for: .milliseconds(250))
            if !Task.isCancelled, focus == nil, lastTrackFocus == nil { focus = "play" }
        }
        .task(id: MusicDownloads.shared.observationID(page.item, picking: downloadItem != nil)) {
            guard downloadItem == nil, isAlbum, !onDisk else { return }
            await MusicDownloads.shared.observe(page.item) { downloadState = $0 }
        }
        .fullScreenCover(item: $downloadItem) { album in
            LibraryReleasePicker(target: .music(album)) { downloadState = .queued }
        }
        .onDisappear { downloadLookup?.cancel() }
    }

    private var isAlbum: Bool { item.kind == .album || item.kind == .single }
    private var onDisk: Bool { MusicDiskIndex.shared.contains(item) || (collection.map { MusicDiskIndex.shared.contains($0.item) } ?? false) }
    private var sourceStatus: String? {
        if onDisk { return L("On disk") }
        switch downloadState {
        case .downloading: return downloadState.label
        case .queued: return L("Online while downloading")
        default: return L("Online · plays via YouTube Music")
        }
    }

    private func showLyrics(_ page: MusicCollectionPage) {
        let playing = player.current.map { track in page.tracks.contains { $0.id == track.id } } ?? false
        if !playing { play(page, at: 0, shuffled: false) }
        showingLyrics.toggle()
    }

    private var inlineLyricsDuration: TimeInterval {
        player.current?.duration.flatMap { $0 > 0 ? $0 : nil } ?? player.duration
    }
    private var inlineLyricsKey: String {
        (player.current?.id ?? "") + ":" + String(Int(inlineLyricsDuration.rounded()))
    }

    private func startDownload(_ album: MusicItem) {
        guard !onDisk, downloadState == .unavailable || downloadState.canAdd else { return }
        guard MusicCatalog.isCatalog(album) else { downloadItem = album; return }
        downloadLookup?.cancel()
        downloadLookup = Task { @MainActor in
            let match = try? await MusicCatalogMatches.shared.match(album, language: Localizer.language)
            guard !Task.isCancelled else { return }
            if let match { downloadItem = match } else { downloadState = .failed(L("No verified music relationship")) }
        }
    }

    private func albumMetadata(_ page: MusicCollectionPage) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text([L(isAlbum ? "Album" : "Playlist"), page.year,
                  MusicCatalog.isCatalog(page.item) || MusicCatalog.isCatalog(item) ? L("From Apple Music") : nil]
                .compactMap { $0 }.joined(separator: " · ").uppercased())
                .font(.system(size: 22, weight: .bold))
                .tracking(2.5)
                .foregroundStyle(.secondary)
                .padding(.bottom, 6)
            Text(page.item.title)
                .font(.system(size: 60, weight: .heavy))
                .tracking(-1.2)
                .lineLimit(2)
                .minimumScaleFactor(0.7)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("music.album.title")
            if !page.item.artists.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 14) {
                        ForEach(Array(page.item.artists.enumerated()), id: \.offset) { _, artist in
                            if let id = artist.id {
                                Button {
                                    select(MusicItem(id: id, kind: .artist, title: artist.name, subtitle: "", artists: [], album: nil, thumbnail: nil, duration: nil, explicit: false, playlistId: nil))
                                } label: {
                                    MusicArtistLinkLabel(name: artist.name)
                                }
                                .buttonStyle(LabelOnlyButtonStyle())
                                .focusEffectDisabled()
                            } else {
                                Text(artist.name).font(.system(size: 31, weight: .semibold)).lineLimit(1)
                            }
                        }
                    }
                }
                .scrollIndicators(.hidden)
                .scrollClipDisabled()
            } else if !page.item.subtitle.isEmpty {
                Text(page.item.subtitle).font(.system(size: 31, weight: .semibold)).lineLimit(1)
            }
            Text([L("%d tracks", page.trackCount ?? page.tracks.count), page.totalDuration]
                .compactMap { $0 }.joined(separator: " · "))
                .font(.system(size: 24))
                .foregroundStyle(.tertiary)
                .lineLimit(1)
            if let description = page.description, !description.isEmpty {
                Text(description).font(Theme.Typography.detailItemMeta)
                    .foregroundStyle(.secondary).lineLimit(2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func albumPlayer(_ page: MusicCollectionPage) -> some View {
        let current = player.current
        let isCurrentAlbum = current.map { track in page.tracks.contains { $0.id == track.id } } ?? false
        let track = isCurrentAlbum ? current : page.tracks.first
        let liked = track.map { t in
            MusicLocalLibrary.forProfile(profileID, data: libraryData).favorites.contains { $0.id == t.id } ||
            savedLikes.split(separator: "\n").contains(Substring(t.id))
        } ?? false
        return VStack(alignment: .leading, spacing: 6) {
            Marquee(track?.title ?? L("No tracks"), active: isCurrentAlbum && player.isPlaying)
                .font(Theme.Typography.musicTrackTitle)
                .frame(maxWidth: .infinity, alignment: .leading)
            MusicProgress(scrubbing: $scrubbing, width: 540, enabled: isCurrentAlbum, idleDuration: track?.duration ?? 0, onExitDown: { focus = "inlinePlay" })
                .opacity(isCurrentAlbum ? 1 : 0.4)
                .disabled(!isCurrentAlbum)
            HStack(spacing: 0) {
                inlineControl(liked ? "heart.fill" : "heart", label: L("Like")) {
                    guard let track else { return }
                    var library = MusicLocalLibrary.forProfile(profileID, data: libraryData)
                    var legacy = Set(savedLikes.split(separator: "\n").map(String.init))
                    if liked {
                        library.favorites.removeAll { $0.id == track.id }
                        legacy.remove(track.id)
                    } else { library.toggleFavorite(track) }
                    libraryData = library.data
                    savedLikes = legacy.sorted().joined(separator: "\n")
                }
                .accessibilityIdentifier("music.album.inline.favorite")
                Spacer(minLength: 0)
                inlineControl("backward.fill", label: L("Previous")) { if isCurrentAlbum { player.previous() } }
                    .disabled(!isCurrentAlbum)
                    .accessibilityIdentifier("music.album.inline.previous")
                Spacer(minLength: 0)
                inlineControl(isCurrentAlbum && player.isPlaying ? "pause.fill" : "play.fill",
                              label: L(isCurrentAlbum && player.isPlaying ? "Pause" : "Listen"), main: true) {
                    if isCurrentAlbum { player.togglePlayPause() }
                    else { play(page, at: 0, shuffled: false) }
                }
                .focused($focus, equals: "inlinePlay")
                .accessibilityIdentifier("music.album.inline.toggle")
                Spacer(minLength: 0)
                inlineControl("forward.fill", label: L("Next")) { if isCurrentAlbum { player.next() } }
                    .disabled(!isCurrentAlbum)
                    .accessibilityIdentifier("music.album.inline.next")
                Spacer(minLength: 0)
                inlineControl("arrow.up.left.and.arrow.down.right", label: L("Now Playing"), action: showPlayer)
                    .disabled(player.current == nil)
                    .accessibilityIdentifier("music.album.inline.expand")
            }
        }
        .frame(width: 540, alignment: .leading)
    }

    private func inlineControl(_ symbol: String, label: String, main: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            MusicTransportLabel(symbol: symbol, main: main, tint: .white)
        }
        .buttonStyle(LabelOnlyButtonStyle())
        .focusEffectDisabled()
        .accessibilityLabel(label)
    }

    private func artistContent(_ page: MusicArtistPage) -> some View {
        let local = MusicLocalLibrary.forProfile(profileID, data: libraryData)
        let tracks = local.visible(artistTopTracks.isEmpty ? page.topTracks : artistTopTracks)
        let visibleShelves = page.shelves.map { shelf in
            var value = shelf
            if shelf.style == .songsGrid && !artistTopTracks.isEmpty {
                value.items = artistTopTracks
            }
            return value
        }.filter { !local.visible($0.items).isEmpty }
        return ZStack {
            ScrollView {
                    LazyVStack(alignment: .leading, spacing: 48) {
                        artistHeader(page, tracks: tracks)
                        ForEach(Array(visibleShelves.enumerated()), id: \.element.id) { index, shelf in
                            let visible = local.visible(shelf.items)
                            let isAlbums = visible.allSatisfy { $0.kind == .album || $0.kind == .single }
                            let width: CGFloat = shelf.style == .videos ? 416 : 260
                            VStack(alignment: .leading, spacing: 16) {
                                Text(shelf.title)
                                    .font(Theme.Typography.shelfTitle)
                                    .padding(.horizontal, Theme.Spacing.screenH)
                                if shelf.style == .songsGrid {
                                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 64, alignment: .leading), count: 3),
                                              alignment: .leading, spacing: 16) {
                                        ForEach(Array(visible.prefix(9).enumerated()), id: \.offset) { _, song in
                                            MusicSongGridRow(item: song) {
                                                let queue = tracks.isEmpty ? visible : tracks
                                                let position = queue.firstIndex(where: { $0.id == song.id }) ?? 0
                                                player.shuffle = false
                                                player.play(queue: queue, startAt: position, source: page.artist.title)
                                                showPlayer()
                                            }
                                        }
                                    }
                                    .padding(.horizontal, Theme.Spacing.screenH)
                                    .focusSection()
                                } else {
                                ScrollView(.horizontal) {
                                    LazyHStack(alignment: .top, spacing: 28) {
                                        ForEach(Array((shelf.style == .songsGrid ? Array(visible.prefix(MusicCatalogMatch.shelfPreviewLimit)) : visible).enumerated()), id: \.offset) { column, entry in
                                            let card = MusicCard(item: entry) {
                                                if shelf.style == .songsGrid, let position = tracks.firstIndex(where: { $0.id == entry.id }) {
                                                    player.shuffle = false
                                                    player.play(queue: tracks, startAt: position, source: page.artist.title)
                                                    showPlayer()
                                                } else { select(entry) }
                                            }
                                            .withTrackLinks(language: Localizer.language, open: select)
                                            .artistShelfSize(width: width, widescreen: shelf.style == .videos)
                                            .onCardFocus {
                                                guard artworkActive else { return }
                                                let next = Array(visible.dropFirst(column + 1).prefix(6))
                                                await MusicCoverPrefetch.prefetch(next, widescreen: shelf.style == .videos)
                                            }
                                            if index == 0 && column == 0 {
                                                card.withAccessibilityID("music.artist.firstCard")
                                            } else {
                                                card
                                            }
                                        }
                                        if shelf.moreParams != nil && !(isAlbums && visible.count < 7) {
                                            Button {
                                                artistShelf = shelf
                                                artistShelfItems = visible
                                                artistShelfFailed = false
                                                artistShelfLoading = shelf.moreParams != nil
                                            } label: {
                                                HStack(spacing: 12) {
                                                    Text(L("See All")).font(Theme.Typography.shelfName)
                                                    Image(systemName: "chevron.right")
                                                }
                                                .frame(width: width, height: shelf.style == .videos ? width * 9 / 16 : width)
                                            }
                                            .buttonStyle(.card)
                                            .accessibilityIdentifier("music.artist.shelf.all.\(index)")
                                        }
                                    }
                                    .padding(.leading, Theme.Spacing.screenH)
                                    .padding(.trailing, Theme.Spacing.screenH)
                                    .padding(.vertical, 16)
                                }
                                .scrollClipDisabled()
                                .musicShelfPrefetch(visible, widescreen: shelf.style == .videos)
                                .focusSection()
                                }
                            }
                            .id(shelf.id)
                        }
                        if let info = artistInfo, !info.members.isEmpty {
                            artistMembers(info.members)
                                .padding(.horizontal, Theme.Spacing.screenH)
                        }
                    }
                    .padding(.bottom, 80)
                }
                .scrollClipDisabled()
                .ignoresSafeArea(edges: .top)
                .defaultScrollAnchor(.top)
                .musicBackToTop()
                .defaultFocus($focus, tracks.isEmpty ? "artist-radio" : "artist-play", priority: .userInitiated)
                .task(id: page.artist.id) {
                    try? await Task.sleep(for: .milliseconds(300))
                    if !Task.isCancelled { focus = tracks.isEmpty ? "artist-radio" : "artist-play" }
                }
            .environment(\.musicArtworkActive, artworkActive && artistShelf == nil)
            .opacity(artistShelf == nil ? 1 : 0)
            .disabled(artistShelf != nil)
            .accessibilityHidden(artistShelf != nil)
            if let shelf = artistShelf {
                artistFullShelf(shelf)
                    .task(id: shelf.id) { await loadArtistShelf(shelf) }
                    .onExitCommand { artistShelf = nil }
            }
        }
    }

    /// Board 5: the artist photo fills the top of the screen; name, short
    /// biography and actions sit on its dark left side.
    private func artistHeader(_ page: MusicArtistPage, tracks: [MusicItem]) -> some View {
        let overline = ([artistInfo?.origin] + (artistInfo?.genres.prefix(2).map { Optional($0) } ?? []) + [page.subscribers])
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ").uppercased()
        return ZStack(alignment: .topLeading) {
            ZStack {
                RemoteImage(url: page.banner ?? page.artist.thumbnail, fit: .fill, maxPixelOverride: 3840) {
                    Color.clear
                }
                .frame(width: 1920, height: 760)
                .clipped()
                .accessibilityIdentifier("music.artist.banner")
                LinearGradient(stops: [.init(color: .black.opacity(0.85), location: 0), .init(color: .black.opacity(0.35), location: 0.5),
                                       .init(color: .clear, location: 0.75)], startPoint: .leading, endPoint: .trailing)
            }
            .frame(width: 1920, height: 760)
            // Photo and shade dissolve into the page background together: no edge.
            .mask(LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.45),
                                         .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom))
            .allowsHitTesting(false)
            VStack(alignment: .leading, spacing: 0) {
                if !overline.isEmpty {
                    Text(overline)
                        .font(.system(size: 22, weight: .bold)).tracking(2.5)
                        .foregroundStyle(.white.opacity(0.72))
                        .lineLimit(1)
                }
                Text(page.artist.title)
                    .font(.system(size: 110, weight: .heavy))
                    .tracking(-3.5)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .padding(.top, 14)
                    .accessibilityAddTraits(.isHeader)
                if let description = page.description, !description.isEmpty {
                    artistBiography(description)
                        .padding(.top, 20)
                }
                HStack(spacing: 24) {
                    if !tracks.isEmpty {
                        MusicActionButton(title: L("Listen"), symbol: "play.fill") {
                            player.shuffle = false
                            player.play(queue: tracks, startAt: 0, source: page.artist.title)
                            showPlayer()
                        }
                        .focused($focus, equals: "artist-play")
                        .accessibilityIdentifier("music.artist.play")
                        MusicActionButton(title: L("Shuffle"), symbol: "shuffle") {
                            player.shuffle = false
                            player.play(queue: tracks.shuffled(), startAt: 0, source: page.artist.title)
                            showPlayer()
                        }
                        .focused($focus, equals: "artist-shuffle")
                        .accessibilityIdentifier("music.artist.shuffle")
                    }
                    MusicActionButton(title: L("Radio"), symbol: "dot.radiowaves.left.and.right") {
                        player.play(page.artist)
                        showPlayer()
                    }
                    .focused($focus, equals: "artist-radio")
                    .accessibilityIdentifier("music.artist.radio")
                    MusicAlbumFavoriteButton(saved: MusicLocalLibrary.forProfile(profileID, data: libraryData).isSaved(page.artist)) {
                        var library = MusicLocalLibrary.forProfile(profileID, data: libraryData)
                        library.toggleSaved(page.artist)
                        libraryData = library.data
                    }
                    .focused($focus, equals: "artist-favorite")
                    .accessibilityLabel(L("Favorites"))
                    .accessibilityIdentifier("music.artist.favorite")
                }
                .padding(.top, 36)
            }
            .frame(width: 1100, alignment: .leading)
            .padding(.leading, Theme.Spacing.screenH)
            .padding(.top, 180)
            .environment(\.colorScheme, .dark)
        }
        .frame(width: 1920, alignment: .topLeading)
        .frame(minHeight: 760, alignment: .topLeading)
    }

    /// Whole sentences up to about three lines: never cut mid-word, never «…».
    private static func biographyPreview(_ paragraph: String) -> String {
        guard paragraph.count > 240 else { return paragraph }
        var preview = ""
        paragraph.enumerateSubstrings(in: paragraph.startIndex..., options: .bySentences) { sentence, _, _, stop in
            guard let sentence else { return }
            if !preview.isEmpty && preview.count + sentence.count > 240 { stop = true; return }
            preview += sentence
        }
        if preview.count > 300 || preview.isEmpty {
            let words = paragraph.split(separator: " ")
            preview = ""
            for word in words { if preview.count + word.count > 230 { break }; preview += (preview.isEmpty ? "" : " ") + word }
        }
        return preview.trimmingCharacters(in: .whitespaces)
    }

    private func artistBiography(_ description: String) -> some View {
        let lines = description.components(separatedBy: "\n")
        let sourceIndex = lines.firstIndex { line in
            line.localizedCaseInsensitiveContains("wikipedia.org") ||
            line.localizedCaseInsensitiveContains("creativecommons.org")
        }
        let paragraphs = (sourceIndex.map { Array(lines.prefix($0)) } ?? lines)
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let text = artistBiographyExpanded ? paragraphs.joined(separator: "\n\n") : Self.biographyPreview(paragraphs.first ?? description)
        return Button { artistBiographyExpanded.toggle() } label: {
            MusicBiographyLabel(text: text, expanded: artistBiographyExpanded)
        }
        .buttonStyle(LabelOnlyButtonStyle())
        .focusEffectDisabled()
        .accessibilityIdentifier("music.artist.bio.more")
    }

    private func artistFullShelf(_ shelf: MusicShelf) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                Text(shelf.title).font(Theme.Typography.shelfTitle)
                if artistShelfLoading { ProgressView() }
                if artistShelfFailed {
                    MusicActionButton(title: L("Retry"), symbol: "arrow.clockwise") {
                        Task { await loadArtistShelf(shelf) }
                    }
                }
                let width: CGFloat = shelf.style == .videos ? 416 : 260
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(width), spacing: 28, alignment: .top), count: shelf.style == .videos ? 4 : 6), alignment: .leading, spacing: 36) {
                    ForEach(Array(artistShelfItems.enumerated()), id: \.offset) { _, entry in
                        MusicCard(item: entry) {
                            if shelf.style == .songsGrid, let index = artistShelfItems.firstIndex(where: { $0.id == entry.id }) {
                                player.shuffle = false
                                player.play(queue: artistShelfItems, startAt: index, source: shelf.title)
                                showPlayer()
                            } else { select(entry) }
                        }
                            .withTrackLinks(language: Localizer.language, open: select)
                            .artistShelfSize(width: width, widescreen: shelf.style == .videos)
                    }
                }
            }
            .padding(.horizontal, Theme.Spacing.screenH)
            .padding(.top, 160)
            .padding(.bottom, 80)
        }
        .scrollClipDisabled()
        .musicBackToTop()
        .focusSection()
    }

    @MainActor private func loadArtistShelf(_ shelf: MusicShelf) async {
        guard shelf.moreParams != nil else { return }
        artistShelfLoading = true
        artistShelfFailed = false
        defer { artistShelfLoading = false }
        do {
            let items = try await client.artistShelf(shelf)
            guard !Task.isCancelled, artistShelf?.id == shelf.id else { return }
            let verified = shelf.style == .songsGrid ? (artist?.ownTracks(items) ?? []) : items
            if !verified.isEmpty {
                artistShelfItems = MusicLocalLibrary.forProfile(profileID, data: libraryData).visible(verified)
            }
        } catch {
            if !Task.isCancelled { artistShelfFailed = true }
        }
    }

    private func artistMembers(_ members: [MusicArtistInfo.Member]) -> some View {
        VStack(alignment: .leading, spacing: 24) {
            Text(L("Band members")).font(Theme.Typography.shelfTitle)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 36) {
                    ForEach(members) { member in
                        VStack(alignment: .leading, spacing: 10) {
                            RemoteImage(url: member.photo, fit: .fill, maxPixelOverride: 400) {
                                ZStack {
                                    FrostedPanelSurface(focused: false, radius: 100, alwaysVisible: true)
                                    Image(systemName: "person.fill")
                                        .font(Theme.Typography.musicArtistTitle)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .frame(width: 200, height: 200)
                            .clipShape(Circle())
                            Text(member.name).font(Theme.Typography.detailItemTitle).lineLimit(2)
                            if !member.role.isEmpty {
                                Text(member.role).font(Theme.Typography.detailItemMeta)
                                    .foregroundStyle(.secondary).lineLimit(2)
                            }
                            if let credit = member.credit {
                                Text(credit).font(.caption2).foregroundStyle(.secondary).lineLimit(3)
                            }
                        }
                        .frame(width: 240, alignment: .leading)
                        .focusable()
                        .focusEffectDisabled()
                        .accessibilityLabel(member.name)
                    }
                }
                .padding(.vertical, 12)
            }.scrollClipDisabled()
            Text("MusicBrainz · Wikimedia Commons").font(Theme.Typography.detailItemMeta)
                .foregroundStyle(.secondary)
        }
    }

    private func play(_ page: MusicCollectionPage, at index: Int, shuffled: Bool) {
        guard page.tracks.indices.contains(index) else { return }
        player.shuffle = false
        let covered = page.tracks.map { $0.withArtwork(from: page.item) }
        let tracks = shuffled ? covered.shuffled() : covered
        player.play(queue: tracks, startAt: index, source: page.item.title, continueWithRadio: !isAlbum)
    }

    /// A library album often holds only the tracks that were imported (one
    /// song of «Пятница»): show the whole album from YouTube Music instead.
    @MainActor private func completeLibraryAlbum() async {
        guard item.kind == .album || item.kind == .single, MusicCatalog.isCatalog(item) else { return }
        guard let match = try? await MusicCatalogMatches.shared.match(item, language: Localizer.language),
              !Task.isCancelled,
              let online = try? await client.album(match.id), !Task.isCancelled,
              online.tracks.count > (collection?.tracks.count ?? 0) else { return }
        let base = collection
        let tracks = online.tracks.map { $0.withArtwork(from: base?.item ?? item) }
        collection = .init(item: base?.item ?? item, description: base?.description ?? online.description,
                           year: base?.year ?? online.year, trackCount: tracks.count,
                           totalDuration: online.totalDuration, tracks: tracks, continuation: nil)
    }

    @MainActor private func load() async {
        failed = false
        do {
            if televisionLibrary {
                let page = try await YouTubeAccount.shared.tvPlaylist(item, profile: profileID, language: Localizer.language)
                let tracks = (item.kind == .playlist ? page.tracks.filter(MusicCatalogMatch.isMusicTrack) : page.tracks)
                let visible = MusicLocalLibrary.forProfile(profileID).visible(tracks)
                collection = .init(item: page.item, description: page.description, year: page.year,
                                   trackCount: visible.count, totalDuration: nil, tracks: visible, continuation: nil)
                return
            }
            switch item.kind {
            case .album, .single:
                collection = try await client.album(item.id)
            case .playlist, .station:
                let page = try await client.playlist(item.playlistId ?? item.id)
                let tracks = MusicLocalLibrary.forProfile(profileID).visible(page.tracks.filter(MusicCatalogMatch.isMusicTrack))
                collection = .init(item: page.item, description: page.description, year: page.year, trackCount: tracks.count,
                                   totalDuration: nil, tracks: tracks, continuation: nil)
            case .artist:
                artist = try await client.artist(item.id)
            default: failed = true
            }
        } catch {
            if !Task.isCancelled { failed = true }
        }
    }
}

struct MusicActionButton: View {
    let title: String
    let symbol: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            MusicActionLabel(title: title, symbol: symbol)
        }
        .buttonStyle(LabelOnlyButtonStyle())
        .focusEffectDisabled()
    }
}

private struct MusicActionLabel: View {
    let title: String
    let symbol: String
    @Environment(\.isFocused) private var focused

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 23, weight: .semibold))
                .frame(width: 28, height: 28)
            Text(title)
                .font(.system(size: 29, weight: .semibold))
        }
        .foregroundStyle(focused ? Color.black : Color.primary)
        .padding(.horizontal, 28)
        .frame(height: 76)
        .background {
            if focused { Capsule().fill(.white) }
            else { FrostedPanelSurface(focused: false, radius: 38, alwaysVisible: true) }
        }
        .contentShape(.capsule)
    }
}


/// «+ Скачать» / «46 %» / «На диске»: same capsule as Listen and Shuffle.
private struct MusicDownloadLabel: View {
    let state: LibraryState
    @Environment(\.isFocused) private var focused

    private var title: String {
        switch state {
        case .available: L("On disk")
        case .downloading(let percent): "\(percent)%"
        case .importing: state.label
        case .queued, .requested: L("In queue")
        case .failed: L("Download")
        default: L("Download")
        }
    }

    var body: some View {
        HStack(spacing: 12) {
            switch state {
            case .available:
                Image(systemName: "checkmark.circle.fill").font(.system(size: 23, weight: .semibold))
            case .downloading(let percent):
                ZStack {
                    Circle().stroke(Color.primary.opacity(0.25), lineWidth: 4)
                    Circle().trim(from: 0, to: CGFloat(percent) / 100)
                        .stroke(focused ? Color.black : Color.primary, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
                .frame(width: 26, height: 26)
            case .queued, .requested, .importing:
                Image(systemName: "clock").font(.system(size: 23, weight: .semibold))
            default:
                Image(systemName: "plus").font(.system(size: 23, weight: .semibold))
            }
            Text(title).font(.callout.weight(.semibold)).monospacedDigit().lineLimit(1)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(state.canAdd || state == .unavailable || state == .available ? title : state.label)
        .foregroundStyle(focused ? Color.black : Color.primary)
        .padding(.horizontal, 28)
        .frame(height: 76)
        .background {
            if focused { Capsule().fill(.white) }
            else { FrostedPanelSurface(focused: false, radius: 38, alwaysVisible: true) }
        }
        .contentShape(.capsule)
    }
}

private struct MusicAlbumFavoriteButton: View {
    let saved: Bool
    var symbol: String? = nil
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            MusicAlbumFavoriteLabel(saved: saved, symbol: symbol)
        }
        .buttonStyle(LabelOnlyButtonStyle())
        .focusEffectDisabled()
    }
}

private struct MusicAlbumFavoriteLabel: View {
    let saved: Bool
    var symbol: String? = nil
    @Environment(\.isFocused) private var focused
    var body: some View {
            Image(systemName: symbol ?? (saved ? "heart.fill" : "heart"))
                .font(Theme.Typography.detailItemMeta)
                .foregroundStyle(focused ? Color.black : Color.primary)
                .frame(width: 76, height: 76)
                .background {
                    if focused { Circle().fill(.white) }
                    else { FrostedPanelSurface(focused: false, radius: 38, alwaysVisible: true) }
                }
                .contentShape(Circle())
    }
}

/// Biography on the artist banner: three lines and a bold «Read more»;
/// the focused paragraph gets a soft glass plate.
private struct MusicBiographyLabel: View {
    let text: String
    let expanded: Bool
    @Environment(\.isFocused) private var focused
    var body: some View {
        (Text(text + " ") + Text(L(expanded ? "Show Less" : "Read More")).fontWeight(.bold))
            .font(.system(size: 27))
            .lineSpacing(8)
            .foregroundStyle(.white)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 20).padding(.vertical, 12)
            .background(.white.opacity(focused ? 0.16 : 0), in: .rect(cornerRadius: 20, style: .continuous))
            .scaleEffect(focused ? 1.02 : 1)
            .padding(.horizontal, -20).padding(.vertical, -12)
            .animation(.easeOut(duration: 0.16), value: focused)
    }
}

/// Board 5 popular song: 72 pt cover, title, «Album · year» with the on-disk glyph.
struct MusicSongGridRow: View {
    let item: MusicItem
    /// Search shows «Artist · Album» and the duration (board 4).
    var showsArtist = false
    let action: () -> Void
    var body: some View {
        Button(action: action) { Label(item: item, showsArtist: showsArtist) }
            .buttonStyle(LabelOnlyButtonStyle())
            .focusEffectDisabled()
    }
    private struct Label: View {
        let item: MusicItem
        let showsArtist: Bool
        @Environment(\.isFocused) private var focused
        private var subtitle: String {
            let artist = MusicCatalogMatch.artist(item)
            guard showsArtist else { return item.album?.title ?? artist }
            return [artist, item.album?.title ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
        }
        var body: some View {
            HStack(spacing: 24) {
                MusicArtwork(item: item, size: 144)
                    .frame(width: 72, height: 72)
                    .clipShape(.rect(cornerRadius: 12, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Marquee(item.title, active: focused)
                        .font(.system(size: 29, weight: .semibold))
                    HStack(spacing: 8) {
                        if let album = item.album, MusicDiskIndex.shared.albumKeys.contains(MusicCatalog.key(album.title, MusicCatalogMatch.artist(item))) {
                            MusicDiskGlyph()
                        }
                        Marquee(subtitle, active: focused)
                    }
                    .font(.system(size: 23))
                    .foregroundStyle(focused ? Color.black.opacity(0.6) : Color.secondary)
                }
                Spacer(minLength: 0)
                if showsArtist, let duration = item.duration, duration > 0 {
                    Text(musicTime(duration)).font(.system(size: 22).monospacedDigit())
                        .foregroundStyle(focused ? Color.black.opacity(0.55) : Color.secondary)
                }
            }
            .foregroundStyle(focused ? Color.black : Color.primary)
            .padding(.horizontal, 16)
            .frame(height: 88)
            .background(.white.opacity(focused ? 1 : 0), in: .rect(cornerRadius: 18, style: .continuous))
            .padding(.horizontal, -16)
            .scaleEffect(focused ? 1.03 : 1)
            .shadow(color: .black.opacity(focused ? 0.3 : 0), radius: 16, y: 10)
            .animation(.easeOut(duration: 0.16), value: focused)
        }
    }
}

enum MusicLayout {
    /// Top of the right column (album page and Now Playing): the first line
    /// («ALBUM · 2026», «NOW PLAYING») is level with the top of the navigation
    /// pill, so the list and the lyrics get the whole height below it.
    static let contentTop: CGFloat = Theme.Spacing.chrome
    /// The player column (cover + controls) stays where it was: this much
    /// below the content top.
    static let playerTop: CGFloat = 128
}

/// Artist name under the album title: white capsule with dark text on focus,
/// like the other text links, so focus never looks lost.
private struct MusicArtistLinkLabel: View {
    let name: String
    @Environment(\.isFocused) private var focused
    var body: some View {
        Text(name)
            .font(.system(size: 31, weight: .semibold))
            .foregroundStyle(focused ? Color.black : Color.primary)
            .lineLimit(1)
            .padding(.horizontal, focused ? 18 : 0)
            .padding(.vertical, 4)
            .background { Capsule().fill(.white).opacity(focused ? 1 : 0) }
            .animation(.smooth(duration: 0.18), value: focused)
    }
}
