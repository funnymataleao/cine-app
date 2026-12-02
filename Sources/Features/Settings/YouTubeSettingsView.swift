import SwiftUI
import CoreImage
import CoreImage.CIFilterBuiltins

struct YouTubeSettingsView: View {
    let profileID: UUID
    @State private var connected = false
    @State private var musicPermission = false
    @State private var code: YouTubeDeviceCode?
    @State private var task: Task<Void, Never>?
    @State private var failed = false
    @State private var browserSnapshot: BrowserMusicSnapshot?
    @State private var checking = true

    var body: some View {
        SettingsLayout(title: "YouTube Music") {
            IntegrationGuideCard(title: L("How to connect"), instructions: L("Sign in to your YouTube account using the displayed QR code or device code. This connection enables supported account features, not file downloads."), documentation: "support.google.com/youtubemusic")
            if checking {
                ProgressView().frame(maxWidth: .infinity)
            } else if let code {
                VStack(spacing: 20) {
                    if let image = qrImage(code.verification_url) {
                        Image(uiImage: image).resizable().interpolation(.none)
                            .frame(width: 200, height: 200).padding(22)
                            .background(.white, in: .rect(cornerRadius: 12))
                    }
                    Text(code.user_code).font(.largeTitle.monospaced().bold()).tracking(6)
                    Text(code.verification_url.absoluteString).font(.title3)
                    Text(L("Open this address on your phone or computer and enter the code"))
                        .foregroundStyle(.secondary).multilineTextAlignment(.center)
                }.frame(maxWidth: .infinity).padding(20)
                SettingsRow(title: L("Cancel"), icon: "xmark", action: cancel)
            } else if task != nil {
                ProgressView(L("Requesting code…")).frame(maxWidth: .infinity)
                SettingsRow(title: L("Cancel"), icon: "xmark", action: cancel)
            } else {
                if failed {
                    Text(L("YouTube sign-in failed")).foregroundStyle(.secondary).padding(24)
                }
                if connected && musicPermission {
                    SettingsInfoRow(title: L("Connected"), icon: "checkmark.circle", status: .connected)
                    Text(L("YouTube Music expanded permission info"))
                        .foregroundStyle(.secondary).padding(24)
                    if let saved = MusicAccountSnapshot.read(profileID: profileID,
                        revision: UserDefaults.standard.integer(forKey: YouTubeAccount.revisionKey(profileID))), saved.partial {
                        Text(L("Music library access limitation"))
                            .font(Theme.Typography.detailItemMeta).foregroundStyle(.secondary).padding(24)
                    }
                    SettingsRow(title: L("Sign Out"), icon: "rectangle.portrait.and.arrow.forward") {
                        Task {
                            await YouTubeAccount.shared.signOut(profileID)
                            connected = false
                            musicPermission = false
                        }
                    }
                } else if YouTubeAccount.configured {
                    Text(L("YouTube Music upgrade info"))
                        .foregroundStyle(.secondary).padding(24)
                    SettingsRow(title: L("Sign In"), icon: "qrcode") { start(musicAccess: true) }
                        .accessibilityIdentifier("youtube.signin")
                    if connected {
                        SettingsRow(title: L("Sign Out"), icon: "rectangle.portrait.and.arrow.forward") {
                            Task {
                                await YouTubeAccount.shared.signOut(profileID)
                                connected = false
                                musicPermission = false
                            }
                        }
                    }
                } else {
                    Text(L("YouTube OAuth not configured")).foregroundStyle(.secondary).padding(24)
                }
                if let saved = browserSnapshot {
                    Text(L("Music browser last sync") + ": " + saved.importedAt.formatted(date: .abbreviated, time: .shortened))
                        .font(Theme.Typography.detailItemMeta).foregroundStyle(.secondary).padding(20)
                    SettingsRow(title: L("Disconnect browser library"), icon: "rectangle.portrait.and.arrow.forward") {
                        BrowserMusicSnapshot.clear(profileID)
                        browserSnapshot = nil
                    }
                }
            }
        }
        .task {
            browserSnapshot = BrowserMusicSnapshot.read(profileID)
            connected = await YouTubeAccount.shared.connected(profileID)
            musicPermission = await YouTubeAccount.shared.hasMusicPermission(profileID)
            checking = false
        }
        .onDisappear { cancel() }
    }

    private func start(musicAccess: Bool) {
        cancel()
        failed = false
        task = Task {
            do {
                let request = try await YouTubeAccount.shared.requestCode(musicAccess: musicAccess)
                try Task.checkCancellation()
                code = request
                try await YouTubeAccount.shared.authorize(request, profile: profileID, musicAccess: musicAccess)
                try Task.checkCancellation()
                connected = true
                musicPermission = await YouTubeAccount.shared.hasMusicPermission(profileID)
            } catch {
                if !Task.isCancelled { failed = true }
            }
            if !Task.isCancelled { code = nil; task = nil }
        }
    }
    private func cancel() { task?.cancel(); task = nil; code = nil }
    private func qrImage(_ url: URL) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(url.absoluteString.utf8)
        guard let output = filter.outputImage,
              let image = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: image)
    }
}
