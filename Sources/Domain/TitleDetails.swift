import Foundation

struct TitleDetails {
    struct Person: Identifiable {
        let id: String
        let name: String
        let role: String
        let photo: URL?
    }
    struct Video: Identifiable {
        let id: String
        let name: String
        let thumbnail: URL?
        var url: URL?
    }
    struct Season: Identifiable {
        var id: Int { number }
        let number: Int
        let name: String
        let count: Int
        let poster: URL?
        let year: Int?
    }
    struct Episode: Identifiable {
        var id: Int { number }
        let number: Int
        let name: String
        let overview: String
        let still: URL?
        let runtime: Int?
        let airDate: String?
    }
    var title: Title
    var cast: [Person] = []
    var crew: [Person] = []
    var videos: [Video] = []
    var related: [Title] = []
    var countries: [String] = []
    var studios: [String] = []
    var networks: [String] = []
    var originalLanguage: String?
    var spokenLanguages: [String] = []
    var status: String?
    var budget: Int?
    var revenue: Int?
    var seasons: [Season] = []
    var episodesCount: Int?
    var lastAirDate: String?
    var nextEpisode: Episode?
    var voteCount: Int?
}
