import SwiftUI

struct TitleDetailsSections: View {
    let details: TitleDetails
    let language: AppLanguage
    let fixtures: Bool
    @ObservedObject var store: TitleDetailsStore
    let openTrailer: (URL?) -> Void
    let openRelated: (Title) -> Void
    let openSources: (SettingsView.Row) -> Void
    let sourceFocus: FocusState<Bool>.Binding
    let episodeAction: () -> Void
    let firstFocus: FocusState<Bool>.Binding
    let backToHeader: () -> Void
    @Environment(Kinopub.self) private var kinopub
    @State private var season = 1
    @FocusState private var seasonFocus: Int?
    @State private var showDescription = false
    private var title: Title { details.title }
    private var hasTrailers: Bool { details.videos.contains { $0.url != nil } }

    var body: some View {
        Group {
            if details.videos.contains(where: { $0.url != nil }) {
                section(L("Trailers"), id: "details.trailers") {
                    horizontal {
                        ForEach(Array(details.videos.filter { $0.url != nil }.enumerated()), id: \.element.id) { index, video in
                            Button { openTrailer(video.url) } label: {
                                VStack(alignment: .leading, spacing: 14) {
                                    artwork(video.thumbnail, fallback: video.thumbnail.flatMap { URL(string: $0.absoluteString.replacingOccurrences(of: "hq720", with: "mqdefault")) })
                                    VStack(alignment: .leading, spacing: 4) {
                                        FocusMarquee(video.name).font(Theme.Typography.detailItemTitle).foregroundStyle(.primary)
                                        Label(L("Trailer"), systemImage: "play.fill").font(Theme.Typography.detailItemMeta).foregroundStyle(.secondary)
                                    }
                                }.frame(width: 480, alignment: .leading)
                            }.buttonStyle(.borderless).accessibilityIdentifier("details.video." + video.id)
                                .modifier(DetailsSourceFocus(focus: firstFocus, enabled: index == 0))
                                .onMoveCommand { direction in
                                    if direction == .up { backToHeader() }
                                    if direction == .down, !details.seasons.isEmpty {
                                        seasonFocus = season
                                    }
                                }
                        }
                    }
                }
            }
            if !details.seasons.isEmpty {
                section(L("Seasons"), id: "details.seasons") {
                    horizontal {
                        ForEach(details.seasons) { item in
                            Button { season = item.number } label: {
                                    Text(L("Season %d", item.number)).font(.callout.weight(.semibold)).padding(.horizontal, 10)
                                }
                                .buttonStyle(.glass)
                                .buttonBorderShape(.capsule)
                                .opacity(season == item.number || seasonFocus == item.number ? 1 : 0.7)
                                .focused($seasonFocus, equals: item.number)
                                .accessibilityIdentifier("details.season.\(item.number)")
                                .modifier(DetailsSourceFocus(focus: firstFocus, enabled: !hasTrailers && item.number == details.seasons.first?.number))
                                .onMoveCommand { if $0 == .up && !hasTrailers { backToHeader() } }
                        }
                    }.onChange(of: seasonFocus) { _, value in if let value { season = value } }
                    horizontal {
                        if store.episodes[title.id + ":\(season)"] == nil {
                            ForEach(0..<3) { _ in
                                VStack(alignment: .leading, spacing: 8) {
                                    RoundedRectangle(cornerRadius: 18, style: .continuous).fill(.thinMaterial).frame(width: 480, height: 270)
                                    RoundedRectangle(cornerRadius: 6, style: .continuous).fill(.thinMaterial).frame(width: 160, height: 28)
                                    RoundedRectangle(cornerRadius: 6, style: .continuous).fill(.thinMaterial).frame(width: 330, height: 34)
                                    RoundedRectangle(cornerRadius: 6, style: .continuous).fill(.thinMaterial).frame(width: 390, height: 58)
                                }.accessibilityHidden(true)
                            }
                        }
                        ForEach(store.episodes[title.id + ":\(season)"] ?? []) { episode in
                            Button(action: episodeAction) {
                                VStack(alignment: .leading, spacing: 14) {
                                    artwork(episode.still ?? (fixtures ? title.backdropURL : nil))
                                    VStack(alignment: .leading, spacing: 5) {
                                        Text(L("Episode %d", episode.number) + (episode.runtime.map { " · " + L("%d min", $0) } ?? ""))
                                            .font(Theme.Typography.detailItemMeta).foregroundStyle(.secondary)
                                        FocusMarquee(episode.name).font(Theme.Typography.detailItemTitle).foregroundStyle(.primary)
                                        Text(episode.overview).font(Theme.Typography.detailItemOverview).foregroundStyle(.secondary).lineLimit(2)
                                    }
                                }.frame(width: 480, alignment: .leading)
                            }.buttonStyle(.borderless).accessibilityIdentifier("details.episode.\(season).\(episode.number)")
                        }
                    }
                    .task(id: season) { await store.season(title, number: season) }
                }
            }
            if !details.related.isEmpty {
                section(L("Related"), id: "details.related") {
                    horizontal {
                        ForEach(details.related) { item in
                            PosterCard(title: item, depth: true) { openRelated(item) }
                                .modifier(DetailsSourceFocus(focus: firstFocus, enabled: !hasTrailers && details.seasons.isEmpty && item.id == details.related.first?.id))
                                .onMoveCommand { if $0 == .up && !hasTrailers && details.seasons.isEmpty { backToHeader() } }
                        }
                    }
                }
            }
            section(L("Where to Watch"), id: "details.sources") {
                horizontal {
                    ForEach(ServerKind.playback) { kind in
                        let status = kind == .kinopub ? kinopub.settingsStatus : ServerCredentials(kind: kind).status
                        Button { if status != .connected, let row = SettingsView.Row(rawValue: kind.rawValue) { openSources(row) } } label: {
                            VStack(alignment: .leading, spacing: 10) {
                                Label(kind.title, systemImage: kind.symbol).font(Theme.Typography.detailItemTitle)
                                HStack(spacing: 8) {
                                    Circle().fill(status == .connected ? Color.green : Color.secondary.opacity(0.6)).frame(width: 10, height: 10)
                                    Text(status == .connected ? L("Connected") : L("Connect")).font(Theme.Typography.detailItemMeta).foregroundStyle(.secondary)
                                }
                            }.frame(width: 300, height: 110, alignment: .leading).padding(.horizontal, 26)
                            .foregroundStyle(Theme.pageText)
                        }.buttonStyle(FrostedPanelStyle(alwaysVisible: true)).focusEffectDisabled()
                            .modifier(DetailsSourceFocus(focus: sourceFocus, enabled: kind == .kinopub))
                            .accessibilityIdentifier("details.source." + kind.rawValue)
                            .onMoveCommand { if $0 == .up && !hasTrailers && details.seasons.isEmpty && details.related.isEmpty { backToHeader() } }
                    }
                }
            }
            if !details.cast.isEmpty || !details.crew.isEmpty {
                section(L("Cast & Crew"), id: "details.cast") {
                    horizontal {
                        ForEach(details.crew + details.cast) { person in
                            Button {} label: {
                                VStack(spacing: 14) {
                                    RemoteImage(url: person.photo) {
                                        ZStack {
                                            Circle().fill(.regularMaterial)
                                            Text(person.name.split(separator: " ").prefix(2).compactMap(\.first).map(String.init).joined())
                                                .font(.title2.weight(.semibold)).foregroundStyle(.secondary)
                                        }
                                    }
                                    .frame(width: 200, height: 200)
                                    .clipShape(Circle())
                                    .cardDepth(Circle())
                                    .modifier(CastLift())
                                    VStack(spacing: 3) {
                                        FocusMarquee(person.name).font(Theme.Typography.detailItemTitle).foregroundStyle(.primary)
                                        FocusMarquee(L(person.role)).font(Theme.Typography.detailItemMeta).foregroundStyle(.secondary)
                                    }
                                }.frame(width: 240)
                            }.buttonStyle(BareFocusStyle()).focusEffectDisabled()
                        }
                    }
                }
            }
            if !title.overview.isEmpty {
                section(L("Description"), id: "details.about") {
                    Button { showDescription = true } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(title.name).font(Theme.Typography.detailAboutTitle).foregroundStyle(Theme.pageText)
                            Text(title.genres.joined(separator: ", ")).font(Theme.Typography.detailFieldLabel).foregroundStyle(Theme.pageLabel)
                            Text(title.overview).font(Theme.Typography.detailItemOverview).foregroundStyle(Theme.pageText)
                                .lineLimit(4).lineSpacing(5).padding(.top, 18)
                                .multilineTextAlignment(.leading)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 30).padding(.horizontal, 34)
                    }
                    .buttonStyle(FrostedPanelStyle(alwaysVisible: true))
                    .focusEffectDisabled()
                }
                // Full-width focus section: down from the far end of the cast row lands here.
                .frame(maxWidth: .infinity, alignment: .leading)
                .focusSection()
            }
            HStack(alignment: .top, spacing: 60) {
                infoPanel { VStack(alignment: .leading, spacing: 26) {
                    Text(L("Information")).font(Theme.Typography.detailColumnTitle).foregroundStyle(Theme.pageText).padding(.bottom, 4)
                    if let year = title.year { field(L("Release"), String(year)) }
                    if let runtime = title.runtime { field(L("Duration"), L("%d min", runtime)) }
                    if let n = title.seasons { field(L("Seasons"), String(n)) }
                    if let n = details.episodesCount { field(L("Episodes"), String(n)) }
                    if let age = title.certification { field(L("Age Rating"), age) }
                    field(L("Country"), details.countries.joined(separator: ", "))
                    field(L("Studio"), (details.studios + details.networks).joined(separator: ", "))
                    field(L("Director"), details.crew.first?.name ?? "")
                    if title.kind == .tv { field(L("Status"), details.status ?? "") }
                } }
                infoPanel { VStack(alignment: .leading, spacing: 26) {
                    Text(L("Languages")).font(Theme.Typography.detailColumnTitle).foregroundStyle(Theme.pageText).padding(.bottom, 4)
                    if let code = details.originalLanguage { field(L("Original Language"), language.locale.localizedString(forLanguageCode: code) ?? code) }
                    field(L("Spoken Languages"), details.spokenLanguages.joined(separator: ", "))
                } }
                infoPanel { VStack(alignment: .leading, spacing: 26) {
                    Text(L("Ratings")).font(Theme.Typography.detailColumnTitle).foregroundStyle(Theme.pageText).padding(.bottom, 4)
                    CatalogRatings(title: title, language: language)
                    if title.voteAverage > 0 { field("TMDB", String(format: "%.1f", title.voteAverage)) }
                    if let n = details.voteCount { field(L("Votes"), String(n)) }
                } }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 50)
            .background {
                Rectangle().fill(.black.opacity(0.28))
                    .padding(.horizontal, -Theme.Spacing.screenH)
                    .padding(.bottom, -200)
            }
            .focusSection()
        }
        .sheet(isPresented: $showDescription) {
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    Text(title.name).font(Theme.Typography.heroTitle)
                    Text(title.overview).font(Theme.Typography.heroOverview)
                }.padding(Theme.Spacing.screenH)
            }
        }
    }
    /// Apple-style info column: a frosted glass panel that lifts when focused,
    /// so the remote can always reach the bottom of the page.
    private func infoPanel<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        Button {} label: {
            content()
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .buttonStyle(FrostedPanelStyle(alwaysVisible: false))
        .focusEffectDisabled()
    }
    private func field(_ key: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if !value.isEmpty {
                Text(key).font(Theme.Typography.detailFieldLabel).foregroundStyle(Theme.pageLabel)
                Text(value).font(Theme.Typography.detailFieldValue).foregroundStyle(Theme.pageText)
                    .multilineTextAlignment(.leading)
            }
        }
    }
    /// 16:9 artwork, always filled and cropped: never letterbox bars.
    private func artwork(_ url: URL?, fallback: URL? = nil) -> some View {
        RemoteImage(url: url) {
            RemoteImage(url: fallback) { Theme.posterPlaceholder }
        }
            .frame(width: 480, height: 270)
            .clipShape(.rect(cornerRadius: 18, style: .continuous))
            .cardDepth(cornerRadius: 18)
            .contentShape(.hoverEffect, .rect(cornerRadius: 18, style: .continuous))
            .hoverEffect(.highlight, isEnabled: !MusicPerfOptions.off("hover"))
    }
    private func section<C: View>(_ name: String, id: String, @ViewBuilder content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(name).font(Theme.Typography.detailSectionTitle).foregroundStyle(Theme.pageSection).accessibilityIdentifier(id)
            content()
        }.id(id)
    }
    private func horizontal<C: View>(@ViewBuilder content: () -> C) -> some View {
        ScrollView(.horizontal) { HStack(alignment: .top, spacing: 40, content: content).padding(.vertical, 30).padding(.horizontal, 4) }
            .scrollIndicators(.hidden).scrollClipDisabled()
            .focusSection()
    }
}

/// Apple TV app panel: translucent frosted glass, never opaque white; text stays
/// white. Focused: a bit lighter, bright top rim, soft shadow, slight lift.
private struct FrostedPanelStyle: ButtonStyle {
    let alwaysVisible: Bool
    func makeBody(configuration: Configuration) -> some View { Panel(label: configuration.label, alwaysVisible: alwaysVisible) }
    private struct Panel: View {
        let label: ButtonStyleConfiguration.Label
        let alwaysVisible: Bool
        @Environment(\.isFocused) private var focused
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        var body: some View {
            let inset: CGFloat = alwaysVisible ? 0 : 26
            label
                .padding(inset)
                .background {
                    FrostedPanelSurface(focused: focused, radius: 30, alwaysVisible: alwaysVisible)
                }
                .padding(-inset)
                .scaleEffect(focused && !reduceMotion ? 1.02 : 1)
                .environment(\.colorScheme, .dark)
                .animation(.easeOut(duration: 0.2), value: focused)
        }
    }
}

/// No system platter at all (the tvOS plain/borderless styles draw a rectangular one).
private struct BareFocusStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.label.contentShape(Circle()) }
}

/// Cast photo: always lit (cardDepth); the focused one grows, with no ring or platter.
private struct CastLift: ViewModifier {
    @Environment(\.isFocused) private var focused
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func body(content: Content) -> some View {
        content
            .scaleEffect(focused && !reduceMotion ? 1.12 : 1)
            .shadow(color: .black.opacity(focused ? 0.4 : 0), radius: 22, y: 16)
            .animation(.easeOut(duration: 0.2), value: focused)
    }
}

private struct DetailsSourceFocus: ViewModifier {
    let focus: FocusState<Bool>.Binding
    let enabled: Bool
    @ViewBuilder func body(content: Content) -> some View {
        if enabled { content.focused(focus) } else { content }
    }
}

private struct DetailsPortraitStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        PortraitLabel(configuration: configuration)
    }
    private struct PortraitLabel: View {
        let configuration: Configuration
        @Environment(\.isFocused) var focused
        @Environment(\.accessibilityReduceMotion) var reduceMotion
        var body: some View {
            configuration.label
                .padding(10)
                .scaleEffect(focused && !reduceMotion ? 1.07 : 1)
                .animation(.easeOut(duration: 0.18), value: focused)
        }
    }
}

struct DetailsMediaFocusStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        MediaLabel(configuration: configuration)
    }
    private struct MediaLabel: View {
        let configuration: Configuration
        @Environment(\.isFocused) private var focused
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        var body: some View {
            configuration.label
                .scaleEffect(focused && !reduceMotion ? 1.055 : 1)
                .animation(.easeOut(duration: 0.16), value: focused)
        }
    }
}
