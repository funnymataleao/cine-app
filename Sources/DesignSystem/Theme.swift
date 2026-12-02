import SwiftUI
import UIKit

enum Theme {
    static let dialogSurface = Color(uiColor: UIColor(white: 0.13, alpha: 1))
    static let detailsDarkVeil = Color.black.opacity(0.4)
    static let detailsLightVeil = Color.white.opacity(0.4)
    static let detailsFlash = Color.white.opacity(0.35)
    static let accent = Color.white
    static let onAccent = Color.black

    static let heroText = Color.white
    /// Card text levels over artwork: primary, secondary, tertiary.
    static let cardPrimary = Color.white
    static let cardSecondary = Color.white.opacity(0.72)
    static let cardTertiary = Color.white.opacity(0.5)
    static let badgeFill = Color.white.opacity(0.78)
    static let badgeStroke = Color.white.opacity(0.7)
    /// Details page text levels (as in the Apple TV app: grey labels, light values).
    static let pageText = Color.white.opacity(0.92)
    static let pageLabel = Color.white.opacity(0.5)
    static let pageSection = Color.white.opacity(0.72)
    static let frostFill = Color.white.opacity(0.16)
    static let heroMeta = Color.white.opacity(0.9)
    static let heroOverview = Color.white.opacity(0.6)
    static let heroLeftShade = Color.black.opacity(0.75)
    static let heroBottomShade = Color.black.opacity(0.85)
    static let imdbYellow = Color(red: 245.0 / 255, green: 197.0 / 255, blue: 24.0 / 255)
    static let kinopubBadge = Color(red: 0.12, green: 0.45, blue: 0.28)
    static let jellyfinBadge = Color(red: 0.37, green: 0.22, blue: 0.65)
    static let plexBadge = Color(red: 0.92, green: 0.66, blue: 0.15)
    static let tmdbTeal = Color(red: 1.0 / 255, green: 180.0 / 255, blue: 228.0 / 255)
    static let metacriticGood = Color.green
    static let metacriticMid = Color.yellow
    static let metacriticLow = Color.red
    static let indicatorInactive = Color.white.opacity(0.45)
    static let lightPage = Color.white
    static let pageBackground = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? .black : .white })
    static let musicAccent = Color.white
    static let musicMoodSurface = Color(white: 0.18)

    static func musicMoodColor(_ argb: UInt32?, id: String) -> Color {
        let palette: [UInt32] = [0x5ee7df, 0xa1c4fd, 0xff4e50, 0xff4ecd, 0xfbc2eb, 0x4e4376,
                                 0x2c5364, 0xf6d365, 0xf58a4b, 0x497e69, 0x7b2ff7, 0xfff1a8]
        let hash = id.utf8.reduce(UInt32(2166136261)) { ($0 ^ UInt32($1)) &* 16777619 }
        let rgb = palette[Int(hash % UInt32(palette.count))]
        return Color(red: Double((rgb >> 16) & 255) / 255,
                     green: Double((rgb >> 8) & 255) / 255,
                     blue: Double(rgb & 255) / 255)
    }

    static let posterPlaceholder = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? .darkGray : .lightGray })

    enum Typography {
        #if DEBUG
        static func perfLegacyMusicPlaceholder(side: CGFloat) -> Font {
            .system(size: side * 0.34, weight: .medium)
        }
        #endif
        static let musicCollectionTitle = Font.system(size: 40, weight: .heavy)
        static let musicPlayerTitle = Font.system(size: 48, weight: .heavy)
        static let lyricsLine = Font.system(size: 56, weight: .heavy)
        static let musicArtistTitle = Font.system(size: 96, weight: .heavy)
        static let musicTrackTitle = Font.system(size: 29, weight: .semibold)
        static let shelfTitle = Font.system(size: 40, weight: .bold)
        static let heroMeta = Font.caption.weight(.medium)
        static let heroRating = Font.caption.weight(.medium).monospacedDigit()
        static let heroOverview = Font.caption
        static let heroTitle = Font.largeTitle.bold()
        static let logoFallbackHero = Font.system(size: 96, weight: .bold)
        static let logoFallbackShelf = Font.system(size: 90, weight: .bold)
        static let logoFallbackCard = Font.system(size: 54, weight: .bold)
        static let badge = Font.caption2.weight(.heavy)
        static let age = Font.caption2.weight(.bold)
        static let score = Font.caption.weight(.bold).monospacedDigit()
        // Details page: Apple TV app hierarchy. Size AND brightness differ per level.
        static let detailSectionTitle = Font.system(size: 30, weight: .semibold)      // «Трейлеры», «Похожие»
        static let detailAboutTitle = Font.system(size: 30, weight: .bold)
        static let detailColumnTitle = Font.system(size: 40, weight: .bold)       // «Информация», «Языки»
        static let detailItemTitle = Font.system(size: 25, weight: .semibold)     // name under a card
        static let detailItemMeta = Font.system(size: 21, weight: .medium)        // role, duration (secondary)
        static let detailItemOverview = Font.system(size: 25, weight: .regular)   // episode / about text
        static let detailFieldLabel = Font.system(size: 23, weight: .medium)      // «Премьера» (secondary)
        static let detailFieldValue = Font.system(size: 25, weight: .regular)    // «2026»
        static let cardGenre = Font.system(size: 27, weight: .semibold)           // «Фильм · Драма»
        static let cardOverview = Font.system(size: 25, weight: .regular)
        static let cardInfo = Font.system(size: 25, weight: .medium).monospacedDigit()
        static let cardCredits = Font.system(size: 23, weight: .medium)
        static let mediaBadge = Font.system(size: 17, weight: .bold)
        static let mediaBadgeSmall = Font.system(size: 11, weight: .heavy)
        static let shelfName = Font.headline
        static let shelfMeta = Font.caption.weight(.medium)
        static let shelfRating = Font.caption.weight(.medium).monospacedDigit()
        static let shelfOverview = Font.caption
        static let rank = Font.system(size: 115, weight: .heavy, design: .rounded)
    }

    enum Size {
        /// Top 10 card, 16:9 (32% larger than the first 420 pt version, per user).
        static let rankedCard = CGSize(width: 554, height: 311.5)
    }

    enum Spacing {
        static let screenH: CGFloat = 80
        static let screenV: CGFloat = 60
        static let shelfHeader: CGFloat = 16
        static let betweenShelves: CGFloat = 110
        /// Room for the previous shelf's cards to peek above the focused one.
        static let focusedShelfTop: CGFloat = 190
        /// Logo + meta + ratings + four-line overview.
        static let shelfInfoHeight: CGFloat = 480
        static let heroControlsBottom: CGFloat = 250
        static let heroPagerBottom: CGFloat = 155
        static let heroShelfOverlap: CGFloat = 135
        static let chrome: CGFloat = 48
        static let searchChromeClearance: CGFloat = 104
        static let searchContentH: CGFloat = 0
    }
}

/// Shared surface used by the film information panels and music controls.
struct FrostedPanelSurface: View {
    let focused: Bool
    var radius: CGFloat = 30
    var alwaysVisible = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        ZStack {
            shape.fill(.ultraThinMaterial)
            shape.fill(Theme.frostFill.opacity(focused ? 1 : 0.45))
            shape.fill(LinearGradient(colors: [.white.opacity(focused ? 0.14 : 0.06), .clear, .black.opacity(0.12)],
                                      startPoint: .top, endPoint: .bottom))
            shape.strokeBorder(LinearGradient(colors: [.white.opacity(focused ? 0.5 : 0.22), .white.opacity(0.04)],
                                              startPoint: .top, endPoint: .bottom), lineWidth: 1.5)
        }
        .shadow(color: .black.opacity(focused ? 0.35 : 0), radius: 24, y: 14)
        .opacity(alwaysVisible || focused ? 1 : 0)
        .environment(\.colorScheme, .dark)
    }
}
