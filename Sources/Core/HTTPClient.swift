import Foundation
import CryptoKit

enum HTTPFailure: Error {
    case missingConfiguration, invalidURL, invalidResponse
}

actor HTTPClient {
    static let shared = HTTPClient()
    private struct Entry {
        let data: Data
        let date: Date
    }
    private var memory: [String: Entry] = [:]
    private let session: URLSession
    private let directory: URL

    init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 8
        configuration.timeoutIntervalForResource = 8
        configuration.urlCache = nil
        session = URLSession(configuration: configuration)
        directory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("cine-responses", isDirectory: true)
    }

    func decode<T: Decodable>(_ type: T.Type, request: URLRequest, cacheKey: String, ttl: TimeInterval) async throws -> T {
        let key = SHA256.hash(data: Data(cacheKey.utf8)).map { String(format: "%02x", $0) }.joined()
        let file = directory.appendingPathComponent(key)
        let decoder = JSONDecoder()
        if ttl > 0 {
            if let entry = memory[key], Date().timeIntervalSince(entry.date) < ttl,
               let value = try? decoder.decode(type, from: entry.data) { return value }
            if let attributes = try? FileManager.default.attributesOfItem(atPath: file.path),
               let date = attributes[.modificationDate] as? Date,
               Date().timeIntervalSince(date) < ttl,
               let data = try? Data(contentsOf: file),
               let value = try? decoder.decode(type, from: data) {
                memory[key] = Entry(data: data, date: date)
                return value
            }
        }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw HTTPFailure.invalidResponse
        }
        let value = try decoder.decode(type, from: data)
        if ttl > 0 {
            memory[key] = Entry(data: data, date: .now)
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try? data.write(to: file, options: .atomic)
        }
        return value
    }
}
