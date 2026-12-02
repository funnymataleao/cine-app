import SwiftUI
import CoreImage
import CoreImage.CIFilterBuiltins

struct KinopubSettingsView: View {
    @Environment(Kinopub.self) private var service
    @FocusState private var focus: Action?
    @State private var confirming = false
    @AppStorage("cine.kinopub.enabled") private var kinopubEnabled = true
    private enum Action: Hashable { case signIn, cancel, retry, signOut }

    private var primaryAction: Action {
        if service.connected { return .signOut }
        if service.connecting { return .cancel }
        if service.error != nil { return .retry }
        return .signIn
    }
    var body: some View {
        SettingsLayout(title: "Kinopub") {
            IntegrationGuideCard(title: L("How to connect"), instructions: ServerKind.kinopub.setupInstructions, documentation: "")
            if service.connected {
                SettingsInfoRow(title: L("Connected"), icon: "checkmark.circle", status: .connected)
                    .accessibilityIdentifier("kinopub.connected")
                if let account = service.account {
                    SettingsInfoRow(title: L("User"), icon: "person", value: account.username)
                        .accessibilityIdentifier("kinopub.username")
                    SettingsInfoRow(title: L("Subscription"), icon: "calendar",
                                    value: account.active == false || account.days <= 0 ? L("No active subscription") : L("Subscription: %ld days", account.days))
                }
                if let error = service.error {
                    Text(error).font(.callout).foregroundStyle(.secondary).padding(.horizontal, 24)
                    SettingsRow(title: L("Try Again"), icon: "arrow.clockwise") {
                        Task { await service.loadAccount() }
                    }
                    .focused($focus, equals: .retry)
                }
                SettingsRow(title: L("Use Kinopub for Play"), icon: "bolt", value: L(kinopubEnabled ? "On" : "Off")) { kinopubEnabled.toggle() }
                    .accessibilityIdentifier("kinopub.enabled")
                SettingsRow(title: L("Sign Out"), icon: "rectangle.portrait.and.arrow.forward") { confirming = true }
                    .focused($focus, equals: .signOut)
                    .accessibilityIdentifier("kinopub.signout")
            } else if let code = service.deviceCode {
                VStack(spacing: 16) {
                    Text(code.user_code)
                        .font(.largeTitle.monospaced().bold())
                        .tracking(12)
                        .accessibilityIdentifier("kinopub.code")
                    Text(code.verificationURL.absoluteString.replacingOccurrences(of: "https://", with: ""))
                        .font(.title3)
                        .accessibilityIdentifier("kinopub.address")
                    if let image = qrImage(code.verificationURL) {
                        Image(uiImage: image).resizable().interpolation(.none)
                            .frame(width: 180, height: 180)
                            .padding(22)
                            .background(.white, in: .rect(cornerRadius: 12, style: .continuous))
                            .accessibilityLabel(L("QR code"))
                            .accessibilityIdentifier("kinopub.qr")
                    }
                    Text(L("Open this address on your phone or computer and enter the code"))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        let seconds = max(0, Int(ceil(service.expiresAt?.timeIntervalSince(context.date) ?? 0)))
                        Text(String(format: "%02d:%02d", seconds / 60, seconds % 60))
                            .monospacedDigit()
                            .accessibilityIdentifier("kinopub.countdown")
                    }
                }.frame(maxWidth: .infinity)
                cancelRow
            } else if service.connecting {
                ProgressView(L("Requesting code…")).frame(maxWidth: .infinity)
                cancelRow
            } else if let error = service.error {
                Text(error).font(.callout).foregroundStyle(.secondary).padding(.horizontal, 24).accessibilityIdentifier("kinopub.error")
                SettingsRow(title: L(service.failureState == .expired ? "Get New Code" : "Try Again"), icon: "arrow.clockwise", action: service.connect)
                    .focused($focus, equals: .retry)
                    .accessibilityIdentifier("kinopub.retry")
            } else {
                SettingsRow(title: L("Sign In"), icon: "qrcode", action: service.connect)
                    .focused($focus, equals: .signIn)
                    .accessibilityIdentifier("kinopub.signin")
            }
        }
        .defaultFocus($focus, primaryAction)
        .onChange(of: primaryAction) { _, value in focus = value }
        .task { if service.connected { await service.loadAccount() } }
        .task { await service.syncDevice() }
        .onDisappear { if service.connecting { service.cancel() } }
        .confirmationDialog(L("Sign out of Kinopub?"), isPresented: $confirming) {
            Button(L("Sign Out"), role: .destructive, action: service.disconnect)
            Button(L("Cancel"), role: .cancel) {}
        }
    }

    private var cancelRow: some View {
        SettingsRow(title: L("Cancel"), icon: "xmark", action: service.cancel)
            .focused($focus, equals: .cancel)
            .accessibilityIdentifier("kinopub.cancel")
    }
    private func qrImage(_ url: URL) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(url.absoluteString.utf8)
        guard let output = filter.outputImage,
              let image = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: image)
    }
}
