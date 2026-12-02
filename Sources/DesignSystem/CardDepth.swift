import SwiftUI
import UIKit

private struct ArtworkShadowKey: Hashable {
    let width: Int
    let height: Int
    let corner: Int
    let blur: Int
    var pad: CGFloat { CGFloat(blur * 3) }
}

/// Shadow bitmaps, one per size/corner/blur. Lookups are synchronous on the main
/// actor, so a focus change never shows a frame without a shadow; a miss renders
/// once (a few ms for a card) and is reused by every card of that size.
@MainActor private final class ArtworkShadowCache {
    static let shared = ArtworkShadowCache()
    private let images: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.totalCostLimit = 48 * 1024 * 1024
        return cache
    }()
    func image(_ key: ArtworkShadowKey) -> UIImage? {
        let identifier = "\(key.width)|\(key.height)|\(key.corner)|\(key.blur)" as NSString
        if let hit = images.object(forKey: identifier) { return hit }
        guard let image = Self.render(key) else { return nil }
        images.setObject(image, forKey: identifier, cost: (image.cgImage?.bytesPerRow ?? 0) * (image.cgImage?.height ?? 0))
        return image
    }
    nonisolated private static func render(_ key: ArtworkShadowKey) -> UIImage? {
        let pad = Int(key.pad)
        let w = key.width + 2 * pad, h = key.height + 2 * pad
        guard w > 0, h > 0, w <= 4096, h <= 4096,
              let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let rect = CGRect(x: pad, y: pad, width: key.width, height: key.height)
        let radius = min(CGFloat(key.corner), min(rect.width, rect.height) / 2)
        let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        context.setFillColor(UIColor.black.cgColor)
        context.setShadow(offset: .zero, blur: CGFloat(key.blur), color: UIColor.black.cgColor)
        context.addPath(path); context.fillPath()
        context.setShadow(offset: .zero, blur: 0, color: nil)
        context.setBlendMode(.clear)
        context.addPath(path); context.fillPath()
        return context.makeImage().map { UIImage(cgImage: $0) }
    }
}

private struct ArtworkShadowTexture: View {
    let size: CGSize
    let corner: CGFloat
    let radius: CGFloat
    let opacity: Double
    let y: CGFloat
    private var key: ArtworkShadowKey {
        ArtworkShadowKey(width: Int(size.width.rounded()), height: Int(size.height.rounded()),
                         corner: Int(min(corner, min(size.width, size.height) / 2).rounded()),
                         blur: Int(radius.rounded()))
    }
    var body: some View {
        let current = key
        ZStack {
            if opacity > 0, current.width > 0, current.height > 0,
               let image = ArtworkShadowCache.shared.image(current) {
                Image(uiImage: image).resizable()
                    .frame(width: size.width + 2 * current.pad, height: size.height + 2 * current.pad)
                    .opacity(opacity)
                    .position(x: size.width / 2, y: size.height / 2 + y)
            }
        }
        .frame(width: size.width, height: size.height)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Artwork shadow: rest is a cached bitmap; the focused shape alone casts a live shadow.
struct CardDepth<S: InsettableShape>: ViewModifier {
    let shape: S
    func body(content: Content) -> some View {
        // The focus read lives in the small background view: reading
        // \.isFocused here re-ran every card's whole content on focus moves.
        content.background { CardDepthShadow(shape: shape) }
    }
}

private struct CardDepthShadow<S: InsettableShape>: View {
    let shape: S
    @Environment(\.isFocused) private var focused
    var body: some View {
        let _ = PerfProbe.count("body.CardDepthShadow")
        let corner = (shape as? RoundedRectangle)?.cornerSize.width ?? .greatestFiniteMagnitude
        ZStack {
            if focused {
                shape.fill(.black)
                    .shadow(color: .black.opacity(0.2), radius: 18, y: 12)
            } else {
                GeometryReader { geometry in
                    ArtworkShadowTexture(size: geometry.size, corner: corner, radius: 8, opacity: 0.14, y: 4)
                }
            }
        }
        .animation(.easeOut(duration: 0.2), value: focused)
    }
}

extension View {
    func cardDepth<S: InsettableShape>(_ shape: S) -> some View { modifier(CardDepth(shape: shape)) }
    func cardDepth(cornerRadius: CGFloat) -> some View {
        modifier(CardDepth(shape: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)))
    }
    func cachedArtworkShadow(corner: CGFloat, opacity: Double, radius: CGFloat, y: CGFloat) -> some View {
        background {
            GeometryReader { geometry in
                ArtworkShadowTexture(size: geometry.size, corner: corner, radius: radius, opacity: opacity, y: y)
            }
        }
    }
}
