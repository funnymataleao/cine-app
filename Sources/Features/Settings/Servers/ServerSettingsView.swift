import SwiftUI

struct ServerSettingsView: View {
    let kind: ServerKind
    var suggestedAddress: String? = nil
    @State private var address = ""
    @State private var username = ""
    @State private var password = ""
    @State private var token = ""
    @State private var status: ServerStatus = .unconfigured
    @State private var name = ""
    @State private var message = ""
    @State private var checking = false
    @State private var checkingLinked = false
    @State private var linkedResults: [LibraryAutoConnect.Result] = []
    @State private var requiresAuth = false
    @State private var hasSavedConnection = false
    @State private var attemptedDiscovery = false
    @State private var initializedForm = false
    @State private var jellyfinStep: JellyfinCredential = .username
    @State private var jellyfinInput: SettingsKeyboardInput?
    @State private var discovered: [DiscoveredMedia] = []
    private enum JellyfinCredential: String {
        case username, password

        var title: String { L(self == .username ? "User" : "Password") }
        var icon: String { self == .username ? "person" : "lock" }
        var identifier: String { "settings.server." + rawValue }
    }

    private struct DiscoveredMedia: Identifiable {
        let address: String
        let version: String
        var id: String { address }
    }
    @FocusState private var focus: String?
    @State private var arrRoots: [ArrOption] = []
    @State private var arrProfiles: [ArrOption] = []
    @State private var arrRootID: Int?
    @State private var arrProfileID: Int?
    private var currentRoot: ArrOption? { ArrClient.defaultRoot(arrRoots, saved: arrRootID) }
    private var currentProfile: ArrOption? { ArrClient.defaultProfile(arrProfiles, saved: arrProfileID) }
    private var credentials: ServerCredentials { ServerCredentials(kind: kind) }

    var body: some View {
        SettingsLayout(title: kind.title) {
                field("Server Address", text: $address, prompt: kind.placeholder, id: "address", url: true)
                if kind == .torrserver {
                    SettingsRow(title: "HTTP Basic Authentication", icon: "lock.shield", value: L(requiresAuth ? "On" : "Off")) {
                        requiresAuth.toggle()
                        if !requiresAuth { username = ""; password = "" }
                    }
                    .focused($focus, equals: "auth")
                    .accessibilityIdentifier("settings.server.auth")
                }
                if kind == .jellyfin {
                    jellyfinCredentialRow(.username)
                    jellyfinCredentialRow(.password)
                } else if kind == .torrserver && requiresAuth {
                    field("Login", text: $username, prompt: "", id: "username")
                    secure("Password", text: $password, id: "password")
                } else if kind == .plex || kind.isManager {
                    secure(kind.isManager ? "API Key" : "Token", text: $token, id: "token")
                    if kind.isManager {
                        Text(L("Use the Apple TV keyboard on your iPhone to enter the API key."))
                            .font(.callout).foregroundStyle(.secondary).padding(.horizontal, 24)
                    }
                }
                SettingsRow(title: L(kind == .jellyfin ? "Sign In" : hasSavedConnection ? "Check Connection" : "Connect"),
                            icon: "network", value: checking ? L("Checking…") : "") {
                    submitConnection()
                }
                .focused($focus, equals: "check")
                .accessibilityIdentifier("settings.server.connect")
                SettingsInfoRow(title: status.title, icon: "info.circle", value: name, status: status)
                    .accessibilityIdentifier("settings.server.status")
                if !message.isEmpty { Text(message).foregroundStyle(.secondary).padding(.horizontal, 24) }
                if kind == .prowlarr && status == .connected {
                    Text(L("Prowlarr manages search, not video playback. Connect a playback source in Sources."))
                        .font(.callout).foregroundStyle(.secondary)
                        .padding(.horizontal, 24)
                }
                if kind == .prowlarr && status == .connected {
                    SettingsRow(title: L("Connect Linked Services"), icon: "link", value: checkingLinked ? L("Checking…") : "") {
                        guard !checking, !checkingLinked else { return }
                        Task { await checkLinked(address: credentials.address, token: credentials.token) }
                    }
                    .focused($focus, equals: "linked")
                    .accessibilityIdentifier("settings.server.linked")
                    ForEach(linkedResults) { result in
                        VStack(alignment: .leading, spacing: 6) {
                            SettingsInfoRow(title: result.kind.title, icon: result.kind.symbol,
                                            value: L(result.connected ? "Connected" : "Unreachable"),
                                            status: result.connected ? .connected : .unreachable)
                            Text(result.detail).font(.caption).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 24)
                        }
                        .focusable()
                        .focusEffectDisabled()
                        .accessibilityElement(children: .combine)
                    }
                }
                if kind != .kinopub {
                    SettingsRow(title: L("Find Server"), icon: "magnifyingglass", value: checking ? L("Checking…") : "") {
                        guard !checking, !checkingLinked else { return }
                        Task { await discover() }
                    }
                    .focused($focus, equals: "discover")
                }
                ForEach(discovered) { found in
                    SettingsRow(title: L("Use detected server"), icon: "checkmark.circle", value: found.address) {
                        if address != found.address {
                            address = found.address
                            requiresAuth = false
                            username = ""
                            password = ""
                            token = ""
                        }
                        discovered = []
                        if kind == .torrserver { submitConnection() }
                        else { focus = kind == .jellyfin ? "username" : "token" }
                    }
                    .focused($focus, equals: found.id)
                }
                if ([.radarr, .sonarr, .lidarr].contains(kind)) && hasSavedConnection && !arrRoots.isEmpty {
                    SettingsRow(title: L("Download Folder"), icon: "externaldrive", value: currentRoot?.name ?? "") { cycleRoot() }
                        .accessibilityIdentifier("settings.server.root")
                    SettingsRow(title: L("Quality Profile"), icon: "sparkles.tv", value: currentProfile?.name ?? "") { cycleProfile() }
                        .accessibilityIdentifier("settings.server.profile")
                }
                if [.radarr, .sonarr, .lidarr].contains(kind) && hasSavedConnection {
                    if currentRoot?.accessible == false {
                        Text(L("Library folder is inaccessible")).font(.callout).foregroundStyle(.secondary).padding(.horizontal, 24)
                    } else if arrRoots.isEmpty {
                        Text(L("Choose a folder and quality in the service settings")).font(.callout).foregroundStyle(.secondary).padding(.horizontal, 24)
                    }
                }
                IntegrationGuideCard(title: L("How to connect"), instructions: kind.setupInstructions, documentation: kind.documentation)
                if hasSavedConnection {
                    SettingsRow(title: L(kind == .jellyfin ? "Sign Out" : "Remove Server"), icon: "trash") {
                        guard !checking, !checkingLinked else { return }
                        do { try credentials.remove(); load(); message = ""; focus = "address" }
                        catch { message = L("Could not save credentials") }
                    }
                    .focused($focus, equals: "remove")
                    .accessibilityIdentifier("settings.server.remove")
                }
        }
        .defaultFocus($focus, "address")
        .background(alignment: .topLeading) {
            if kind == .jellyfin {
                SettingsKeyboard(input: $jellyfinInput, onSubmit: finishJellyfinInput)
                    .frame(width: 1, height: 1)
            }
        }
        .task { if [.radarr, .sonarr, .lidarr].contains(kind) { await loadArrOptions() } }
        .onChange(of: address) { _, value in
            if value != credentials.address {
                linkedResults = []
                status = .unconfigured
                name = ""
                if kind == .torrserver { requiresAuth = false; username = ""; password = "" }
                if kind.isManager || kind == .plex { token = "" }
            }
        }
        .onAppear {
            guard !initializedForm else { return }
            initializedForm = true
            if !ProcessInfo.processInfo.arguments.contains("-UITestFixtures") {
                do { try credentials.resetUnconfirmedTorrserverAddress() }
                catch { message = L("Could not save credentials") }
            }
            load()
            if let suggestedAddress, suggestedAddress != credentials.address {
                address = suggestedAddress
                username = ""; password = ""; token = ""
                name = ""; status = .unconfigured
                if kind.isManager || kind == .plex { focus = "token" }
                else if kind == .jellyfin { focus = "username" }
            }
        }
        .task {
            guard suggestedAddress == nil, kind != .kinopub, credentials.address.isEmpty, !attemptedDiscovery,
                  !ProcessInfo.processInfo.arguments.contains("-UITestFixtures") else { return }
            attemptedDiscovery = true
            await discover()
        }
    }

    private func jellyfinCredentialRow(_ step: JellyfinCredential) -> some View {
        let value = step == .username ? username : (password.isEmpty ? "" : "••••••••")
        return SettingsRow(title: step.title, icon: step.icon, value: value, chevron: true) {
            beginJellyfinInput(step)
        }
        .disabled(checking)
        .focused($focus, equals: step.rawValue)
        .accessibilityIdentifier(step.identifier)
        .accessibilityValue(value)
    }

    private func beginJellyfinInput(_ step: JellyfinCredential) {
        jellyfinStep = step
        if step == .username {
            jellyfinInput = SettingsKeyboardInput(title: step.title, text: username,
                                                  contentType: .username, returnKey: .next)
        } else {
            jellyfinInput = SettingsKeyboardInput(title: step.title, text: password,
                                                  secret: true, contentType: .password, returnKey: .go)
        }
    }

    private func finishJellyfinInput(_ value: String) {
        switch jellyfinStep {
        case .username:
            username = value
            if value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                focus = "username"
            } else {
                beginJellyfinInput(.password)
            }
        case .password:
            password = value
            submitConnection()
        }
    }

    private func submitConnection() {
        guard !checking, !checkingLinked else { return }
        if kind == .jellyfin {
            if address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                focus = "address"
                return
            }
            if username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                focus = "username"
                return
            }
            focus = "check"
        }
        Task { await check() }
    }

    private func field(_ title: String, text: Binding<String>, prompt: String, id: String, url: Bool = false) -> some View {
        SettingsEditRow(title: L(title), icon: url ? "network" : "person", text: text,
                        prompt: prompt, url: url, identifier: "settings.server." + id,
                        focus: $focus, fieldID: id)
    }
    private func secure(_ title: String, text: Binding<String>, id: String) -> some View {
        SettingsEditRow(title: L(title), icon: id == "token" ? "key" : "lock", text: text,
                        secret: true, identifier: "settings.server." + id,
                        focus: $focus, fieldID: id)
    }
    private func load() {
        discovered = []
        linkedResults = []
        let args = ProcessInfo.processInfo.arguments
        if kind == .torrserver, args.contains("-UITestFixtures"),
           let index = args.firstIndex(of: "-UITestServerAddress"), args.indices.contains(index + 1) {
            address = args[index + 1]
        } else {
            address = credentials.address
        }
        username = credentials.username
        password = credentials.password
        token = credentials.token
        hasSavedConnection = !credentials.address.isEmpty && credentials.hasConfirmedConnection
        requiresAuth = kind == .torrserver && hasSavedConnection && (!username.isEmpty || !password.isEmpty)
        status = hasSavedConnection ? credentials.status : .unconfigured
        name = hasSavedConnection ? credentials.name : ""
    }
    @MainActor private func loadArrOptions() async {
        guard let client = ArrClient.configured(kind) else { return }
        arrRoots = (try? await client.rootFolders()) ?? []
        arrProfiles = (try? await client.qualityProfiles()) ?? []
        arrRootID = client.selectedRootID
        arrProfileID = client.selectedProfileID
    }
    private func cycleRoot() {
        guard let client = ArrClient.configured(kind), !arrRoots.isEmpty else { return }
        let i = arrRoots.firstIndex { $0.id == currentRoot?.id } ?? -1
        let next = arrRoots[(i + 1) % arrRoots.count]
        client.selectedRootID = next.id
        arrRootID = next.id
    }
    private func cycleProfile() {
        guard let client = ArrClient.configured(kind), !arrProfiles.isEmpty else { return }
        let i = arrProfiles.firstIndex { $0.id == currentProfile?.id } ?? -1
        let next = arrProfiles[(i + 1) % arrProfiles.count]
        client.selectedProfileID = next.id
        arrProfileID = next.id
    }
    @MainActor
    private func discover() async {
        guard !checking, !checkingLinked else { return }
        checking = true
        defer { checking = false }
        message = ""
        discovered = []
        let original = address
        do {
            let result: [DiscoveredMedia]
            if kind == .torrserver {
                let (found, version) = try await ServerClient().discoverTorrserver(address: original)
                result = [DiscoveredMedia(address: found, version: version)]
            } else if kind.isManager {
                result = try await ServerClient().discoverKnownServices().filter { $0.kind == kind }
                    .map { DiscoveredMedia(address: $0.address, version: $0.label) }
            } else {
                result = try await ServerClient().discoverAdvertisedMedia(kind, address: original)
                    .map { DiscoveredMedia(address: $0.address, version: $0.version) }
            }
            guard !Task.isCancelled, address == original else { return }
            if kind.isManager, result.count == 1, let found = result.first {
                address = found.address
                username = ""; password = ""; token = ""
                focus = "token"
                message = L("Server found. Enter the API key from its Settings → General.")
            } else {
                discovered = result
                if result.isEmpty { message = L("No server found on the network. Enter the address manually.") }
            }
        } catch {
            guard !Task.isCancelled else { return }
            message = (error as? ServerFailure)?.message ?? L("Server is not responding")
        }
    }
    @MainActor
    private func checkLinked(address: String, token: String) async {
        guard !checkingLinked else { return }
        checkingLinked = true
        defer { checkingLinked = false }
        linkedResults = await LibraryAutoConnect.report(from: kind, address: address, apiKey: token, verifyExisting: true)
    }

    @MainActor
    private func check() async {
        guard !checking, !checkingLinked else { return }
        checking = true
        defer { checking = false }
        message = ""
        let client = ServerClient()
        let currentAddress = address.trimmingCharacters(in: .whitespacesAndNewlines)
        let currentUsername = username
        let currentPassword = password
        let currentToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            switch kind {
            case .torrserver:
                name = try await client.torrserver(address: currentAddress, username: currentUsername, password: currentPassword)
            case .jellyfin:
                let (serverName, auth) = try await client.jellyfin(address: currentAddress, username: currentUsername, password: currentPassword)
                try credentials.saveSecret(auth.accessToken, field: "token")
                try credentials.saveSecret(auth.user.id, field: "userID")
                name = serverName
            case .plex:
                name = try await client.plex(address: currentAddress, token: currentToken)
            case .prowlarr, .radarr, .sonarr, .lidarr, .overseerr, .jellyseerr:
                name = try await client.checkManagementService(kind, address: currentAddress, token: currentToken)
            case .kinopub: return
            }
            try credentials.saveSecret(currentPassword, field: "password")
            if kind == .plex || kind.isManager { try credentials.saveSecret(currentToken, field: "token") }
            credentials.saveAddress(currentAddress, username: currentUsername)
            credentials.confirmConnection()
            hasSavedConnection = true
            credentials.saveStatus(.connected, name: name)
            status = .connected
            if kind == .prowlarr {
                await checkLinked(address: currentAddress, token: currentToken)
            } else if [.overseerr, .jellyseerr].contains(kind) {
                let linked = await LibraryAutoConnect.connect(from: kind, address: currentAddress, apiKey: currentToken)
                if !linked.isEmpty { message = String(format: L("Also connected: %@"), linked.map(\.title).joined(separator: ", ")) }
            }
            if [.radarr, .sonarr, .lidarr].contains(kind) { await loadArrOptions() }
        } catch is CancellationError {
            return
        } catch {
            name = ""
            if kind == .jellyfin, let failure = error as? ServerFailure, case .unauthorized = failure {
                status = .unconfigured
                message = failure.message
            } else if kind == .torrserver, let failure = error as? ServerFailure, case .unauthorized = failure {
                requiresAuth = true
                status = .unconfigured
                message = L("Authentication required")
                focus = "username"
            } else {
                status = .unreachable
                if let failure = error as? ServerFailure {
                    message = failure.message
                } else if error is URLError {
                    message = L("Server is not responding")
                } else {
                    message = L("Invalid server response")
                }
                if hasSavedConnection && currentAddress == credentials.address {
                    credentials.saveStatus(.unreachable)
                }
            }
        }
    }
}

extension ServerKind {
    var setupInstructions: String {
        switch self {
        case .kinopub: L("Sign in, scan the displayed QR code with your phone and follow the on-screen authorization steps.")
        case .torrserver: L("Install TorrServer on your own server. Enter its local address or use Find Server. Enter HTTP Basic credentials only if your server requires them, then check the connection.")
        case .jellyfin: L("Install Jellyfin, create an account and add your media folders in its Dashboard. Enter the local server address, username and password, then sign in.")
        case .plex: L("""
            1. Sign in to Plex Web on a computer and open any movie, episode, or track in your library.
            2. Choose ⋯ → Get Info → View XML.
            3. In the new tab, jump to the end of the address bar (⌘→ on Mac or End on Windows) or find X-Plex-Token= in the address. Copy what follows = up to the next & or the end of the address.
            4. In CINÉ, enter the local Plex address, paste the copied value into Token, and select Connect. Keep the token private.
            """)
        case .prowlarr: L("Prowlarr manages your authorized search sources. Enter its local address and API key from Settings → General. Check the connection. Existing linked library managers may be detected automatically.")
        case .radarr: L("Radarr manages movies. Enter its local address and API key from Settings → General. Choose a library folder and quality profile. Confirm the folder is accessible and a download client is configured on the server.")
        case .sonarr: L("Sonarr manages series. Enter its local address and API key from Settings → General. Choose a library folder and quality profile. Confirm the folder is accessible and a download client is configured on the server.")
        case .lidarr: L("Lidarr manages albums. Enter its local address and API key from Settings → General. Choose a writable music folder and quality profile. A track request refers to its album. Configure audio format and size filters in Music Release Preferences.")
        case .overseerr, .jellyseerr: L("This service manages library requests. Enter its local address and API key, then verify the connection. For manual release selection, connect Radarr or Sonarr directly.")
        }
    }

    var documentation: String {
        switch self {
        case .kinopub: ""
        case .torrserver: "github.com/YouROK/TorrServer"
        case .jellyfin: "jellyfin.org/docs"
        case .plex: "support.plex.tv/articles/204059436-finding-an-authentication-token-x-plex-token/"
        case .prowlarr, .radarr, .sonarr, .lidarr: "wiki.servarr.com/" + rawValue
        case .overseerr: "docs.overseerr.dev"
        case .jellyseerr: "docs.seerr.dev"
        }
    }
}

struct IntegrationGuideCard: View {
    let title: String
    let instructions: String
    let documentation: String
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(title, systemImage: "book.closed").font(.headline)
            Text(instructions).font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if !documentation.isEmpty {
                Text(documentation).font(.caption).foregroundStyle(.secondary)
                    .accessibilityLabel(L("Documentation") + ": " + documentation)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(24)
    }
}
