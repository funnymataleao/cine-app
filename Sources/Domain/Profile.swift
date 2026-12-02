import Foundation
import SwiftData

enum SourceKind: String {
    case library, kinopub, torrents

    static func defaultOrder(for language: AppLanguage) -> [SourceKind] {
        (language == .ru || language == .uk) ? [.library, .kinopub, .torrents] : [.library, .torrents, .kinopub]
    }

    var title: String {
        switch self {
        case .library: L("Library")
        case .kinopub: L("Kinopub")
        case .torrents: L("Torrents")
        }
    }
}

@Model
final class Profile {
    var id: UUID
    var name: String
    var avatar: Int
    var languageRaw: String
    var sourceOrder: [String]
    var createdAt: Date
    var lastUsedAt: Date

    var language: AppLanguage {
        get { AppLanguage(rawValue: languageRaw) ?? .en }
        set {
            guard language != newValue else { return }
            languageRaw = newValue.rawValue
            sourceOrder = SourceKind.defaultOrder(for: newValue).map(\.rawValue)
        }
    }

    init(name: String, avatar: Int, language: AppLanguage) {
        id = UUID()
        self.name = name
        self.avatar = avatar
        languageRaw = language.rawValue
        sourceOrder = SourceKind.defaultOrder(for: language).map(\.rawValue)
        createdAt = .now
        lastUsedAt = .now
    }
}
