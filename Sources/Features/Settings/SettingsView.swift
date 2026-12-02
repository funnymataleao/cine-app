import SwiftUI
import UIKit

struct SettingsRow: View {
    let title: String
    var icon: String = ""
    var avatar: Int? = nil
    var value: String = ""
    var chevron = false
    var checkmark = false
    var status: ServerStatus? = nil
    var lifted = false
    /// Switched-off item in a list (e.g. a hidden shelf): muted until focused.
    var dimmed = false
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            RowLabel(title: title, icon: icon, avatar: avatar, value: value, chevron: chevron, checkmark: checkmark, status: status, lifted: lifted, dimmed: dimmed)
        }
        .buttonStyle(SettingsRowStyle(lifted: lifted))
        .focusEffectDisabled()
    }
    fileprivate struct RowLabel: View {
        let title: String
        let icon: String
        let avatar: Int?
        let value: String
        let chevron: Bool
        let checkmark: Bool
        let status: ServerStatus?
        let lifted: Bool
        let dimmed: Bool
        var selected: Bool? = nil
        @Environment(\.isFocused) private var environmentFocus
        var focused: Bool { selected ?? environmentFocus }
        var secondary: Color { focused || lifted ? Theme.onAccent : .secondary }
        var body: some View {
            HStack(spacing: 20) {
                if let avatar { Avatar(index: avatar, size: 52) }
                else if !icon.isEmpty {
                    Image(systemName: icon).frame(width: 48)
                }
                Marquee(title, active: focused)
                Spacer(minLength: 16)
                if let status, status != .unconfigured {
                    Circle()
                        .fill(status == .connected ? Color.green : Color.red)
                        .frame(width: 12, height: 12)
                        .accessibilityHidden(true)
                }
                if !value.isEmpty { Marquee(value, active: focused).foregroundStyle(secondary) }
                if checkmark { Image(systemName: "checkmark") }
                if chevron { Image(systemName: "chevron.right").font(.callout).foregroundStyle(secondary) }
            }
            .font(.body)
            .foregroundStyle(focused || lifted ? Theme.onAccent : Color.primary)
            .opacity(dimmed && !focused && !lifted ? 0.45 : 1)
        }
    }
}

struct SettingsRowStyle: ButtonStyle {
    var lifted = false
    func makeBody(configuration: Configuration) -> some View {
        RowBody(configuration: configuration, lifted: lifted)
    }
    private struct RowBody: View {
        let configuration: Configuration
        let lifted: Bool
        @Environment(\.isFocused) private var focused
        var body: some View {
            configuration.label
                .modifier(SettingsRowSurface(focused: focused, lifted: lifted))
        }
    }
}

/// Identical row geometry and focus treatment for actions and editable fields.
struct SettingsRowSurface: ViewModifier {
    let focused: Bool
    var lifted = false
    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 24)
            .frame(height: 76)
            .frame(maxWidth: .infinity)
            .foregroundStyle(focused || lifted ? Theme.onAccent : Color.primary)
            .background {
                if focused || lifted { RoundedRectangle(cornerRadius: 22, style: .continuous).fill(Theme.accent) }
                else { RoundedRectangle(cornerRadius: 22, style: .continuous).fill(.thinMaterial) }
            }
            .scaleEffect(focused ? 1.03 : 1)
            .shadow(color: focused ? .primary.opacity(0.18) : .clear, radius: 12, y: 5)
            .animation(.easeOut(duration: 0.15), value: focused)
    }
}

/// The row uses the shared Settings style. tvOS owns text entry.
struct SettingsEditRow: View {
    let title: String
    let icon: String
    @Binding var text: String
    var prompt = ""
    var secret = false
    var url = false
    var identifier = ""
    var focus: FocusState<String?>.Binding?
    var fieldID = ""
    @FocusState private var localFocus: String?

    var body: some View {
        let focus = focus ?? $localFocus
        let focused = focus.wrappedValue == fieldID
        Group {
            if secret {
                SecureField(title, text: $text)
            } else {
                TextField(title, text: $text)
                    .keyboardType(url ? .URL : .default)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }
        }
        .submitLabel(.done)
        .focused(focus, equals: fieldID)
        .focusEffectDisabled()
        .frame(maxWidth: .infinity)
        .frame(height: 76)
        .opacity(0.02)
        .overlay {
            SettingsRow.RowLabel(title: title, icon: icon, avatar: nil, value: displayValue, chevron: true,
                                 checkmark: false, status: nil, lifted: false, dimmed: false, selected: focused)
                .modifier(SettingsRowSurface(focused: focused))
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .accessibilityIdentifier(identifier)
        .accessibilityValue(displayValue)
    }

    private var displayValue: String {
        if secret { return text.isEmpty ? "" : "••••••••" }
        return text.isEmpty ? prompt : text
    }
}

struct SettingsKeyboardInput {
    let id = UUID()
    let title: String
    let text: String
    var secret = false
    var url = false
    var contentType: UITextContentType? = nil
    var returnKey: UIReturnKeyType = .done
}

/// Starts UIKit's standard tvOS text-entry screen from an ordinary Settings row.
struct SettingsKeyboard: UIViewRepresentable {
    @Binding var input: SettingsKeyboardInput?
    let onSubmit: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> Host {
        let view = Host()
        view.clipsToBounds = true
        view.onWindowReady = { [weak coordinator = context.coordinator, weak view] in
            guard let view else { return }
            coordinator?.present(in: view)
        }
        return view
    }

    func updateUIView(_ view: Host, context: Context) {
        context.coordinator.parent = self
        context.coordinator.present(in: view)
    }

    final class Host: UIView {
        var onWindowReady: (() -> Void)?

        override func point(inside point: CGPoint, with event: UIEvent?) -> Bool { false }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            NotificationCenter.default.removeObserver(self, name: UIWindow.didBecomeKeyNotification, object: nil)
            guard let window else { return }
            NotificationCenter.default.addObserver(
                self, selector: #selector(windowDidBecomeKey), name: UIWindow.didBecomeKeyNotification, object: window
            )
            if window.isKeyWindow { onWindowReady?() }
        }

        @objc private func windowDidBecomeKey() { onWindowReady?() }
    }

    private final class InputField: UITextField {
        override var canBecomeFocused: Bool { false }
    }

    @MainActor
    final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: SettingsKeyboard
        private var field: UITextField?
        private var inputID: UUID?

        init(_ parent: SettingsKeyboard) { self.parent = parent }

        func present(in view: Host) {
            guard view.window?.isKeyWindow == true, inputID != parent.input?.id else { return }
            removeField()
            guard let input = parent.input else { return }
            // The host clips the field out of Settings. UIKit uses the field to present its full-screen keyboard.
            let textField = InputField(frame: CGRect(x: 0, y: 0, width: 480, height: 76))
            textField.borderStyle = .none
            textField.placeholder = input.title
            textField.accessibilityLabel = input.title
            textField.isSecureTextEntry = input.secret
            textField.textContentType = input.contentType
            textField.keyboardType = input.url ? .URL : .default
            textField.autocapitalizationType = .none
            textField.autocorrectionType = .no
            textField.returnKeyType = input.returnKey
            textField.text = input.text
            textField.delegate = self
            view.addSubview(textField)
            field = textField
            inputID = input.id
            DispatchQueue.main.async { [weak self, weak textField] in
                guard let self, let textField, self.field === textField,
                      self.parent.input?.id == input.id else { return }
                guard textField.window?.isKeyWindow == true else {
                    self.removeField()
                    return
                }
                if !textField.becomeFirstResponder() {
                    self.removeField()
                    self.parent.input = nil
                }
            }
        }

        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            finishEditing(textField, committed: true)
            return false
        }

        func textFieldDidEndEditing(_ textField: UITextField, reason: UITextField.DidEndEditingReason) {
            finishEditing(textField, committed: reason == .committed)
        }

        private func finishEditing(_ textField: UITextField, committed: Bool) {
            guard field === textField, inputID == parent.input?.id else { return }
            let value = textField.text ?? ""
            removeField()
            parent.input = nil
            if committed { parent.onSubmit(value) }
        }

        private func removeField() {
            field?.delegate = nil
            field?.resignFirstResponder()
            field?.removeFromSuperview()
            field = nil
            inputID = nil
        }
    }
}

struct SettingsInfoRow: View {
    let title: String
    let icon: String
    var value = ""
    var status: ServerStatus? = nil
    var body: some View {
        HStack(spacing: 20) {
            Image(systemName: icon).frame(width: 48)
            Text(title).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 16)
            if let status, status != .unconfigured {
                Circle().fill(status == .connected ? Color.green : Color.red).frame(width: 12, height: 12)
            }
            if !value.isEmpty { Text(value).lineLimit(1).foregroundStyle(.secondary) }
        }
        .font(.body)
        .modifier(SettingsRowSurface(focused: false))
    }
}

/// Settings column. Its top lines up with the navigation pill/panel (50 pt from the
/// screen edge) and it is narrow enough to keep air next to the open panel.
enum SettingsMetrics {
    static let columnWidth: CGFloat = 990
    /// Same top inset as `NavigationRail`.
    static let top: CGFloat = Theme.Spacing.chrome
}

struct SettingsLayout<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if !title.isEmpty {
                    Text(title)
                        .font(.title2.bold())
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, minHeight: 60, alignment: .center)
                        .padding(.bottom, 24)
                        .accessibilityAddTraits(.isHeader)
                }
                content
            }
            .frame(width: SettingsMetrics.columnWidth)
            .padding(.horizontal, 24)
            .padding(.top, SettingsMetrics.top)
            .padding(.bottom, 60)
            .frame(maxWidth: .infinity)
        }
        .scrollClipDisabled()
        .ignoresSafeArea(edges: .top)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .toolbar(.hidden, for: .navigationBar)
    }
}

struct SettingsSection<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.callout).foregroundStyle(.secondary).padding(.leading, 24)
            content
        }
        .padding(.bottom, 28)
    }
}

struct SettingsView: View {
    @Environment(Kinopub.self) private var kinopub
    let store: ProfileStore
    let language: AppLanguage
    let onSwitch: () -> Void
    let openNavigation: (() -> Void)?
    @Binding var showingLanguage: Bool
    /// Row focused when Settings opens (Home's "Add Source" lands on Sources).
    var startRow: Row = .profile
    /// Page opened right away (Music's «Customize Shelves» lands on Music Shelves).
    var startPath: [Row] = []
    @AppStorage("cine.backgroundTrailers") private var backgroundTrailers = true
    @AppStorage(TorrentPreferences.onlyWatchableKey) private var onlyWatchable = true
    @FocusState private var focused: Row?
    @State private var returnRow: Row = .profile
    @State private var path: [Row] = []
    @State private var localSuggestions: [LocalServiceSuggestion] = []
    @State private var findingLocalServices = false
    @State private var localDiscoveryAttempted = false
    @State private var selectedSuggestion: LocalServiceSuggestion?
    @State private var autoLinked = 0
    @State private var subtitlePreference = SubtitlePreferenceStore.active.load() ?? .off
    @AppStorage(ServerCredentials.revisionKey) private var serverRevision = 0

    enum Row: String, Hashable {
        case profile, switchProfile, language, findServers, youtube, kinopub, torrserver, jellyfin, plex, prowlarr, radarr, sonarr, lidarr, overseerr, jellyseerr, libraryGuide, musicQuality, musicShelves, musicBanner, musicImport, sourceOrder, homeShelves, torrentQuality, torrentLanguage, subtitles, onlyWatchable, sliderContent, topShelfContent, backgroundTrailers, askOnLaunch, about
    }
    private var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "" }
    private var build: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "" }

    var body: some View {
        let _ = serverRevision
        NavigationStack(path: $path) {
            SettingsLayout(title: "") {
                if let profile = store.active {
                    SettingsSection(title: L("Profile")) {
                        row(.profile, title: profile.name, avatar: profile.avatar, chevron: true) { open(.profile) }
                        row(.switchProfile, title: L("Switch Profile"), icon: "person.2", chevron: true, action: onSwitch)
                        row(.language, title: L("Language"), icon: "globe", value: profile.language.displayName, chevron: true) { showingLanguage = true }
                    }
                    SettingsSection(title: L("Sources")) {
                        row(.findServers, title: L("Find Servers"), icon: "magnifyingglass", chevron: true) { open(.findServers) }
                        ForEach(ServerKind.playback) { kind in
                            let credentials = ServerCredentials(kind: kind)
                            let status = kind == .kinopub ? kinopub.settingsStatus : credentials.status
                            let id = Row(rawValue: kind.rawValue)!
                            SettingsRow(title: kind.title, icon: kind.symbol,
                                        value: kind == .kinopub ? kinopub.settingsTitle : status.title,
                                        chevron: true, status: status) { open(id) }
                                .accessibilityIdentifier("settings.row." + id.rawValue)
                                .focused($focused, equals: id)
                        }
                        row(.sourceOrder, title: L("Where to Watch First"), icon: "arrow.up.arrow.down", chevron: true) { open(.sourceOrder) }
                    }
                    SettingsSection(title: L("Home")) {
                        row(.homeShelves, title: L("Home Shelves"), icon: "rectangle.grid.1x2", chevron: true) { open(.homeShelves) }
                        row(.sliderContent, title: L("Slider Content"), icon: "rectangle.stack", chevron: true) { open(.sliderContent) }
                        row(.topShelfContent, title: L("Top Shelf Content"), icon: "tv", chevron: true) { open(.topShelfContent) }
                        row(.backgroundTrailers, title: L("Background Trailers"), icon: "play.rectangle", value: L(backgroundTrailers ? "On" : "Off")) { backgroundTrailers.toggle() }
                        row(.onlyWatchable, title: L("Only show what I can watch"), icon: "eye", value: L(onlyWatchable ? "On" : "Off")) { onlyWatchable.toggle() }
                    }
                    SettingsSection(title: L("Music")) {
                        row(.youtube, title: "YouTube Music", icon: "music.note.tv", chevron: true) { open(.youtube) }
                        row(.musicShelves, title: L("Home page"), icon: "rectangle.stack", chevron: true) { open(.musicShelves) }
                        row(.musicImport, title: L("Import Collections"), icon: "square.and.arrow.down", chevron: true) { open(.musicImport) }
                        row(.musicQuality, title: L("Music Release Preferences"), icon: "music.note", chevron: true) { open(.musicQuality) }
                    }
                    SettingsSection(title: L("Torrents")) {
                        serverRow(.prowlarr)
                        if ServerCredentials(kind: .torrserver).status == .connected {
                            row(.torrentQuality, title: L("Release Quality"), icon: "sparkles.tv", value: torrentQualityValue, chevron: true) { open(.torrentQuality) }
                            row(.torrentLanguage, title: L("Release Language"), icon: "waveform", value: torrentLanguageValue(profile.language), chevron: true) { open(.torrentLanguage) }
                        }
                    }
                    SettingsSection(title: L("Library Management")) {
                        ForEach([ServerKind.radarr, .sonarr, .lidarr]) { kind in serverRow(kind) }
                    }
                    SettingsSection(title: L("Optional Integrations")) {
                        ForEach([ServerKind.overseerr, .jellyseerr]) { kind in serverRow(kind) }
                    }
                    SettingsSection(title: L("Playback")) {
                        row(.subtitles, title: L("Subtitles"), icon: "captions.bubble", value: subtitleValue, chevron: true) { open(.subtitles) }
                    }
                }
                SettingsSection(title: L("General")) {
                    row(.askOnLaunch, title: L("Ask for Profile on Launch"), icon: "person.crop.circle.badge.questionmark", value: L(store.askOnLaunch ? "On" : "Off")) { store.askOnLaunch.toggle() }
                    row(.libraryGuide, title: L("Setup Guide"), icon: "book.closed", chevron: true) { open(.libraryGuide) }
                }
                SettingsSection(title: L("About")) {
                    row(.about, title: L("About"), icon: "info.circle", value: "\(version) (\(build))", chevron: true) { open(.about) }
                }
            }
            .defaultFocus($focused, returnRow)
            .onExitCommand(perform: path.isEmpty ? openNavigation : nil)
            .onChange(of: showingLanguage) { _, visible in if !visible { restore(.language) } }
            .onChange(of: path) { _, value in
                if value.isEmpty { restore(returnRow) }
            }
            .onAppear {
                returnRow = startRow
                subtitlePreference = SubtitlePreferenceStore.active.load() ?? .off
                restore(startRow)
                if !startPath.isEmpty { path = startPath }
                #if DEBUG
                if let row = ProcessInfo.processInfo.environment["CINE_DEBUG_SETTINGS_FOCUS"].flatMap(Row.init(rawValue:)) {
                    returnRow = row
                    restore(row)
                }
                if let raw = ProcessInfo.processInfo.environment["CINE_DEBUG_SETTINGS_PATH"] {
                    path = raw.split(separator: "/").compactMap { Row(rawValue: String($0)) }
                }
                #endif
            }
            .onChange(of: store.active?.id) { _, _ in
                subtitlePreference = SubtitlePreferenceStore.active.load() ?? .off
            }
            .task {
                // Prowlarr/Overseerr already know the user's Radarr and Sonarr: connect them too.
                guard !ProcessInfo.processInfo.arguments.contains("-UITestFixtures"),
                      [ServerKind.radarr, .sonarr, .lidarr].contains(where: { ServerCredentials(kind: $0).status != .connected }) else { return }
                var linked: [ServerKind] = []
                for source in [ServerKind.prowlarr, .overseerr, .jellyseerr] {
                    let c = ServerCredentials(kind: source)
                    guard c.status == .connected, !c.token.isEmpty else { continue }
                    linked += await LibraryAutoConnect.connect(from: source, address: c.address, apiKey: c.token)
                }
                if !linked.isEmpty { autoLinked += 1 }
            }
            .task {
                guard !localDiscoveryAttempted,
                      !ProcessInfo.processInfo.arguments.contains("-UITestFixtures"),
                      !ServerKind.allCases.contains(where: { ServerCredentials(kind: $0).hasConfirmedConnection }) else { return }
                await findLocalServices()
            }
            .navigationDestination(for: Row.self) { destination in
                switch destination {
                case .profile:
                    if let profile = store.active {
                        ProfileEditorView(profile: profile, onSave: { name, avatar, language in
                            guard store.update(profile, name: name, avatar: avatar, language: language) else { return false }
                            path.removeLast()
                            return true
                        }, onCancel: { path.removeLast() })
                    }
                case .youtube:
                    if let profile = store.active {
                        YouTubeSettingsView(profileID: profile.id)
                            .onExitCommand { if !path.isEmpty { path.removeLast() } }
                    }
                case .kinopub:
                    KinopubSettingsView()
                        .onExitCommand { if !path.isEmpty { path.removeLast() } }
                case .findServers:
                    SettingsLayout(title: L("Find Servers")) {
                        if findingLocalServices { ProgressView().frame(maxWidth: .infinity).padding(36) }
                        else {
                            if localSuggestions.isEmpty {
                                Text(L("No advertised servers found")).foregroundStyle(.secondary).padding(24)
                            }
                            ForEach(localSuggestions) { found in
                                SettingsRow(title: found.kind.title + " · " + found.label, icon: found.kind.symbol, value: found.address, chevron: true) {
                                    selectedSuggestion = found
                                    if let id = Row(rawValue: found.kind.rawValue) { path.append(id) }
                                }
                                .accessibilityIdentifier("settings.discovery." + found.kind.rawValue)
                            }
                        }
                        SettingsRow(title: L("Refresh"), icon: "arrow.clockwise") {
                            Task { await findLocalServices() }
                        }
                    }
                    .task { if !localDiscoveryAttempted { await findLocalServices() } }
                    .onExitCommand { if !path.isEmpty { path.removeLast() } }
                case .torrserver, .jellyfin, .plex, .prowlarr, .radarr, .sonarr, .lidarr, .overseerr, .jellyseerr:
                    if let kind = ServerKind(rawValue: destination.rawValue) {
                        ServerSettingsView(kind: kind, suggestedAddress: selectedSuggestion?.kind == kind ? selectedSuggestion?.address : nil)
                            .onExitCommand { if !path.isEmpty { path.removeLast() } }
                    }
                case .libraryGuide:
                    LibrarySetupGuide {
                        if !path.isEmpty { path.removeLast() }
                    }
                case .musicShelves:
                    if let profile = store.active {
                        MusicShelfSettings(profileID: profile.id)
                            .onExitCommand { if !path.isEmpty { path.removeLast() } }
                    }
                case .musicBanner:
                    if let profile = store.active {
                        MusicBannerSettings(profileID: profile.id)
                            .onExitCommand { if !path.isEmpty { path.removeLast() } }
                    }
                case .musicImport:
                    if let profile = store.active {
                        MusicImportSettings(profileID: profile.id, language: language)
                            .onExitCommand { if !path.isEmpty { path.removeLast() } }
                    }
                case .musicQuality:
                    MusicReleaseSettings()
                        .onExitCommand { if !path.isEmpty { path.removeLast() } }
                case .sourceOrder:
                    if let profile = store.active { SourceOrderSettings(profile: profile, store: store) }
                case .homeShelves:
                    if let profile = store.active { HomeShelfSettings(profileID: profile.id) }
                case .sliderContent:
                    if let profile = store.active { SliderContentSettings(profileID: profile.id) }
                case .topShelfContent:
                    if let profile = store.active { SliderContentSettings(profileID: profile.id, topShelf: true) }
                case .torrentQuality:
                    TorrentQualitySettings()
                case .torrentLanguage:
                    if let profile = store.active { TorrentLanguageSettings(profile: profile.language) }
                case .subtitles:
                    SubtitleSettings(selection: $subtitlePreference)
                        .onExitCommand { if !path.isEmpty { path.removeLast() } }
                case .about:
                    SettingsLayout(title: L("About")) {
                        SettingsInfoRow(title: L("Version"), icon: "info.circle", value: version)
                            .focusable().focusEffectDisabled()
                        SettingsInfoRow(title: L("Build"), icon: "number", value: build)
                        Text(L("Movie data: TMDB. Ratings: MDBList.")).font(.callout).foregroundStyle(.secondary).padding(.horizontal, 24)
                    }
                    .onExitCommand { if !path.isEmpty { path.removeLast() } }
                default: EmptyView()
                }
            }
        }
    }
    @MainActor private func findLocalServices() async {
        guard !findingLocalServices else { return }
        findingLocalServices = true
        localDiscoveryAttempted = true
        defer { findingLocalServices = false }
        if ProcessInfo.processInfo.arguments.contains("-UITestFixtures") {
            localSuggestions = [.init(kind: .torrserver, address: "http://media.local:8090", label: "MatriX.145")]
            return
        }
        localSuggestions = (try? await ServerClient().discoverKnownServices()) ?? []
    }
    private var subtitleValue: String {
        if !subtitlePreference.enabled { return L("Off") }
        if subtitlePreference.language == "profile" { return L("Profile language") }
        return subtitlePreference.preferredLanguage?.nativeName ?? subtitlePreference.name ?? L("On")
    }
    private var torrentQualityValue: String {
        TorrentPreferences.selectableQualities.filter(TorrentPreferences.qualities.contains).map(\.label).joined(separator: ", ")
    }
    private func torrentLanguageValue(_ profile: AppLanguage) -> String {
        let set = TorrentPreferences.languages(for: profile)
        return AppLanguage.allCases.filter(set.contains).map(\.nativeName).joined(separator: ", ")
    }
    private func open(_ row: Row) {
        selectedSuggestion = nil
        returnRow = row
        path.append(row)
    }
    private func restore(_ row: Row) {
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(300))
            guard path.isEmpty, !showingLanguage else { return }
            focused = row
        }
    }
    /// Linked service row; `autoLinked` refreshes statuses after auto-connect.
    private func serverRow(_ kind: ServerKind) -> some View {
        let status = autoLinked >= 0 ? ServerCredentials(kind: kind).status : .unconfigured
        let id = Row(rawValue: kind.rawValue)!
        return SettingsRow(title: kind.title, icon: kind.symbol, value: status.title, chevron: true, status: status) { open(id) }
            .accessibilityIdentifier("settings.row." + id.rawValue)
            .focused($focused, equals: id)
    }
    private func row(_ id: Row, title: String, icon: String = "", avatar: Int? = nil, value: String = "", chevron: Bool = false, action: @escaping () -> Void) -> some View {
        SettingsRow(title: title, icon: icon, avatar: avatar, value: value, chevron: chevron, action: action)
            .accessibilityIdentifier("settings.row." + id.rawValue)
            .focused($focused, equals: id)
    }
}

private struct SubtitleSettings: View {
    @Binding var selection: SubtitlePreference
    var body: some View {
        SettingsLayout(title: L("Subtitles")) {
            SettingsRow(title: L("Off"), icon: "captions.bubble", checkmark: !selection.enabled) {
                choose(.off)
            }
            SettingsRow(title: L("Profile language"), icon: "globe", checkmark: selection.enabled && selection.language == "profile") {
                choose(.automatic)
            }
            ForEach(AppLanguage.allCases, id: \.self) { language in
                SettingsRow(title: language.displayName, checkmark: selection.enabled && selection.preferredLanguage == language) {
                    choose(.preferred(language))
                }
            }
            Text(L("If subtitles in the selected language are unavailable, playback starts without subtitles."))
                .font(.callout).foregroundStyle(.secondary).padding(.horizontal, 24)
        }
        .onAppear { selection = SubtitlePreferenceStore.active.load() ?? .off }
    }

    private func choose(_ preference: SubtitlePreference) {
        SubtitlePreferenceStore.active.save(preference)
        selection = preference
    }
}

private struct TorrentQualitySettings: View {
    @State private var selected: Set<ReleaseInfo.Resolution> = []
    @FocusState private var focus: Int?
    var body: some View {
        SettingsLayout(title: L("Release Quality")) {
            ForEach(TorrentPreferences.selectableQualities, id: \.self) { quality in
                SettingsRow(title: quality.label, icon: "sparkles.tv", checkmark: selected.contains(quality)) {
                    if selected.contains(quality) {
                        guard selected.count > 1 else { return }
                        selected.remove(quality)
                    } else { selected.insert(quality) }
                    TorrentPreferences.qualities = selected
                }
                .focused($focus, equals: quality.rawValue)
                .accessibilityAddTraits(selected.contains(quality) ? .isSelected : [])
            }
            Text(L("Only releases in the checked quality are listed, most seeders first."))
                .font(.callout).foregroundStyle(.secondary).padding(.horizontal, 24)
        }
        .defaultFocus($focus, ReleaseInfo.Resolution.uhd2160.rawValue)
        .onAppear { selected = TorrentPreferences.qualities }
    }
}

private struct TorrentLanguageSettings: View {
    let profile: AppLanguage
    @State private var selected: Set<AppLanguage> = []
    @FocusState private var focus: AppLanguage?
    var body: some View {
        SettingsLayout(title: L("Release Language")) {
            ForEach(AppLanguage.allCases, id: \.self) { language in
                SettingsRow(title: language.flag + "  " + language.nativeName, checkmark: selected.contains(language)) {
                    if selected.contains(language) {
                        guard selected.count > 1 else { return }
                        selected.remove(language)
                    } else { selected.insert(language) }
                    TorrentPreferences.setLanguages(selected, for: profile)
                }
                .focused($focus, equals: language)
                .accessibilityAddTraits(selected.contains(language) ? .isSelected : [])
            }
            Text(L("Releases with the checked audio are listed. If there are none, releases with the original audio are shown."))
                .font(.callout).foregroundStyle(.secondary).padding(.horizontal, 24)
        }
        .defaultFocus($focus, profile)
        .onAppear { selected = TorrentPreferences.languages(for: profile) }
    }
}

private struct SliderContentSettings: View {
    let profileID: UUID
    var topShelf = false
    @State private var selected: [HeroSource] = []
    @FocusState private var focus: HeroSource?
    var body: some View {
        SettingsLayout(title: L(topShelf ? "Top Shelf Content" : "Slider Content")) {
            ForEach(topShelf ? TopShelfCatalog.options : HeroSource.allCases, id: \.self) { source in
                SettingsRow(title: source.title, icon: "rectangle.stack", checkmark: selected.contains(source)) {
                    if selected.contains(source) {
                        guard selected.count > 1 else { return }
                        selected.removeAll { $0 == source }
                    } else { selected.append(source) }
                    if topShelf { TopShelfCatalog.updateSelection(selected, profileID: profileID) }
                    else { UserDefaults.standard.set(selected.map(\.rawValue), forKey: HeroSource.key(profileID)) }
                }
                .focused($focus, equals: source)
                .accessibilityIdentifier((topShelf ? "settings.topShelf." : "settings.slider.") + source.rawValue)
                .accessibilityAddTraits(selected.contains(source) ? .isSelected : [])
            }
        }
        .defaultFocus($focus, .trendingWeek)
        .onAppear { selected = topShelf ? TopShelfCatalog.selected(profileID) : HeroSource.selected(profileID) }
    }
}

private struct SourceOrderSettings: View {
    let profile: Profile
    let store: ProfileStore
    @State private var order: [String] = []
    @State private var lifted: String?
    @FocusState private var focus: String?
    var body: some View {
        SettingsLayout(title: L("Where to Watch First")) {
            ForEach(order, id: \.self) { source in
                SettingsRow(title: SourceKind(rawValue: source)?.title ?? source,
                            icon: lifted == source ? "arrow.up.arrow.down" : "line.3.horizontal", lifted: lifted == source) {
                    lifted = lifted == source ? nil : source
                }
                .accessibilityIdentifier("settings.order." + source)
                .focused($focus, equals: source)
                .modifier(LiftedMove(enabled: lifted == source) { direction in
                    guard lifted == source, let index = order.firstIndex(of: source) else { return }
                    let next = index + (direction == .up ? -1 : direction == .down ? 1 : 0)
                    guard order.indices.contains(next), next != index else { return }
                    order.swapAt(index, next)
                    profile.sourceOrder = order
                    if !store.update(profile, name: profile.name, avatar: profile.avatar, language: profile.language) {
                        order = profile.sourceOrder
                    }
                    focus = source
                })
            }
            Text(L("Play starts from the first source that has the title. If it is unavailable, the next one is used. Select a source, move it up or down, then Select again."))
                .font(.callout).foregroundStyle(.secondary).padding(.horizontal, 24).padding(.top, 8)
        }
        .defaultFocus($focus, order.first)
        .onAppear { order = profile.sourceOrder }
        .onChange(of: focus) { _, value in
            guard let lifted, value != lifted else { return }
            focus = lifted
        }
    }
}

struct LiftedMove: ViewModifier {
    let enabled: Bool
    let move: (MoveCommandDirection) -> Void
    @ViewBuilder func body(content: Content) -> some View {
        if enabled { content.onMoveCommand(perform: move) }
        else { content }
    }
}


/// A focusable contents list is essential on tvOS: a ScrollView containing
/// only Text cannot reliably be navigated with the Siri Remote.
private struct LibrarySetupGuide: View {
    private struct Topic: Identifiable {
        let id: String
        let title: String
        let icon: String
        let instructions: String
        let documentation: String
    }

    let onBack: () -> Void
    @State private var selected: Topic?
    @State private var returnID = "overview"
    @FocusState private var focus: String?

    private var topics: [Topic] {
        [Topic(id: "overview", title: L("Library Management"), icon: "book.closed",
               instructions: L("Connect Jellyfin or Plex for playback. For library management, connect Radarr (movies), Sonarr (series) or Lidarr (music). Configure your authorized media sources and a download client on your server first. Choose a writable library folder and quality profile in each manager."),
               documentation: "wiki.servarr.com")] +
        ServerKind.allCases.map { kind in
            Topic(id: kind.rawValue, title: kind.title, icon: kind.symbol,
                  instructions: kind.setupInstructions, documentation: kind.documentation)
        } +
        [Topic(id: "youtube", title: "YouTube Music", icon: "music.note.tv",
               instructions: L("Sign in to your YouTube account using the displayed QR code or device code. This connection enables supported account features, not file downloads."),
               documentation: "support.google.com/youtubemusic")]
    }

    var body: some View {
        Group {
            if let selected {
                SettingsLayout(title: selected.title) {
                    IntegrationGuideCard(title: L("How to connect"), instructions: selected.instructions,
                                         documentation: selected.documentation)
                    SettingsRow(title: L("Back"), icon: "chevron.left", action: back)
                        .focused($focus, equals: "back")
                        .accessibilityIdentifier("settings.guide.back")
                }
                .id(selected.id)
                .defaultFocus($focus, "back")
            } else {
                SettingsLayout(title: L("Setup Guide")) {
                    ForEach(topics) { topic in
                        SettingsRow(title: topic.title, icon: topic.icon, chevron: true) {
                            returnID = topic.id
                            selected = topic
                            focus = "back"
                        }
                        .focused($focus, equals: topic.id)
                        .accessibilityIdentifier("settings.guide." + topic.id)
                    }
                }
                .id("guide.contents")
                .defaultFocus($focus, returnID)
            }
        }
        .onAppear { focus = returnID }
        .onChange(of: selected?.id) { _, value in
            focus = value == nil ? returnID : "back"
        }
        .onExitCommand { back() }
    }

    private func back() {
        if selected != nil {
            selected = nil
            focus = returnID
        } else {
            onBack()
        }
    }
}
