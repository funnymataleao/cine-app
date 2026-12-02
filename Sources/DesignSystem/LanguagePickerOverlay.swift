import SwiftUI

struct LanguagePickerOverlay<Content: View>: View {
    @Binding var selection: AppLanguage
    @Binding var isPresented: Bool
    @ViewBuilder var content: () -> Content

    @FocusState private var focusedLanguage: AppLanguage?

    var body: some View {
        ZStack {
            content()
                .disabled(isPresented)
                .accessibilityHidden(isPresented)
                .blur(radius: isPresented ? 30 : 0)

            if isPresented {
                Color.black.opacity(0.4)
                    .ignoresSafeArea()
                    .overlay { panel }
                    .transition(.opacity)
                    .zIndex(1)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(.easeInOut(duration: 0.25), value: isPresented)
        .environment(\.colorScheme, .dark)
    }

    private var panel: some View {
        VStack(spacing: 12) {
            Text(L("Language"))
                .font(.title2.bold())
                .padding(.bottom, 8)

            VStack(spacing: 4) {
                ForEach(AppLanguage.allCases, id: \.self) { language in
                    Button {
                        selection = language
                        close()
                    } label: {
                        HStack(spacing: 16) {
                            Text(language.flag)
                            Text(language.nativeName)
                                .lineLimit(1)
                            Spacer()
                            if language == selection {
                                Image(systemName: "checkmark")
                            }
                        }
                        .font(.body)
                        .padding(.horizontal, 22)
                        .frame(height: 64)
                        .foregroundStyle(focusedLanguage == language ? Theme.onAccent : Color.white)
                        .background {
                            RoundedRectangle(cornerRadius: 20, style: .continuous)
                                .fill(focusedLanguage == language ? Theme.accent : Color.clear)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(LabelOnlyButtonStyle())
                    .focusEffectDisabled()
                    .focused($focusedLanguage, equals: language)
                    .accessibilityLabel(language.displayName)
                    .accessibilityAddTraits(language == selection ? .isSelected : [])
                }
            }
        }
        .padding(32)
        .frame(width: 700)
        .glassEffect(.regular, in: .rect(cornerRadius: 40, style: .continuous))
        .focusSection()
        .defaultFocus($focusedLanguage, selection, priority: .userInitiated)
        .onAppear { focusedLanguage = selection }
        .onExitCommand { close() }
        .accessibilityAddTraits(.isModal)
    }

    private func close() {
        withAnimation(.easeInOut(duration: 0.25)) {
            isPresented = false
        }
    }
}

struct LabelOnlyButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
    }
}

struct LanguagePickerTrigger: View {
    let language: AppLanguage
    var showsTitle = false

    var body: some View {
        HStack(spacing: 16) {
            if showsTitle {
                Text(L("Language"))
                Spacer()
            }
            Text(language.displayName)
            if !showsTitle { Spacer() }
            Image(systemName: "chevron.down")
        }
        .accessibilityLabel(L("Language"))
        .accessibilityValue(language.displayName)
    }
}
