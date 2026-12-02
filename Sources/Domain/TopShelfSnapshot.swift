import Foundation

struct TopShelfSnapshot: Codable, Equatable {
    struct Item: Codable, Equatable {
        let kind: String
        let tmdbID: Int
        let name: String
        let posterURL: URL
        var id: String { "\(kind):\(tmdbID)" }
        var link: URL? { URL(string: "cine-showcase://title/\(kind)/\(tmdbID)") }
    }
    let title: String
    let items: [Item]
    let configuration: String?

    static let key = "cine.topShelf.snapshot.v1"
    static var group: UserDefaults? {
        guard let identifier = Bundle.main.object(forInfoDictionaryKey: "CineAppGroup") as? String,
              identifier.hasPrefix("group."), !identifier.contains("$("),
              FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: identifier) != nil else { return nil }
        return UserDefaults(suiteName: identifier)
    }

    static func load() -> Self? {
        guard let data = group?.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }

    @discardableResult
    func save() -> Bool {
        guard let defaults = Self.group, let data = try? JSONEncoder().encode(self) else { return false }
        if Self.load() == self { return false }
        defaults.set(data, forKey: Self.key)
        return true
    }
}
