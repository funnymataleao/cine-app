import SwiftUI

struct SourceBadge: View {
    let source: WatchSource
    var expanded = false

    private var color: Color {
        switch source {
        case .kinopub: Theme.kinopubBadge
        case .jellyfin: Theme.jellyfinBadge
        case .plex: Theme.plexBadge
        }
    }

    var body: some View {
        Text(expanded ? source.name : source.letter)
            .font(Theme.Typography.mediaBadge)
            .foregroundStyle(source == .plex ? Color.black : Color.white)
            .padding(.horizontal, expanded ? 12 : 0)
            .frame(width: expanded ? nil : 32, height: 32)
            .background(color, in: .rect(cornerRadius: expanded ? 16 : 7))
            .accessibilityLabel(source.name)
    }
}
