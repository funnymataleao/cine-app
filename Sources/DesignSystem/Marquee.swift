import SwiftUI
import UIKit

/// One line of text that scrolls like on Apple TV when it does not fit.
/// It takes exactly the space a truncated `Text` would take; while `active`
/// (usually: focused) and overflowing, the line waits, scrolls one full loop
/// and waits again. Inactive or fitting text is a plain one-line `Text`.
struct Marquee<Content: View>: View {
    var active: Bool = true
    var speed: CGFloat = 70
    var gap: CGFloat = 80
    var pause: Double = 1.6
    @ViewBuilder var content: Content

    @State private var natural: CGFloat = 0
    @State private var box: CGFloat = 0
    @State private var start = Date()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var overflowing: Bool { natural > box + 1 && box > 0 }
    private var running: Bool { active && !reduceMotion && overflowing }

    var body: some View {
        content
            .lineLimit(1)
            .opacity(running || overflowing ? 0 : 1)
            .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { box = $0 }
            .background(alignment: .leading) {
                content
                    .lineLimit(1)
                    .fixedSize()
                    .hidden()
                    .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { natural = $0 }
            }
            .overlay(alignment: .leading) {
                // Never «…»: an overflowing line at rest is clipped with a soft fade.
                if overflowing && !running {
                    content
                        .lineLimit(1)
                        .fixedSize()
                        .frame(width: box, alignment: .leading)
                        .mask {
                            HStack(spacing: 0) {
                                Color.black
                                LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                                    .frame(width: 36)
                            }
                        }
                        .accessibilityHidden(true)
                }
            }
            .overlay(alignment: .leading) {
                if running {
                    TimelineView(.animation) { context in
                        let loop = Double((natural + gap) / speed)
                        let elapsed = context.date.timeIntervalSince(start).truncatingRemainder(dividingBy: pause + loop)
                        let offset = elapsed < pause ? 0 : -CGFloat(elapsed - pause) * speed
                        HStack(spacing: gap) {
                            content.lineLimit(1).fixedSize()
                            content.lineLimit(1).fixedSize()
                        }
                        .offset(x: offset)
                        .frame(width: box, alignment: .leading)
                        .mask {
                            HStack(spacing: 0) {
                                LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing)
                                    .frame(width: offset < 0 ? 18 : 0)
                                Color.black
                                LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                                    .frame(width: 24)
                            }
                        }
                    }
                    .frame(width: box, alignment: .leading)
                    .onAppear { start = Date() }
                    .accessibilityHidden(true)
                }
            }
    }
}

extension Marquee where Content == Text {
    init(_ text: String, active: Bool = true) {
        self.init(active: active) { Text(text) }
    }
}

/// A marquee that runs while the enclosing button or focusable view is focused.
struct FocusMarquee: View {
    let text: String
    @Environment(\.isFocused) private var focused

    init(_ text: String) { self.text = text }

    var body: some View { Marquee(text, active: focused) }
}

/// Captions know their width and exact design-system font. No hidden Text or
/// per-card geometry measurement is needed for the nonfocused state.
@MainActor final class MarqueeWidthCache {
    static let shared = MarqueeWidthCache()
    private var widths: [String: CGFloat] = [:]
    var count: Int { widths.count }
    func width(_ text: String, font: UIFont) -> CGFloat {
        let key = "\(font.fontName)|\(font.pointSize)|\(text)"
        if let hit = widths[key] { return hit }
        let value = ceil((text as NSString).size(withAttributes: [.font: font]).width)
        if widths.count >= 4096 { widths.removeAll(keepingCapacity: true) }
        widths[key] = value
        return value
    }
}

struct FixedMarquee: View {
    enum Style {
        case title, subtitle
        var font: UIFont {
            switch self {
            case .title: return .systemFont(ofSize: 25, weight: .semibold)
            case .subtitle: return .systemFont(ofSize: 21, weight: .medium)
            }
        }
    }
    let text: String
    let width: CGFloat
    let style: Style
    let active: Bool
    var alignment: Alignment = .leading
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var start = Date()
    private var line: some View { Text(text).lineLimit(1).fixedSize() }
    var body: some View {
        let natural = MarqueeWidthCache.shared.width(text, font: style.font)
        let overflowing = natural > width + 1
        if overflowing && active && !reduceMotion {
            TimelineView(.animation) { context in
                let speed = 70.0, gap = 80.0
                let elapsed = context.date.timeIntervalSince(start).truncatingRemainder(dividingBy: 1.6 + (natural + gap) / speed)
                let offset = elapsed < 1.6 ? 0 : -CGFloat(elapsed - 1.6) * speed
                HStack(spacing: gap) { line; line }
                    .offset(x: offset)
                    .frame(width: width, alignment: .leading)
                    .mask {
                        HStack(spacing: 0) {
                            LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing)
                                .frame(width: offset < 0 ? 18 : 0)
                            Color.black
                            LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing).frame(width: 24)
                        }
                    }
            }
            .onAppear { start = Date() }
            .accessibilityLabel(text)
        } else if overflowing {
            line.frame(width: width, alignment: .leading)
                .mask {
                    HStack(spacing: 0) {
                        Color.black
                        LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing).frame(width: 36)
                    }
                }
        } else {
            line.frame(width: width, alignment: alignment)
        }
    }
}
