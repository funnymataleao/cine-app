import Foundation

enum TitleLogo {
    static func choose(_ logos: [TMDBImage], language: String) -> TMDBImage? {
        for preference in [Optional(language), Optional("en"), nil] {
            if let best = logos.filter({ $0.iso_639_1 == preference }).max(by: {
                $0.vote_average == $1.vote_average ? $0.width < $1.width : $0.vote_average < $1.vote_average
            }) { return best }
        }
        return nil
    }
}
