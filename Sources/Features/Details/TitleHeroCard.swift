import SwiftUI
import AVKit

enum DetailsFocus: Hashable { case card, play, versions, trailer, list }
struct TitleHeroCard: View {
    let title: Title
    let details: TitleDetails?
    let metadataUnavailable: Bool
    let language: AppLanguage
    let current: Bool
    let expanded: Bool
    let sourceLandscape: Bool
    let textVisible: Bool
    let flash: Bool
    let hasSource: Bool
    let player: AVPlayer?
    let videoVisible: Bool
    let onVideoReady: () -> Void
    let parallax: CGFloat
    let logoNamespace: Namespace.ID
    let unfolded: Bool
    let actionsEnabled: Bool
    let focus: FocusState<DetailsFocus?>.Binding
    let watch: () -> Void
    let trailerAction: () -> Void
    let versionsAction: () -> Void
    /// "Quality" button only when there is a choice (Kinopub + torrents); otherwise Play alone.
    var showsVersions = true
    var showsPlay = true
    var allowsVersionsLongPress = true
    let verticalAction: (MoveCommandDirection) -> Void
    /// Full-screen trailer in place: no shading, no text, the same video keeps playing.
    var immersive = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(PlaylistStorage.revisionKey) private var playlistRevision = 0
    @State private var showingPlaylists = false
    private var savedToPlaylist: Bool {
        _ = playlistRevision
        return PlaylistStorage.active.contains(title.id)
    }
    private var display: Title { details?.title ?? title }
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .bottomLeading) {
                ZStack {
                    // Fixed image scale across the whole slide. The clipping window
                    // moves independently; the picture counter-translates behind it.
                    RemoteImage(url: title.backdropURL?.tmdbImage(size: "w1280") ?? title.posterURL) { Theme.posterPlaceholder }
                        .frame(width: g.size.width, height: g.size.height)
                        .scaleEffect(reduceMotion ? 1 : 1.08)
                        .offset(x: parallax)
                    if current, let player {
                        InlineHeroVideo(player: player, fullCrop: true, onReady: onVideoReady)
                            .opacity(videoVisible ? 1 : 0)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                    Group {
                        LinearGradient(colors: [Theme.heroLeftShade, .clear], startPoint: .leading, endPoint: .trailing)
                        LinearGradient(colors: [.clear, Theme.heroBottomShade], startPoint: .center, endPoint: .bottom)
                    }
                    .opacity(immersive ? 0 : 1)
                }
                .mask {
                    LinearGradient(stops: [
                        .init(color: .white, location: 0),
                        .init(color: .white, location: unfolded ? 0.30 : 1),
                        .init(color: unfolded ? .clear : .white, location: 1)
                    ], startPoint: .top, endPoint: .bottom)
                }
                if current {
                    // Apple TV app layout: four text levels, each with its own size and
                    // brightness, and real air before the button row.
                    HStack(alignment: .bottom, spacing: 60) {
                        VStack(alignment: .leading, spacing: 0) {
                            logo(display)
                                .frame(width: 720, height: 190, alignment: .bottomLeading)
                                .padding(.bottom, 26)

                            HStack(spacing: 12) {
                                Text(genreLine(display, countries: details?.countries ?? [])).lineLimit(1)
                                if let age = display.certification, !age.isEmpty { MediaBadge.outlined(age) }
                            }
                            .font(Theme.Typography.cardGenre)
                            .foregroundStyle(Theme.cardPrimary)
                            .padding(.bottom, 14)

                            Text(display.overview)
                                .font(Theme.Typography.cardOverview)
                                .foregroundStyle(Theme.cardSecondary)
                                .lineLimit(3)
                                .lineSpacing(3)
                                .frame(width: 780, alignment: .leading)
                                .padding(.bottom, 16)

                            HStack(spacing: 14) {
                                if !infoLine(display).isEmpty {
                                    Text(infoLine(display)).font(Theme.Typography.cardInfo).foregroundStyle(Theme.cardSecondary)
                                }
                                CatalogRatings(title: display, language: language, spacing: 12)
                            }
                            .padding(.bottom, 44)

                            controls
                        }
                        Spacer(minLength: 0)
                        if let details { credits(details).padding(.bottom, 100) }
                    }
                    .padding(.horizontal, 90)
                    .padding(.bottom, 150)
                    .opacity(textVisible && !immersive ? 1 : 0)
                    .offset(y: textVisible && !immersive ? 0 : 12)
                    .allowsHitTesting(textVisible)
                }

            }
            .frame(width: g.size.width, height: g.size.height)
            .clipped()
        }
        .foregroundStyle(Theme.heroText)
        .environment(\.colorScheme, .dark)
        .fullScreenCover(isPresented: $showingPlaylists, onDismiss: { focus.wrappedValue = .list }) {
            PlaylistPicker(title: title)
        }
    }
    /// «Фильм · Боевик · Криминал · США»: kind, two genres, up to two countries.
    private func genreLine(_ t: Title, countries: [String]) -> String {
        ([L(t.kind == .movie ? "Movie" : "TV Show")] + t.genres.prefix(2).map { $0.capitalized(with: language.locale) }
            + [countries.prefix(2).joined(separator: ", ")].filter { !$0.isEmpty })
            .joined(separator: " · ")
    }
    private func infoLine(_ t: Title) -> String {
        var items: [String] = []
        if let year = t.year { items.append(String(year)) }
        if let runtime = t.runtime, runtime > 0 {
            items.append(runtime >= 60 ? L("%ld h %ld min", runtime / 60, runtime % 60) : L("%ld min", runtime))
        } else if let seasons = t.seasons {
            items.append(L(seasons == 1 ? "%ld Season" : "%ld Seasons", seasons))
        }
        return items.joined(separator: " · ")
    }
    /// «В главных ролях» dim, names bright, exactly like the reference.
    private func credits(_ details: TitleDetails) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if !details.cast.isEmpty {
                Text("\(Text(L("Starring")).foregroundStyle(Theme.cardTertiary)) \(details.cast.prefix(3).map(\.name).joined(separator: ", "))")
            }
            if let director = details.crew.first {
                Text("\(Text(L(director.role)).foregroundStyle(Theme.cardTertiary)) \(director.name)")
            }
        }
        .font(Theme.Typography.cardCredits)
        .foregroundStyle(Theme.cardPrimary)
        .lineLimit(2)
        .frame(width: 420, alignment: .leading)
    }
    private func logo(_ title: Title) -> some View {
        let artwork = title.logoMetadataResolved || title.logoURL != nil ? title : self.title
        return TitleLogoArtwork(title: artwork, font: Theme.Typography.logoFallbackHero,
                                imageSize: HeroCarousel.logoSize(aspect: artwork.logoAspect, maxW: 720, maxH: 190))
    }
    /// The card forces white text; a focused (bright) glass button needs dark text and icon.
    private func label(_ value: DetailsFocus) -> Color { focus.wrappedValue == value ? .black : .white }
    private var controls: some View {
        // Same native Liquid Glass buttons as the hero: frosted glass at rest,
        // bright frosted glass with highlight and depth when focused (never flat white).
        HStack(spacing: 22) {
            if showsPlay {
            Button(action: watch) {
                Label(hasSource ? (display.kind == .tv ? L("Play S1 E1") : L("Play")) : L("Add Source"),
                      systemImage: hasSource ? "play.fill" : "link")
                    .font(.callout.weight(.semibold))
                    .padding(.horizontal, 14)
                    .foregroundStyle(label(.play))
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.capsule)
            .focused(focus, equals: .play)
            .accessibilityIdentifier("details.play")
            .onLongPressGesture(minimumDuration: 0.6) { if allowsVersionsLongPress { versionsAction() } }
            } else {
                Label(L("Coming Soon"), systemImage: "calendar")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .accessibilityIdentifier("details.releaseStatus")
            }

            if showsVersions {
            Button(action: versionsAction) {
                Label(L("Quality"), systemImage: "slider.horizontal.3")
                    .font(.callout.weight(.semibold))
                    .padding(.horizontal, 10)
                    .foregroundStyle(label(.versions))
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.capsule)
            .focused(focus, equals: .versions)
            .accessibilityIdentifier("details.versions")
            }

            Button(action: trailerAction) {
                Image(systemName: "play.rectangle").frame(width: 40, height: 40)
                    .foregroundStyle(label(.trailer))
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .focused(focus, equals: .trailer)
            .accessibilityLabel(L("Trailer"))
            .accessibilityIdentifier("details.trailer")
            .accessibilityValue(ProcessInfo.processInfo.arguments.contains("-UITestFixtures") && focus.wrappedValue == .trailer ? "focused" : "")

            Button {
                showingPlaylists = true
            } label: {
                Image(systemName: savedToPlaylist ? "checkmark" : "plus").frame(width: 40, height: 40)
                    .foregroundStyle(label(.list))
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .focused(focus, equals: .list)
            .accessibilityLabel(L("My List"))
            .accessibilityIdentifier("details.list")
            .accessibilityValue(ProcessInfo.processInfo.arguments.contains("-UITestFixtures") && focus.wrappedValue == .list ? "focused" : "")
        }
        .focusSection()
        .onMoveCommand { direction in
            guard actionsEnabled else { return }
            if direction == .up || direction == .down { verticalAction(direction) }
        }
        .fixedSize(horizontal: true, vertical: false)
        .disabled(!actionsEnabled)
        .accessibilityHidden(!actionsEnabled)
    }
}

/// Apple TV app media badges: filled («4K»), outlined («CC», «M/12»).
enum MediaBadge {
    static func outlined(_ text: String) -> some View {
        Text(text)
            .font(Theme.Typography.mediaBadge)
            .foregroundStyle(Theme.cardPrimary)
            .padding(.horizontal, 7).padding(.vertical, 2)
            .overlay { RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Theme.badgeStroke, lineWidth: 1.6) }
    }
    static func filled(_ text: String) -> some View {
        Text(text)
            .font(Theme.Typography.mediaBadge)
            .foregroundStyle(.black)
            .padding(.horizontal, 7).padding(.vertical, 3)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Theme.badgeFill))
    }
}
