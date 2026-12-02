import SwiftUI
import UIKit

final class DetailsFrames {
    // Grid transitions still record global frames; shelves use contentFrames.
    var values: [String: CGRect] = [:]
    var contentFrames: [String: CGRect] = [:]
    var rowOrigins: [String: CGPoint] = [:]
    func frame(for key: String) -> CGRect? {
        guard let content = contentFrames[key], let row = key.split(separator: "|", maxSplits: 1).first,
              let origin = rowOrigins[String(row)] else { return nil }
        return Self.globalFrame(content, offset: horizontalOffsets[String(row)] ?? 0, origin: origin)
    }
    static func globalFrame(_ content: CGRect, offset: CGFloat, origin: CGPoint) -> CGRect {
        content.offsetBy(dx: origin.x - offset, dy: origin.y)
    }
    var scrollers: [String: (String, UnitPoint) -> Void] = [:]
    var horizontalOffsets: [String: CGFloat] = [:]
}
struct DetailsSelection: Identifiable {
    let id = UUID()
    let items: [Title]
    let startIndex: Int
    let sourceFrame: CGRect
    let frames: [String: CGRect]
    let shelf: String?
    var isGrid = false
}

/// Grid transitions operate on a single horizontal row, not all visible items.
enum DetailsGridRow {
    static func indices(selectedIndex: Int, count: Int, columns: Int) -> Range<Int> {
        guard columns > 0, selectedIndex >= 0, selectedIndex < count else { return 0..<0 }
        let start = selectedIndex / columns * columns
        return start..<min(start + columns, count)
    }

    /// Keep a visible row stationary. If it is outside the viewport, move only
    /// far enough to reveal its nearest edge, rather than centering the card.
    static func nearestOffset(current: CGFloat, frame: CGRect, viewport: CGRect) -> CGFloat {
        if frame.minY < viewport.minY { return max(0, current + frame.minY - viewport.minY) }
        if frame.maxY > viewport.maxY { return max(0, current + frame.maxY - viewport.maxY) }
        return max(0, current)
    }
}

struct DetailsWindow: AnimatableModifier {
    var rect: CGRect
    var radius: CGFloat
    let baseSize: CGSize
    var animatableData: AnimatablePair<AnimatablePair<CGFloat, CGFloat>, AnimatablePair<AnimatablePair<CGFloat, CGFloat>, CGFloat>> {
        get { .init(.init(rect.midX, rect.midY), .init(.init(rect.width, rect.height), radius)) }
        set {
            let w = max(1, newValue.second.first.first), h = max(1, newValue.second.first.second)
            rect = CGRect(x: newValue.first.first-w/2, y: newValue.first.second-h/2, width: w, height: h)
            radius = newValue.second.second
        }
    }
    func body(content: Content) -> some View {
        // Keep image requests, text layout and focus targets at their final size.
        // Animate a transform and clipping window, never the child layout.
        let scale = max(rect.width / max(1, baseSize.width), rect.height / max(1, baseSize.height))
        return content.frame(width: baseSize.width, height: baseSize.height)
            .scaleEffect(scale)
            .frame(width: rect.width, height: rect.height)
            .clipShape(RoundedRectangle(cornerRadius: max(0, radius)))
            .position(x: rect.midX, y: rect.midY)
    }
}
struct DetailsLogoMotion: ViewModifier {
    let namespace: Namespace.ID
    let enabled: Bool
    @ViewBuilder func body(content: Content) -> some View {
        if enabled { content.matchedGeometryEffect(id: "details.logo", in: namespace) }
        else { content }
    }
}

/// Shared curves: no overshoot, no independent timers for transition completion.
enum DetailsMotion {
    static func row(_ reduced: Bool) -> Animation {
        reduced ? .easeInOut(duration: 0.22) : .timingCurve(0.25, 0.0, 0.20, 1, duration: 0.50)
    }
    static func swipe(_ reduced: Bool) -> Animation {
        reduced ? .easeInOut(duration: 0.22) : .timingCurve(0.22, 0.0, 0.18, 1, duration: 0.60)
    }
    static func page(_ reduced: Bool) -> Animation {
        reduced ? .easeInOut(duration: 0.22) : .timingCurve(0.24, 0.0, 0.20, 1, duration: 0.62)
    }
}

/// A replica of the actual shelf artwork, not a crop of the expanded card.
/// It is rendered in its native aspect and only shares the moving clipping rect.
struct DetailsSourceArtwork: View {
    let title: Title
    let size: CGSize
    let rank: Int?
    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            RemoteImage(url: size.width > size.height ? title.backdropURL?.tmdbImage(size: "w780") : title.posterURL) { Theme.posterPlaceholder }
            if size.width > size.height {
                LinearGradient(colors: [.clear, Theme.heroBottomShade], startPoint: .center, endPoint: .bottom)
                HStack(alignment: .bottom, spacing: 12) {
                    if let rank {
                        Text(String(rank)).font(Theme.Typography.rank).shadow(color: .black.opacity(0.6), radius: 6)
                    }
                    Spacer(minLength: 0)
                    TitleLogoArtwork(title: title, font: Theme.Typography.logoFallbackCard,
                                     alignment: .bottomTrailing, imageSize: CGSize(width: rank == nil ? 230 : 276, height: rank == nil ? 60 : 72),
                                     imageVariant: "w300")
                        .frame(width: rank == nil ? 230 : 276, height: rank == nil ? 100 : 112)
                }.padding(20).foregroundStyle(.white)
            }
        }
        .frame(width: max(1, size.width), height: max(1, size.height))
        .clipped()
    }
}
