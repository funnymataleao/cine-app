import SwiftUI

struct AgeBadge: View {
    let value: String
    var body: some View {
        Text(value)
            .font(Theme.Typography.age)
            .lineLimit(1).fixedSize()
            .padding(.horizontal, 6)
            .frame(height: 30)
            .overlay { RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(.primary, lineWidth: 1.5) }
    }
}

struct CatalogRatings: View {
    let title: Title
    let language: AppLanguage
    var compact = false
    var spacing: CGFloat = 20

    private func number(_ value: Double) -> String {
        String(format: "%.1f", locale: language.locale, arguments: [value])
    }

    var body: some View {
        HStack(spacing: spacing) {
            let r = title.ratings
            if let imdb = r?.imdb {
                HStack(spacing: 7) {
                    badge("IMDb", color: Theme.imdbYellow, textColor: Theme.onAccent)
                    Text(number(imdb))
                }
            }
            if let tomatoes = r?.tomatoes {
                Text((tomatoes >= 60 ? "🍅 " : "🤢 ") + (Double(tomatoes) / 100).formatted(.percent.locale(language.locale)))
            }
            if let meta = r?.metacritic {
                let score = meta.formatted(.number.locale(language.locale))
                Text(score)
                    .font(Theme.Typography.score)
                    .lineLimit(1).fixedSize()
                    .padding(.horizontal, 6)
                    .frame(minWidth: 40)
                    .frame(height: 32)
                    .foregroundStyle(Theme.onAccent)
                    .background(meta >= 61 ? Theme.metacriticGood : meta >= 40 ? Theme.metacriticMid : Theme.metacriticLow, in: .rect(cornerRadius: 4, style: .continuous))
                    .accessibilityLabel("Metacritic " + score)
            }
            if r?.imdb == nil && r?.tomatoes == nil && r?.metacritic == nil {
                if title.voteAverage > 0 {
                    HStack(spacing: 7) {
                        badge("TMDB", color: Theme.tmdbTeal, textColor: Theme.onAccent)
                        Text(number(title.voteAverage))
                    }
                } else if let release = title.releaseDate, release > .now {
                    // Not out yet: nobody has rated it, so say when it comes out instead.
                    Text(L("Coming soon") + " · " + release.formatted(.dateTime.day().month(.wide).locale(language.locale)))
                }
            }
        }
        .font(compact ? Theme.Typography.shelfRating : Theme.Typography.heroRating)
        .frame(height: 32)
    }

    private func badge(_ name: String, color: Color, textColor: Color) -> some View {
        Text(name).font(Theme.Typography.badge)
            .foregroundStyle(textColor)
            .padding(.horizontal, 8)
            .frame(height: 32)
            .background(color, in: .rect(cornerRadius: 4, style: .continuous))
    }
}
