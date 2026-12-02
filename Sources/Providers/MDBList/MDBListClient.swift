import Foundation

struct MDBListResponse: Decodable {
    struct Rating: Decodable {
        let source: String
        let value: Double?
        let score: Double?
        enum CodingKeys: String, CodingKey { case source, value, score }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            source = try c.decode(String.self, forKey: .source)
            func number(_ key: CodingKeys) -> Double? {
                if let v = try? c.decode(Double.self, forKey: key) { return v }
                if let v = try? c.decode(String.self, forKey: key) { return Double(v.replacingOccurrences(of: "%", with: "")) }
                return nil
            }
            value = number(.value); score = number(.score)
        }
    }
    let ratings: [Rating]
    var titleRatings: TitleRatings {
        var output = TitleRatings()
        for rating in ratings {
            switch rating.source.lowercased() {
            case "imdb": output.imdb = rating.value ?? rating.score.map { $0 / 10 }
            case "tomatoes", "rottentomatoes": output.tomatoes = (rating.score ?? rating.value).map { Int($0.rounded()) }
            case "metacritic": output.metacritic = (rating.score ?? rating.value).map { Int($0.rounded()) }
            default: break
            }
        }
        return output
    }
}

struct MDBListClient {
    static func components(imdbID: String, kind: TitleKind) -> URLComponents {
        URLComponents(string: "https://api.mdblist.com/imdb/" + (kind == .movie ? "movie/" : "show/") + imdbID)!
    }

    func ratings(imdbID: String?, kind: TitleKind) async -> TitleRatings? {
        guard let imdbID, let key = AppSecrets.mdbListKey,
              imdbID.hasPrefix("tt"), imdbID.dropFirst(2).allSatisfy(\.isNumber) else { return nil }
        var c = Self.components(imdbID: imdbID, kind: kind)
        c.queryItems = [.init(name: "apikey", value: key)]
        guard let url = c.url else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 8)
        request.setValue("CineShowcase/1.0", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let response = try? await HTTPClient.shared.decode(MDBListResponse.self, request: request,
                                                           cacheKey: "mdblist:" + kind.rawValue + ":" + imdbID, ttl: 86400)
        return response?.titleRatings
    }
}
