import Foundation
import Observation
import SwiftData

@Observable @MainActor
final class ProfileStore {
    private let context: ModelContext
    private let defaults: UserDefaults
    private(set) var profiles: [Profile] = []
    private(set) var active: Profile?
    private(set) var errorMessage: String?
    var askOnLaunch: Bool {
        didSet { defaults.set(askOnLaunch, forKey: "cine.askOnLaunch") }
    }

    init(context: ModelContext, defaults: UserDefaults = .standard) {
        self.context = context
        self.defaults = defaults
        askOnLaunch = defaults.bool(forKey: "cine.askOnLaunch")
        reload()
        if let lastID = defaults.string(forKey: "cine.lastProfileID"),
           let last = profiles.first(where: { $0.id.uuidString == lastID }) {
            active = last
            Localizer.setLanguage(last.language)
        }
    }

    private func reload() {
        do {
            profiles = try context.fetch(FetchDescriptor<Profile>(sortBy: [SortDescriptor(\.createdAt)]))
        } catch { errorMessage = error.localizedDescription }
    }

    @discardableResult
    private func save() -> Bool {
        do {
            try context.save()
            errorMessage = nil
            return true
        } catch {
            context.rollback()
            errorMessage = error.localizedDescription
            return false
        }
    }

    func select(_ profile: Profile) {
        profile.lastUsedAt = .now
        guard save() else { return }
        active = profile
        defaults.set(profile.id.uuidString, forKey: "cine.lastProfileID")
        Localizer.setLanguage(profile.language)
    }

    @discardableResult
    func create(name: String, avatar: Int, language: AppLanguage) -> Profile? {
        let profile = Profile(name: name, avatar: avatar, language: language)
        context.insert(profile)
        guard save() else { return nil }
        reload()
        return profile
    }

    @discardableResult
    func update(_ profile: Profile, name: String, avatar: Int, language: AppLanguage) -> Bool {
        profile.name = name
        profile.avatar = avatar
        profile.language = language
        guard save() else { return false }
        if active?.id == profile.id { Localizer.setLanguage(language) }
        return true
    }

    func delete(_ profile: Profile) {
        let wasActive = active?.id == profile.id
        context.delete(profile)
        guard save() else { return }
        if wasActive {
            active = nil
            defaults.removeObject(forKey: "cine.lastProfileID")
        }
        reload()
    }
}
