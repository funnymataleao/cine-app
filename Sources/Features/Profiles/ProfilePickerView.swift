import SwiftUI

struct ProfilePickerView: View {
    let store: ProfileStore
    let onSelect: (Profile) -> Void
    var onCancel: (() -> Void)?

    private enum Editor: Identifiable {
        case add, edit(Profile)
        var id: String {
            switch self {
            case .add: "add"
            case .edit(let profile): profile.id.uuidString
            }
        }
        var profile: Profile? {
            if case .edit(let profile) = self { return profile }
            return nil
        }
    }

    @State private var editor: Editor?
    @State private var deleting: Profile?
    @State private var confirmDelete = false

    var body: some View {
        VStack(spacing: 50) {
            Text(L("Who's watching?"))
                .font(.largeTitle.bold())
            GeometryReader { geometry in
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: 50) {
                        ForEach(store.profiles, id: \.id) { profile in
                            VStack(spacing: 18) {
                                Button { onSelect(profile) } label: {
                                    Avatar(index: profile.avatar, size: 200)
                                        .contentShape(.hoverEffect, Circle())
                                }
                                .buttonStyle(.borderless)
                                .accessibilityLabel(profile.name)
                                .contextMenu {
                                    Button(L("Edit")) { editor = .edit(profile) }
                                    Button(L("Delete"), role: .destructive) {
                                        deleting = profile
                                        confirmDelete = true
                                    }
                                }
                                Text(profile.name).font(.title3)
                            }
                        }
                        VStack(spacing: 18) {
                            Button { editor = .add } label: {
                                Circle()
                                    .fill(.thinMaterial)
                                    .frame(width: 200, height: 200)
                                    .overlay { Image(systemName: "plus").font(.largeTitle) }
                                    .contentShape(.hoverEffect, Circle())
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel(L("Add Profile"))
                            Text(L("Add Profile")).font(.title3)
                        }
                    }
                    .padding(35)
                    .frame(minWidth: geometry.size.width)
                }
                .scrollIndicators(.hidden)
            }
            .frame(height: 340)
            if let onCancel, store.active != nil {
                Button(L("Cancel"), action: onCancel)
            }
        }
        .padding(.horizontal, Theme.Spacing.screenH)
        .padding(.vertical, Theme.Spacing.screenV)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .fullScreenCover(item: $editor) { route in
            ProfileEditorView(profile: route.profile, onSave: { name, avatar, language in
                if let profile = route.profile {
                    guard store.update(profile, name: name, avatar: avatar, language: language) else { return false }
                } else {
                    guard store.create(name: name, avatar: avatar, language: language) != nil else { return false }
                }
                editor = nil
                return true
            }, onCancel: { editor = nil })
        }
        .confirmationDialog(L("Delete Profile?"), isPresented: $confirmDelete, presenting: deleting) { profile in
            Button(L("Delete"), role: .destructive) { store.delete(profile); deleting = nil }
            Button(L("Cancel"), role: .cancel) { deleting = nil }
        }
    }
}
