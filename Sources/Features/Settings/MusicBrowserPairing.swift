import Foundation
import Network
import CryptoKit
import Darwin
import SwiftUI

/// A one-use LAN receiver. It exposes no private data and accepts only
/// authenticated encrypted metadata for the active profile.
@MainActor final class MusicBrowserPairing: ObservableObject {
    @Published private(set) var link: String?
    @Published private(set) var listening = false
    @Published private(set) var message: String?
    @Published private(set) var completed = false
    private var listener: NWListener?
    private var key: SymmetricKey?
    private var expiry: Date?
    private var sessions: [UUID: NWConnection] = [:]
    private var timeoutTask: Task<Void, Never>?
    private var profileID: UUID?

    func start(profileID: UUID) {
        stop()
        completed = false
        message = nil
        guard let address = Self.localAddress() else { message = L("Music link network unavailable"); return }
        self.profileID = profileID
        let key = SymmetricKey(size: .bits128)
        self.key = key
        let secret = key.withUnsafeBytes { bytes in bytes.map { String(format: "%02x", $0) }.joined() }
        expiry = Date().addingTimeInterval(15 * 60)
        do {
            let service = try NWListener(using: .tcp, on: .any)
            listener = service
            listening = true
            service.stateUpdateHandler = { [weak self, weak service] state in
                Task { @MainActor in
                    guard let self, self.listener === service else { return }
                    switch state {
                    case .ready:
                        if let port = service?.port {
                            self.link = "http://" + address + ":" + String(port.rawValue) + "/#" + secret
                        }
                    case .failed:
                        self.stop()
                        self.message = L("Music link network unavailable")
                    default: break
                    }
                }
            }
            service.newConnectionHandler = { [weak self] connection in
                Task { @MainActor in self?.accept(connection) }
            }
            service.start(queue: .main)
            timeoutTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(900))
                guard !Task.isCancelled, let self else { return }
                self.stop()
                self.message = L("Music link expired")
            }
        } catch {
            stop()
            message = L("Music link network unavailable")
        }
    }

    func stop() {
        timeoutTask?.cancel()
        timeoutTask = nil
        listener?.cancel()
        listener = nil
        listening = false
        for connection in sessions.values { connection.cancel() }
        sessions.removeAll()
        key = nil
        expiry = nil
        profileID = nil
        link = nil
    }

    private func accept(_ connection: NWConnection) {
        guard key != nil, sessions.count < 4, expiry.map({ $0 > Date() }) == true else { connection.cancel(); return }
        let id = UUID()
        sessions[id] = connection
        connection.stateUpdateHandler = { [weak self] state in
            if case .failed = state { Task { @MainActor in self?.finish(id) } }
            if case .cancelled = state { Task { @MainActor in self?.finish(id) } }
        }
        connection.start(queue: .main)
        receive(id, buffer: Data())
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(30))
            self?.finish(id)
        }
    }

    private func finish(_ id: UUID) {
        sessions.removeValue(forKey: id)?.cancel()
    }

    private func receive(_ id: UUID, buffer: Data) {
        guard let connection = sessions[id] else { return }
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] bytes, _, complete, error in
            Task { @MainActor in
                guard let self, self.sessions[id] != nil else { return }
                guard error == nil else { self.finish(id); return }
                var data = buffer
                if let bytes { data.append(bytes) }
                guard data.count <= BrowserMusicPayload.maxBytes + 28 + 8192 else {
                    self.respond(id, status: "413 Payload Too Large"); return
                }
                let boundary = Data([13, 10, 13, 10])
                guard let split = data.range(of: boundary) else {
                    if complete || data.count > 8192 { self.finish(id) }
                    else { self.receive(id, buffer: data) }
                    return
                }
                guard split.lowerBound <= 8192,
                      let header = String(data: data[..<split.lowerBound], encoding: .utf8) else {
                    self.respond(id, status: "400 Bad Request"); return
                }
                let lines = header.components(separatedBy: "\r\n")
                let request = lines.first?.split(separator: " ") ?? []
                guard request.count == 3 else { self.respond(id, status: "400 Bad Request"); return }
                if request[0] == "GET" && request[1] == "/" {
                    self.respond(id, status: "200 OK", body: "CINE Music Link. Open the CINÉ Chrome extension and choose Sync.")
                    return
                }
                if request[0] == "OPTIONS" && request[1] == "/import" {
                    self.respond(id, status: "204 No Content")
                    return
                }
                guard request[0] == "POST", request[1] == "/import",
                      !lines.contains(where: { $0.lowercased().hasPrefix("transfer-encoding:") }) else {
                    self.respond(id, status: "404 Not Found"); return
                }
                let lengths = lines.filter { $0.lowercased().hasPrefix("content-length:") }
                guard lengths.count == 1, let length = Int(lengths[0].dropFirst(15).trimmingCharacters(in: .whitespaces)),
                      length >= 28, length <= BrowserMusicPayload.maxBytes + 28 else {
                    self.respond(id, status: "400 Bad Request"); return
                }
                let body = data[split.upperBound...]
                if body.count < length {
                    if complete { self.respond(id, status: "400 Bad Request") }
                    else { self.receive(id, buffer: data) }
                    return
                }
                guard body.count == length, let key = self.key, let profile = self.profileID,
                      self.expiry.map({ $0 > Date() }) == true else {
                    self.respond(id, status: "403 Forbidden"); return
                }
                do {
                    let payload = try BrowserMusicPayload.decrypt(Data(body), key: key)
                    try BrowserMusicSnapshot(importedAt: Date(), payload: payload).save(profile)
                    // Consume the pairing key before acknowledging the upload.
                    self.key = nil
                    self.completed = true
                    self.message = L("Music library imported")
                    self.respond(id, status: "200 OK", body: "OK") { [weak self] in self?.stop() }
                } catch {
                    self.respond(id, status: "400 Bad Request", body: "Invalid or incomplete music import")
                }
            }
        }
    }

    private func respond(_ id: UUID, status: String, body: String = "", after: (() -> Void)? = nil) {
        guard let connection = sessions[id] else { return }
        let bytes = Data(body.utf8)
        let headers = "HTTP/1.1 " + status + "\r\nContent-Type: text/plain; charset=utf-8\r\nContent-Length: " +
            String(bytes.count) + "\r\nConnection: close\r\nCache-Control: no-store\r\n" +
            "Access-Control-Allow-Origin: *\r\nAccess-Control-Allow-Methods: POST, OPTIONS\r\n" +
            "Access-Control-Allow-Headers: Content-Type\r\nAccess-Control-Allow-Private-Network: true\r\n\r\n"
        connection.send(content: Data(headers.utf8) + bytes, completion: .contentProcessed { [weak self] _ in
            Task { @MainActor in self?.finish(id); after?() }
        })
    }

    private static func localAddress() -> String? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let head = list else { return nil }
        defer { freeifaddrs(head) }
        var result: [(String, String)] = []
        var cursor: UnsafeMutablePointer<ifaddrs>? = head
        while let current = cursor {
            let value = current.pointee
            cursor = value.ifa_next
            guard let address = value.ifa_addr, address.pointee.sa_family == UInt8(AF_INET),
                  (value.ifa_flags & UInt32(IFF_UP)) != 0,
                  (value.ifa_flags & UInt32(IFF_LOOPBACK)) == 0 else { continue }
            let name = String(cString: value.ifa_name)
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let status = getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count),
                                     nil, 0, NI_NUMERICHOST)
            guard status == 0 else { continue }
            let ip = String(cString: host)
            let parts = ip.split(separator: ".").compactMap { Int($0) }
            guard parts.count == 4,
                  parts[0] == 10 || (parts[0] == 172 && (16...31).contains(parts[1])) ||
                  (parts[0] == 192 && parts[1] == 168) || (parts[0] == 169 && parts[1] == 254) else { continue }
            result.append((name, ip))
        }
        return result.first(where: { $0.0 == "en0" })?.1 ??
            result.first(where: { $0.0.hasPrefix("en") })?.1 ?? result.first?.1
    }
}
