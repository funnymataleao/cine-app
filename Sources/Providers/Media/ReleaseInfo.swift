import Foundation

/// What can be read from a release name: resolution, source, codec, audio language.
/// Pure and deterministic so it is fully unit-tested.
struct ReleaseInfo: Hashable {
    enum Resolution: Int, Comparable {
        case sd = 0, hd720 = 1, hd1080 = 2, uhd2160 = 3
        static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
        var label: String {
            switch self {
            case .sd: "SD"
            case .hd720: "720p"
            case .hd1080: "1080p"
            case .uhd2160: "4K"
            }
        }
    }
    var resolution: Resolution = .sd
    var hdr = false
    var dolbyVision = false
    var hevc = false
    var remux = false
    var source: String?
    var container: String?
    var languages: Set<String> = []
    var dubbed = false
    var camRip = false
    var season: Int?
    var episode: Int?
    var wholeSeason = false

    /// Badge for the audio tracks, e.g. "RUS Dub", "FR MULTI", "ENG".
    var audioLabel: String? {
        let order: [(String, String)] = [("ru", "RUS"), ("uk", "UKR"), ("fr", "FR"), ("es", "ESP"), ("de", "GER"),
                                         ("it", "ITA"), ("pt", "POR"), ("pl", "POL"), ("tr", "TUR"), ("multi", "MULTI")]
        var parts = order.filter { languages.contains($0.0) }.map(\.1)
        if dubbed, !parts.isEmpty { parts[0] += " Dub" }
        if parts.isEmpty, languages.contains("en") { parts.append("ENG") }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    /// Containers AVPlayer opens natively.
    var playerCompatible: Bool? {
        guard let container else { return nil }
        return ["mp4", "m4v", "mov", "ts", "m2ts"].contains(container)
    }

    init(_ name: String) {
        let raw = name
        let s = " " + raw.lowercased()
            .replacingOccurrences(of: "[._\\[\\]()|/,:]", with: " ", options: .regularExpression) + " "
        func has(_ pattern: String) -> Bool { s.range(of: pattern, options: .regularExpression) != nil }

        if has("2160p|\\b4k\\b|\\buhd\\b") { resolution = .uhd2160 }
        else if has("1080[pi]") { resolution = .hd1080 }
        else if has("720p") { resolution = .hd720 }
        hdr = has("\\bhdr(10)?\\+?\\b|\\bhdr\\b")
        dolbyVision = has("\\bdv\\b|dolby ?vision|\\bdovi\\b")
        hevc = has("hevc|x265|h ?265")
        remux = has("remux")
        if remux { source = "Remux" }
        else if has("blu-?ray|bdrip|brrip|\\bbd\\b") { source = "BluRay" }
        else if has("web-?dl|webdl") { source = "WEB-DL" }
        else if has("webrip|web-?rip") { source = "WEBRip" }
        else if has("hdtv|\\btvrip\\b") { source = "HDTV" }
        else if has("dvdrip|\\bdvd\\b") { source = "DVD" }
        camRip = has("\\bcam(rip)?\\b|\\bts(rip)?\\b(?! ?\\d)|telesync|\\btc\\b|telecine|экранка|\\bhdcam\\b|\\bcamrip\\b")
        if has("\\bmkv\\b") { container = "mkv" }
        else if has("\\bmp4\\b") { container = "mp4" }
        else if has("\\bavi\\b") { container = "avi" }
        else if remux || source == "BluRay" && resolution >= .hd1080 { container = "mkv" }

        let ukMarker = has("\\bukr\\b|\\bua\\b|україн|украин|[іїєґ]")
        let strongRu = has("\\brus\\b|\\bru\\b|русск|\\bрус\\b")
        let weakRu = has("дубляж|\\bmvo\\b|\\bdvo\\b|\\bavo\\b|лицензия|многоголос|двухголос|одноголос|\\bр\\b|[а-яё]{3,}")
        if strongRu || (!ukMarker && weakRu) { languages.insert("ru") }
        if ukMarker { languages.insert("uk") }
        if has("\\bfrench\\b|truefrench|\\bvff\\b|\\bvfq\\b|\\bvfi\\b|\\bvf2?\\b|\\bfr\\b|\\bfre\\b|vostfr") { languages.insert("fr") }
        if has("\\bspa(nish)?\\b|español|espanol|castellano|\\blatino\\b|\\besp\\b|\\bcast\\b") { languages.insert("es") }
        if has("\\bgerman\\b|\\bger\\b|deutsch") { languages.insert("de") }
        if has("\\bita\\b|italian|italiano") { languages.insert("it") }
        if has("\\bpor\\b|portugu|\\bpt-?br\\b|\\bptbr\\b|dublado|\\bpt\\b") { languages.insert("pt") }
        if has("\\bpol\\b|polish|\\bpl\\b|lektor|dubbing pl") { languages.insert("pl") }
        if has("\\btur\\b|turkish|türkçe|turkce|\\btr\\b") { languages.insert("tr") }
        if has("\\bmulti\\b|\\bdual\\b") { languages.insert("multi") }
        let localized = languages.subtracting(["multi"])
        if has("\\beng\\b|\\ben\\b|english|original") || localized.isEmpty { languages.insert("en") }
        if has("vostfr") { languages.remove("fr"); languages.insert("en") }
        dubbed = has("дубляж|\\bdub\\b|\\bd\\b|лицензия|dublado|dubbing|\\bvff\\b|\\btruefrench\\b")

        if let m = raw.range(of: "[Ss](\\d{1,2})[ ._-]?[Ee](\\d{1,3})", options: .regularExpression) {
            let digits = raw[m].split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
            if digits.count >= 2 { season = digits[0]; episode = digits[1] }
        } else if let m = s.range(of: "\\bs(\\d{1,2})\\b|сезон *(\\d{1,2})|(\\d{1,2}) *сезон|saison *(\\d{1,2})|season *(\\d{1,2})", options: .regularExpression) {
            season = s[m].split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }.first
            wholeSeason = true
        }
    }

    /// Year mentioned in a release name, if any.
    static func years(in name: String) -> [Int] {
        let regex = try? NSRegularExpression(pattern: "(?<!\\d)(19[2-9]\\d|20[0-4]\\d)(?!\\d|p)")
        let range = NSRange(name.startIndex..., in: name)
        return regex?.matches(in: name, range: range).compactMap { Range($0.range, in: name).flatMap { Int(name[$0]) } } ?? []
    }
}

/// What the user wants to see in the release list (Settings → Torrents). Several values may be checked.
enum TorrentPreferences {
    static let qualityKey = "cine.torrent.qualities"
    static let selectableQualities: [ReleaseInfo.Resolution] = [.uhd2160, .hd1080, .hd720]
    static let defaultQualities: Set<ReleaseInfo.Resolution> = [.uhd2160, .hd1080]

    static var qualities: Set<ReleaseInfo.Resolution> {
        get {
            guard let raw = UserDefaults.standard.array(forKey: qualityKey) as? [Int] else { return defaultQualities }
            let set = Set(raw.compactMap(ReleaseInfo.Resolution.init(rawValue:)))
            return set.isEmpty ? defaultQualities : set
        }
        set { UserDefaults.standard.set(newValue.map(\.rawValue).sorted(), forKey: qualityKey) }
    }

    /// Audio languages, remembered per interface language so each profile language has its own default.
    static func languageKey(_ profile: AppLanguage) -> String { "cine.torrent.languages." + profile.rawValue }
    static func languages(for profile: AppLanguage) -> Set<AppLanguage> {
        let raw = UserDefaults.standard.stringArray(forKey: languageKey(profile)) ?? []
        let set = Set(raw.compactMap(AppLanguage.init(rawValue:)))
        return set.isEmpty ? [profile] : set
    }
    static func setLanguages(_ value: Set<AppLanguage>, for profile: AppLanguage) {
        UserDefaults.standard.set(value.map(\.rawValue).sorted(), forKey: languageKey(profile))
    }

    static func matches(_ info: ReleaseInfo, language: AppLanguage) -> Bool {
        if info.languages.contains(language.rawValue) { return true }
        // French scene "MULTi" means French + original.
        return language == .fr && info.languages.contains("multi")
    }

    enum Fallback: Equatable { case none, original, otherQuality }
    static let onlyWatchableKey = "cine.torrent.onlyWatchable"

    /// A fallback is not a match for the selected language and quality.
    static func strictSelection<T>(_ result: (Fallback, [T])) -> [T] {
        result.0 == .none ? result.1 : []
    }


    /// Releases to list: checked languages × checked qualities, sorted by seeders.
    /// When nothing matches, the original-language releases of the checked qualities, then any checked language in other qualities.
    static func filter<T>(_ items: [T], info: (T) -> ReleaseInfo, seeders: (T) -> Int,
                          languages: Set<AppLanguage>, qualities: Set<ReleaseInfo.Resolution>) -> (Fallback, [T]) {
        let bySeeders = items.sorted { seeders($0) > seeders($1) }
        let inLanguage = bySeeders.filter { item in languages.contains { matches(info(item), language: $0) } }
        let exact = inLanguage.filter { qualities.contains(info($0).resolution) }
        if !exact.isEmpty { return (.none, exact) }
        let original = bySeeders.filter { qualities.contains(info($0).resolution) && (info($0).languages.contains("en") || info($0).languages.contains("multi")) }
        if !original.isEmpty { return (.original, original) }
        let other = inLanguage.filter { info($0).resolution >= .hd720 }
        return other.isEmpty ? (.none, []) : (.otherQuality, other)
    }
}

/// Ranking: profile language → enough seeders → most seeders. Quality is a filter, not a score.
enum ReleaseRanking {
    /// Profile language first, then MULTI, then the original (English) track, then anything else.
    static func languageScore(_ info: ReleaseInfo, language: AppLanguage) -> Int {
        let code = language.rawValue
        if language != .en, info.languages.contains(code) { return 4 }
        if language == .en, info.languages.contains("en") { return 4 }
        if info.languages.contains("multi") { return 3 }
        if info.languages.contains("en") { return 2 }
        return 0
    }
    /// Higher sorts first. Under 5 seeders a release may never start, so it goes after healthy ones.
    static func key(_ info: ReleaseInfo, seeders: Int, language: AppLanguage) -> [Int] {
        [languageScore(info, language: language), seeders >= 5 ? 1 : 0, min(seeders, 100_000)]
    }
    static func sorted<T>(_ items: [T], info: (T) -> ReleaseInfo, seeders: (T) -> Int, language: AppLanguage) -> [T] {
        items.sorted { a, b in
            key(info(a), seeders: seeders(a), language: language).lexicographicallyPrecedes(
                key(info(b), seeders: seeders(b), language: language), by: >)
        }
    }
}
