import SwiftUI
import CoreImage.CIFilterBuiltins

/// Settings › Music › Home page: the order and visibility of every shelf of
/// the Music home — personal and YouTube Music shelves, and CINÉ's own.
/// Select lifts a row (Up/Down move it, Select puts it down); the switch on the
/// right shows or hides it. Moving anything switches to the custom order.
struct MusicShelfSettings: View {
    let profileID: UUID
    @State private var layout = MusicHomeLayout()
    @State private var configs: [MusicShelfConfig] = []
    @State private var lifted: String?
    @State private var addingCustom = false
    @FocusState private var focus: String?

    private var cineRefs: [MusicHomeShelfRef] { MusicHomeLayoutStore.cineRefs(configs) }

    var body: some View {
        let entries = layout.editorEntries(cine: cineRefs)
        SettingsLayout(title: "") {
            Text(L("Shelf order")).font(.callout).foregroundStyle(.secondary).padding(.leading, 24)
            Picker(L("Shelf order"), selection: Binding(get: { layout.mode }, set: { setMode($0, entries: entries) })) {
                Text(L("As in YouTube")).tag(MusicHomeLayout.Mode.youtube)
                Text(L("Custom")).tag(MusicHomeLayout.Mode.custom)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .disabled(lifted != nil)
            .accessibilityIdentifier("settings.musicHome.mode")
            .padding(.bottom, 12)
            SettingsRow(title: L("New shelves from YouTube"), icon: "sparkles",
                        value: L(layout.autoNewShelves ? "On" : "Off")) {
                layout.autoNewShelves.toggle()
                save()
            }
            .disabled(lifted != nil)
            .accessibilityIdentifier("settings.musicHome.autoNew")
            Text(L("New and seasonal YouTube Music shelves appear where YouTube puts them."))
                .font(.callout).foregroundStyle(.secondary).padding(.horizontal, 24).padding(.bottom, 16)
            Text(L("Shelves")).font(.callout).foregroundStyle(.secondary).padding(.leading, 24)
            ForEach(entries, id: \.key) { entry in
                row(entry, entries: entries)
            }
            SettingsRow(title: L("Add Custom Shelf"), icon: "plus", chevron: true) { addingCustom = true }
                .disabled(lifted != nil)
                .accessibilityIdentifier("settings.musicShelves.add")
                .padding(.top, 8)
            SettingsRow(title: L("Restore YouTube order"), icon: "arrow.counterclockwise") {
                lifted = nil
                layout.resetToYouTube()
                save()
            }
            .disabled(lifted != nil)
            .accessibilityIdentifier("settings.musicHome.reset")
            .padding(.top, 12)
        }
        .onAppear(perform: reload)
        .onChange(of: focus) { _, value in
            // While a row is lifted, focus stays on it.
            guard let lifted, value != "move." + lifted else { return }
            focus = "move." + lifted
        }
        .onReceive(NotificationCenter.default.publisher(for: MusicHomeLayoutStore.changed)) { note in
            guard note.object as? UUID == profileID, lifted == nil else { return }
            let saved = MusicHomeLayoutStore.load(profileID, config: configs)
            if saved != layout { layout = saved }
        }
        .sheet(isPresented: $addingCustom) {
            MusicCustomShelfEditor { config in
                MusicShelfStore.save(configs + [config], profileID: profileID)
                configs = MusicShelfStore.load(profileID)
                layout.visibility[MusicHomeLayoutStore.cineKey(config.id)] = true
                save()
            }
        }
    }

    @ViewBuilder private func row(_ entry: MusicHomeEntry, entries: [MusicHomeEntry]) -> some View {
        let key = entry.key
        let isLifted = lifted == key
        HStack(spacing: 12) {
            SettingsRow(title: title(key), icon: isLifted ? "arrow.up.arrow.down" : "line.3.horizontal",
                        value: tag(key) ?? "", lifted: isLifted, dimmed: !entry.visible) {
                lifted = isLifted ? nil : key
                focus = "move." + key
            }
            .focused($focus, equals: "move." + key)
            .modifier(LiftedMove(enabled: isLifted) { direction in move(key, direction) })
            .accessibilityIdentifier("settings.musicHome.shelf." + key)
            .accessibilityAction(named: L("Move")) { lifted = key; focus = "move." + key }
            SettingsRow(title: L(entry.visible ? "On" : "Off"), icon: entry.visible ? "eye" : "eye.slash") {
                layout.setVisible(key, !entry.visible)
                save()
            }
            .frame(width: 230)
            .disabled(lifted != nil)
            .focused($focus, equals: "toggle." + key)
            .accessibilityIdentifier("settings.musicHome.visible." + key)
        }
    }

    private func title(_ key: String) -> String {
        if let known = layout.known[key] {
            return known.title.isEmpty && known.source == .personal ? L("Your playlists") : known.title
        }
        let id = String(key.dropFirst(MusicHomeLayoutStore.cineKey("").count))
        return configs.first { $0.id == id }?.title ?? key
    }

    private func tag(_ key: String) -> String? {
        if key.hasPrefix(MusicHomeLayoutStore.cineKey("")) { return "CINÉ" }
        return layout.known[key]?.source == .personal ? L("PERSONAL") : nil
    }

    private func setMode(_ mode: MusicHomeLayout.Mode, entries: [MusicHomeEntry]) {
        if mode == .custom && layout.order.isEmpty { layout.order = entries.map(\.key) }
        layout.mode = mode
        save()
    }

    private func move(_ key: String, _ direction: MoveCommandDirection) {
        let offset = direction == .up ? -1 : direction == .down ? 1 : 0
        guard offset != 0, lifted == key else { return }
        if layout.move(key, by: offset, in: layout.editorEntries(cine: cineRefs)) { save() }
        focus = "move." + key
    }

    private func reload() {
        configs = MusicShelfStore.load(profileID)
        layout = MusicHomeLayoutStore.load(profileID, config: configs)
    }

    private func save() {
        MusicHomeLayoutStore.save(layout, profileID: profileID)
    }
}

/// Popup like the settings value editor: a query, genre suggestions, and
/// what the shelf should contain.
struct MusicCustomShelfEditor: View {
    let add: (MusicShelfConfig) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var content = MusicShelfContent.mixed
    @FocusState private var focus: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L("Custom Shelf"))
                .font(.title2.bold())
                .padding(.bottom, 8)
            TextField("", text: $query, prompt: Text(L("Genre, artist or mood")))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .focused($focus, equals: "query")
                .accessibilityIdentifier("settings.customShelf.query")
            Text(L("Or choose")).font(.callout).foregroundStyle(.secondary).padding(.leading, 24).padding(.top, 16)
            MusicChipFlow(spacing: 12) {
                ForEach(MusicShelfStore.suggestions, id: \.self) { genre in
                    Button { query = genre } label: {
                        Text(genre)
                            .font(.callout.weight(query == genre ? .bold : .regular))
                            .padding(.horizontal, 28)
                            .frame(height: 64)
                            .background { FrostedPanelSurface(focused: false, radius: 32, alwaysVisible: true) }
                            .clipShape(.capsule)
                            .cardDepth(Capsule())
                            .contentShape(.hoverEffect, .capsule)
                            .hoverEffect(.highlight, isEnabled: !MusicPerfOptions.off("hover"))
                    }
                    .buttonStyle(.borderless)
                    .focused($focus, equals: "chip." + genre)
                    .accessibilityAddTraits(query == genre ? .isSelected : [])
                }
            }
            .padding(.vertical, 8)
            Text(L("What to show")).font(.callout).foregroundStyle(.secondary).padding(.leading, 24).padding(.top, 8)
            Picker(L("What to show"), selection: $content) {
                ForEach(MusicShelfContent.allCases, id: \.self) { type in
                    Text(L(type.rawValue)).tag(type)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            HStack(spacing: 16) {
                SettingsRow(title: L("Cancel"), icon: "xmark") { dismiss() }
                SettingsRow(title: L("Add Shelf"), icon: "plus") {
                    guard let config = MusicShelfStore.custom(query: query, tracksOnly: content == .tracks, content: content) else { focus = "query"; return }
                    add(config)
                    dismiss()
                }
                .accessibilityIdentifier("settings.customShelf.add")
            }
            .padding(.top, 12)
        }
        .frame(width: 720)
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .defaultFocus($focus, "query")
    }
}

private struct MusicShelfOptions: View {
    let shelves: [MusicShelfConfig]
    let toggle: (String) -> Void

    var body: some View {
        let groups = Dictionary(grouping: shelves, by: \.category)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                Text(L("Add from shelf catalog")).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                ForEach(groups.keys.sorted(), id: \.self) { category in
                    Text(category).font(Theme.Typography.detailItemTitle).foregroundStyle(.secondary)
                        .accessibilityAddTraits(.isHeader).padding(.top, 20)
                    ForEach(groups[category] ?? []) { shelf in
                        SettingsRow(title: shelf.title, checkmark: shelf.enabled) { toggle(shelf.id) }
                            .accessibilityAddTraits(shelf.enabled ? .isSelected : [])
                    }
                }
            }
            .padding(60)
        }
        .scrollClipDisabled()
        .frame(width: 960, height: 800)
    }
}

private struct MusicRemoveShelfSheet: View {
    let shelves: [MusicShelfConfig]
    let remove: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L("Remove Custom Shelf")).font(.title2.bold()).padding(.bottom, 8)
            ForEach(shelves) { shelf in
                SettingsRow(title: shelf.title, icon: "trash") {
                    remove(shelf.id)
                    dismiss()
                }
            }
            SettingsRow(title: L("Cancel"), icon: "xmark") { dismiss() }.padding(.top, 12)
        }
        .frame(width: 720)
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Wraps capsules onto as many lines as needed.
struct MusicChipFlow: Layout {
    var spacing: CGFloat = 12

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 720
        var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > width { x = 0; y += line + spacing; line = 0 }
            x += size.width + spacing
            line = max(line, size.height)
        }
        return CGSize(width: width, height: y + line)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, line: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX { x = bounds.minX; y += line + spacing; line = 0 }
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            line = max(line, size.height)
        }
    }
}

// MARK: - Import collections

private enum PhoneImportKind: String, Identifiable {
    case spotify, csv, appleLibrary
    var id: String { rawValue }
    var service: MusicImportSource {
        switch self { case .spotify: .spotify; case .csv: .csv; case .appleLibrary: .appleMusic }
    }
    var title: String {
        switch self { case .spotify: "Spotify"; case .csv: L("Other service (CSV file)"); case .appleLibrary: L("Apple Music Library (file)") }
    }
}

/// Settings › Music › Import Collections.
struct MusicImportSettings: View {
    let profileID: UUID
    let language: AppLanguage
    @State private var session: MusicImportSession
    @State private var phone: PhoneImportKind?
    @State private var removal: MusicCatalog.Source?
    private var catalog: MusicCatalogStore { MusicCatalogStore.shared(profileID) }

    init(profileID: UUID, language: AppLanguage) {
        self.profileID = profileID
        self.language = language
        _session = State(initialValue: MusicImportSession(profileID: profileID))
    }

    var body: some View {
        SettingsLayout(title: L("Import Collections")) {
            SettingsRow(title: "Apple Music", icon: "applelogo", value: appleValue) {
                guard !session.busy else { return }
                session.importAppleMusic(language: language)
            }
            .accessibilityIdentifier("settings.import.apple")
            SettingsRow(title: L("Apple Music Library (file)"), icon: "doc.text", chevron: true) { if !session.busy { phone = .appleLibrary } }
                .accessibilityIdentifier("settings.import.apple.file")
            ForEach(catalog.catalog.sources) { source in
                SettingsRow(title: source.importService.title + " · " + source.name, icon: "trash", value: L("%d tracks", source.tracks.count)) { removal = source }
            }
            SettingsRow(title: "Spotify", icon: "waveform", chevron: true) { if !session.busy { phone = .spotify } }
                .accessibilityIdentifier("settings.import.spotify")
            SettingsRow(title: L("Other service (CSV file)"), icon: "doc.text", chevron: true) { if !session.busy { phone = .csv } }
                .accessibilityIdentifier("settings.import.csv")
            if let status {
                SettingsInfoRow(title: status.title, icon: status.icon, value: status.value)
                    .padding(.top, 8)
                if session.busy {
                    SettingsRow(title: L("Stop"), icon: "xmark") { session.cancel() }
                }
            }
            if !session.history.isEmpty {
                Text(L("Last import")).font(.callout).foregroundStyle(.secondary).padding(.leading, 24).padding(.top, 28)
                ForEach(session.history) { record in
                    SettingsInfoRow(title: record.source.title + " · " + record.name, icon: icon(record.source),
                                    value: L("%d of %d found", record.found, record.total))
                }
            }
            Text(L("Apple Music reads the library of this Apple TV’s Apple ID without searching YouTube."))
                .font(.callout).foregroundStyle(.secondary).padding(.horizontal, 24).padding(.top, 12)
        }
        .confirmationDialog(L("Remove collection"), isPresented: Binding(get: { removal != nil }, set: { if !$0 { removal = nil } })) {
            Button(L("Remove"), role: .destructive) { if let removal { session.removeLibrarySource(removal.id) }; removal = nil }
            Button(L("Cancel"), role: .cancel) { removal = nil }
        }
        .sheet(item: $phone) { kind in
            MusicCollectionImportSheet(kind: kind, sources: catalog.catalog.sources.filter { $0.importService == kind.service }) { upload, target in
                switch upload {
                case .spotify(let link): session.importSpotify(link: link, language: language, target: target)
                case .csv(let text, let name): session.importCSV(text, fileName: name, language: language, service: kind.service, target: target)
                case .spotifyExport(let data, let name): session.importSpotifyExport(data, name: name, language: language, target: target)
                case .library(let payload, let name): session.importLibrary(payload, name: name, target: target)
                }
            }
        }
    }

    private func icon(_ source: MusicImportSource) -> String {
        switch source {
        case .appleMusic: return "applelogo"
        case .spotify: return "waveform"
        case .csv: return "doc.text"
        }
    }

    private var appleValue: String {
        if let source = catalog.catalog.sources.first(where: { $0.id == "apple-tv" }) {
            return L("%d tracks", source.tracks.count) + " · " + L("Update")
        }
        return L("Import")
    }

    private var status: (title: String, icon: String, value: String)? {
        switch session.phase {
        case .idle: return nil
        case .loading(let source): return (L("Reading %@…", source.title), "arrow.down.circle", "")
        case .matching(_, let done, let found, let total):
            return (L("Searching YouTube Music: %d of %d", done, total), "magnifyingglass", L("%d found", found))
        case .finished(_, let found, _): return (L("Collection imported"), "checkmark.circle", L("%d tracks", found))
        case .failed(let message): return (message, "exclamationmark.triangle", "")
        }
    }
}

/// Choose explicitly before the QR receiver starts. Replacing a source
/// never mutates the library until a complete, validated upload is saved.
private struct MusicCollectionImportSheet: View {
    let kind: PhoneImportKind
    let sources: [MusicCatalog.Source]
    let received: (MusicImportReceiver.Upload, MusicCatalog.ImportTarget) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var target: MusicCatalog.ImportTarget?
    @State private var pickingSource = false
    var body: some View {
        if let target {
            MusicPhoneImportSheet(title: kind.title, catalogFile: kind == .appleLibrary) { upload in
                received(upload, target)
            }
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(kind.title).font(.title2.bold()).padding(.bottom, 12)
                    if pickingSource {
                        Text(L("Choose collection to replace")).font(.callout).foregroundStyle(.secondary)
                        ForEach(sources) { source in
                            SettingsRow(title: source.name, icon: "arrow.triangle.2.circlepath", value: L("%d tracks", source.tracks.count)) {
                                target = .replace(source.id)
                            }
                        }
                        SettingsRow(title: L("Back"), icon: "chevron.left") { pickingSource = false }
                    } else {
                        SettingsRow(title: L("Add collection"), icon: "plus", chevron: true) { target = .add }
                            .accessibilityIdentifier("music.import.add")
                        if !sources.isEmpty {
                            SettingsRow(title: L("Replace collection"), icon: "arrow.triangle.2.circlepath", chevron: true) { pickingSource = true }
                                .accessibilityIdentifier("music.import.replace")
                        }
                        Text(L("Adding keeps existing collections. Replacing updates only the selected collection."))
                            .font(.callout).foregroundStyle(.secondary).padding(.horizontal, 24)
                        SettingsRow(title: L("Cancel"), icon: "xmark") { dismiss() }
                    }
                }
                .frame(width: 720).padding(48)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// QR popup: the phone opens a page on this Apple TV and sends a link or file.
private struct MusicPhoneImportSheet: View {
    let title: String
    var catalogFile = false
    let received: (MusicImportReceiver.Upload) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var receiver = MusicImportReceiver()

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text(title).font(.title2.bold())
            if let link = receiver.link, let image = Self.qr(link) {
                Image(uiImage: image).resizable().interpolation(.none)
                    .frame(width: 280, height: 280).padding(20)
                    .background(.white, in: .rect(cornerRadius: 24, style: .continuous))
                    .frame(maxWidth: .infinity)
                Text(link).font(.callout.monospaced()).foregroundStyle(.secondary).frame(maxWidth: .infinity)
            } else if receiver.unavailable {
                Text(L("Music link network unavailable")).foregroundStyle(.secondary)
            } else {
                ProgressView().frame(maxWidth: .infinity, minHeight: 320)
            }
            VStack(alignment: .leading, spacing: 8) {
                Text(L("1. Scan the code with your phone."))
                if catalogFile {
                    Text(L(AppleMusicFile.hint))
                    Text("Library.xml · Library.musicdb · JSON")
                    Text(L("Artwork is loaded in the background."))
                } else {
                Text(L("2. Upload the Spotify data export zip (spotify.com/account/privacy › Account data): all playlists and Liked Songs at once. One playlist link also works."))
                Text(L("Artwork is loaded in the background."))
                }
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            SettingsRow(title: L("Cancel"), icon: "xmark") { dismiss() }
        }
        .frame(width: 720)
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            receiver.onUpload = { upload in
                received(upload)
                dismiss()
            }
            receiver.start(catalogOnly: catalogFile)
        }
        .onDisappear { receiver.stop() }
    }

    private static func qr(_ text: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        guard let output = filter.outputImage,
              let image = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: image)
    }
}

/// Settings › Music › Music Banner: one choice of what the banner shows.
struct MusicBannerSettings: View {
    @MusicProfileValue private var raw: String
    @FocusState private var focus: MusicBannerSource?

    init(profileID: UUID) {
        _raw = MusicProfileValue(MusicBannerSource.key(profileID), fallback: MusicBannerSource.releases.rawValue)
    }

    var body: some View {
        let current = MusicBannerSource(rawValue: raw) ?? .releases
        SettingsLayout(title: L("Music Banner")) {
            ForEach(MusicBannerSource.allCases, id: \.self) { source in
                SettingsRow(title: source.title, icon: source.symbol, checkmark: current == source) { raw = source.rawValue }
                    .focused($focus, equals: source)
                    .accessibilityIdentifier("settings.musicBanner." + source.rawValue)
                    .accessibilityAddTraits(current == source ? .isSelected : [])
            }
            Text(L("The large banner at the top of Music. If the chosen source is empty, the newest albums of your library are shown."))
                .font(.callout).foregroundStyle(.secondary).padding(.horizontal, 24).padding(.top, 8)
        }
        .defaultFocus($focus, current)
    }
}
