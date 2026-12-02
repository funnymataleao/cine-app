import SwiftUI

struct PosterCard: View {
    let title: Title
    var focused = false
    /// Permanent top light / bottom shade / rim, on every card.
    var depth = true
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        let _ = CineRenderTrace.log("PosterCard")
        let _ = CineRenderTrace.log("PosterCard")
        Button(action: action) {
            RemoteImage(url: title.posterURL, size: CGSize(width: 260, height: 390)) {
                Rectangle().fill(Theme.posterPlaceholder)
                    .overlay { Image(systemName: "film").foregroundStyle(.secondary) }
            }
            .frame(width: 260, height: 390)
            .clipShape(.rect(cornerRadius: 16, style: .continuous))
            .modifier(OptionalDepth(enabled: depth))
            .contentShape(.hoverEffect, .rect(cornerRadius: 16, style: .continuous))
            .hoverEffect(.highlight, isEnabled: !MusicPerfOptions.off("hover"))
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(title.name)
        .accessibilityIdentifier("poster." + title.id)
    }
}

private struct OptionalDepth: ViewModifier {
    let enabled: Bool
    @ViewBuilder func body(content: Content) -> some View {
        if enabled { content.cardDepth(cornerRadius: 16) } else { content }
    }
}
