import Foundation

@MainActor
final class KinopubMirrors {
    static let bases = [
        "https://api.srvkp.com", "https://api.srvkp.net", "https://api.service-kp.com",
        "https://api.boramoraboom.ru", "https://api.teleos.club", "https://cdnservices.link/api"
    ]
    private let network: URLSession
    private let defaults: UserDefaults
    private var selected: String?
    init(network: URLSession, defaults: UserDefaults) {
        self.network = network
        self.defaults = defaults
        selected = defaults.string(forKey: "cine.kinopub.base").flatMap { Self.bases.contains($0) ? $0 : nil }
    }
    func perform(_ path: String, query: [URLQueryItem], request: URLRequest) async throws -> (Data, Int) {
        let previous = selected
        let candidates: [String]
        if let previous, let i = Self.bases.firstIndex(of: previous) {
            candidates = [previous] + Array(Self.bases.dropFirst(i + 1)) + Array(Self.bases.prefix(i))
        } else { candidates = Self.bases }
        for base in candidates {
            try Task.checkCancellation()
            do {
                guard var components = URLComponents(string: base + path) else { continue }
                if !query.isEmpty { components.queryItems = query }
                var outgoing = request
                outgoing.url = components.url
                outgoing.timeoutInterval = 4
                let (data, response) = try await network.data(for: outgoing)
                try Task.checkCancellation()
                guard let http = response as? HTTPURLResponse, http.statusCode < 500,
                      (try? JSONSerialization.jsonObject(with: data)) != nil else { continue }
                selected = base
                defaults.set(base, forKey: "cine.kinopub.base")
                return (data, http.statusCode)
            } catch {
                try Task.checkCancellation()
            }
        }
        selected = nil
        defaults.removeObject(forKey: "cine.kinopub.base")
        throw Kinopub.Failure.unavailable
    }
}
