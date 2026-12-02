import SwiftUI

struct TitleFullPage: View {
    let title: Title
    let details: TitleDetails?
    let language: AppLanguage
    let fixtures: Bool
    @ObservedObject var store: TitleDetailsStore
    let hasSource: Bool
    let active: Bool
    let sourceFocus: FocusState<Bool>.Binding
    let openTrailer: (URL?) -> Void
    let related: (Title) -> Void
    let openSources: (SettingsView.Row) -> Void
    let episodeAction: () -> Void
    let firstFocus: FocusState<Bool>.Binding
    let backToHeader: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 60) {
            if let details {
                TitleDetailsSections(details: details, language: language, fixtures: fixtures, store: store,
                    openTrailer: openTrailer, openRelated: related, openSources: openSources,
                    sourceFocus: sourceFocus, episodeAction: episodeAction, firstFocus: firstFocus, backToHeader: backToHeader)
            } else {
                ForEach(0..<4) { _ in
                    RoundedRectangle(cornerRadius: 24, style: .continuous).fill(.thinMaterial).frame(height: 240)
                        .accessibilityHidden(true)
                }
            }
        }
        .padding(.horizontal, Theme.Spacing.screenH)
        .padding(.top, 28)
        .padding(.bottom, 80)
        .disabled(!active)
        .accessibilityHidden(!active)
    }
}
