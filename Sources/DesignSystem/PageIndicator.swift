import SwiftUI

struct PageIndicator: View {
    let count: Int
    let selected: Int
    let progress: Double
    let reduceMotion: Bool

    var body: some View {
        HStack(spacing: 10) {
            ForEach(0..<count, id: \.self) { i in
                Capsule()
                    .fill(Theme.indicatorInactive)
                    .frame(width: i == selected ? 36 : 10, height: 10)
                    .overlay(alignment: .leading) {
                        if i == selected {
                            Rectangle()
                                .fill(Theme.heroText)
                                .frame(width: reduceMotion ? 36 : 10 + 26 * min(1, max(0, progress)), height: 10)
                        }
                    }
                    .clipShape(Capsule())
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 13)
        .glassEffect(.regular, in: .capsule)
        .animation(reduceMotion ? nil : .smooth(duration: 0.35), value: selected)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L("Item %ld of %ld", selected + 1, count))
        .accessibilityValue(String(selected + 1))
        .accessibilityIdentifier("hero.page")
        .allowsHitTesting(false)
    }
}
