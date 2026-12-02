import SwiftUI

struct ProfileEditorView: View {
    let profile: Profile?
    let onSave: (String, Int, AppLanguage) -> Bool
    var onCancel: (() -> Void)?

    @State private var name: String
    @State private var avatar: Int
    @State private var language: AppLanguage
    @State private var showingLanguage = false
    @FocusState private var languageTriggerFocused: Bool
    private let contentWidth: CGFloat = 560
    @FocusState private var saveFocused: Bool
    @FocusState private var focusedAvatar: Int?

    private var canSave: Bool { !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    init(profile: Profile? = nil, onSave: @escaping (String, Int, AppLanguage) -> Bool, onCancel: (() -> Void)? = nil) {
        self.profile = profile
        self.onSave = onSave
        self.onCancel = onCancel
        _name = State(initialValue: profile?.name ?? "")
        _avatar = State(initialValue: profile?.avatar ?? 0)
        _language = State(initialValue: profile?.language ?? .en)
    }

    var body: some View {
        LanguagePickerOverlay(selection: $language, isPresented: $showingLanguage) {
            editor
        }
        .onChange(of: showingLanguage) { _, visible in
            if !visible {
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(300))
                    languageTriggerFocused = true
                }
            }
        }
    }

    private var editor: some View {
        VStack(spacing: 12) {
            Text(L(profile == nil ? "Add Profile" : "Edit Profile"))
                .font(.largeTitle.bold())

            SettingsEditRow(title: L("Name"), icon: "person", text: $name, identifier: "profile.name")
                .frame(width: contentWidth)

            VStack(spacing: 12) {
                ForEach(0..<4, id: \.self) { row in
                    HStack(spacing: 48) {
                        ForEach((row * 4)..<min((row + 1) * 4, Avatar.count), id: \.self) { index in
                            Button { avatar = index } label: {
                                Avatar(index: index, size: 88)
                                    .overlay { Circle().strokeBorder(.white, lineWidth: avatar == index ? 5 : 0) }
                                    .contentShape(.hoverEffect, Circle())
                            }
                            .buttonStyle(ProfileAvatarStyle(isFocused: focusedAvatar == index))
                            .focusEffectDisabled()
                            .focused($focusedAvatar, equals: index)
                            .accessibilityLabel(L("Avatar %ld", index + 1))
                            .accessibilityAddTraits(avatar == index ? .isSelected : [])
                        }
                    }
                    .frame(width: contentWidth)
                }
            }
            SettingsRow(title: L("Language"), icon: "globe", value: language.displayName, chevron: true) {
                showingLanguage = true
            }
            .frame(width: contentWidth)
            .focused($languageTriggerFocused)
            .accessibilityLabel(L("Language"))
            .accessibilityValue(language.displayName)
            .onMoveCommand { direction in
                switch direction {
                case .down:
                    if canSave { saveFocused = true }
                case .up:
                    focusedAvatar = 12 + max(0, avatar) % 4
                default: break
                }
            }

            HStack(spacing: 12) {
                if let onCancel {
                    SettingsRow(title: L("Cancel"), icon: "xmark", action: onCancel)
                }
                SettingsRow(title: L("Save"), icon: "checkmark") {
                    _ = onSave(name.trimmingCharacters(in: .whitespacesAndNewlines), avatar, language)
                }
                .focused($saveFocused)
                .disabled(!canSave)
            }
            .frame(width: contentWidth)
            .focusSection()
        }
        .padding(.horizontal, Theme.Spacing.screenH)
        .padding(.vertical, Theme.Spacing.screenV)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            if onCancel != nil {
                Rectangle().fill(.regularMaterial).ignoresSafeArea()
            }
        }
    }
}

private struct ProfileAvatarStyle: ButtonStyle {
    let isFocused: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : isFocused ? 1.08 : 1)
            .shadow(color: .black.opacity(isFocused ? 0.35 : 0), radius: 8, y: 4)
            .animation(.easeInOut(duration: 0.15), value: isFocused)
    }
}
