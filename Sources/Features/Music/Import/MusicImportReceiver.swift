import Foundation
import Network
import Darwin

/// A short-lived page on the local network: the phone opens it from a QR code
/// and sends a Spotify playlist link or a CSV file. A random token in the link
/// is required for every request; the receiver stops after 15 minutes.
@MainActor @Observable final class MusicImportReceiver {
    enum Upload { case spotify(String), csv(String, name: String?), spotifyExport(Data, name: String), library(MusicCatalog.Payload, name: String) }

    private(set) var link: String?
    private(set) var unavailable = false
    @ObservationIgnored private var listener: NWListener?
    @ObservationIgnored private var token = ""
    @ObservationIgnored private var catalogOnly = false
    @ObservationIgnored private var connections: [UUID: NWConnection] = [:]
    @ObservationIgnored private var timeout: Task<Void, Never>?
    @ObservationIgnored var onUpload: ((Upload) -> Void)?
    private static let maxLibrary = 32 * 1024 * 1024
    private static let maxBody = 6 * 1024 * 1024
    /// Spotify's data export zip (account data only is usually a few MB).
    private static let maxExport = 96 * 1024 * 1024

    func start(catalogOnly: Bool = false) {
        stop()
        self.catalogOnly = catalogOnly
        unavailable = false
        guard let address = Self.localAddress() else { unavailable = true; return }
        token = (0..<4).map { _ in String(UInt32.random(in: .min ... .max), radix: 36) }.joined()
        do {
            let service = try NWListener(using: .tcp, on: .any)
            listener = service
            service.stateUpdateHandler = { [weak self, weak service] state in
                Task { @MainActor in
                    guard let self, let service, self.listener === service else { return }
                    switch state {
                    case .ready:
                        if let port = service.port { self.link = "http://\(address):\(port.rawValue)/?k=\(self.token)" }
                    case .failed: self.stop(); self.unavailable = true
                    default: break
                    }
                }
            }
            service.newConnectionHandler = { [weak self] connection in
                Task { @MainActor in self?.accept(connection) }
            }
            service.start(queue: .main)
            timeout = Task { [weak self] in
                try? await Task.sleep(for: .seconds(900))
                guard !Task.isCancelled else { return }
                self?.stop()
            }
        } catch {
            stop()
            unavailable = true
        }
    }

    func stop() {
        timeout?.cancel()
        timeout = nil
        listener?.cancel()
        listener = nil
        for connection in connections.values { connection.cancel() }
        connections.removeAll()
        link = nil
    }

    private func accept(_ connection: NWConnection) {
        guard listener != nil, connections.count < 6 else { connection.cancel(); return }
        let id = UUID()
        connections[id] = connection
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled: Task { @MainActor in self?.close(id) }
            default: break
            }
        }
        connection.start(queue: .main)
        receive(id, buffer: Data())
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(300))
            self?.close(id)
        }
    }

    private func close(_ id: UUID) {
        connections.removeValue(forKey: id)?.cancel()
    }

    private func receive(_ id: UUID, buffer: Data) {
        guard let connection = connections[id] else { return }
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4 * 1024 * 1024) { [weak self] bytes, _, complete, error in
            Task { @MainActor in
                guard let self, self.connections[id] != nil else { return }
                guard error == nil else { self.close(id); return }
                var data = buffer
                if let bytes { data.append(bytes) }
                self.handle(id, data: data, complete: complete)
            }
        }
    }

    private func handle(_ id: UUID, data: Data, complete: Bool) {
        guard data.count <= Self.maxExport + 8192 else { respond(id, status: "413 Payload Too Large"); return }
        guard let split = data.range(of: Data([13, 10, 13, 10])) else {
            if complete || data.count > 8192 { close(id) } else { receive(id, buffer: data) }
            return
        }
        guard let header = String(data: data[..<split.lowerBound], encoding: .utf8) else { respond(id, status: "400 Bad Request"); return }
        let lines = header.components(separatedBy: "\r\n")
        let request = lines.first?.split(separator: " ").map(String.init) ?? []
        guard request.count == 3, let parts = URLComponents(string: request[1]) else { respond(id, status: "400 Bad Request"); return }
        let query = Dictionary((parts.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
        guard query["k"] == token, !token.isEmpty else { respond(id, status: "403 Forbidden", body: "Link expired"); return }
        if request[0] == "GET" && parts.path == "/" {
            respond(id, status: "200 OK", type: "text/html; charset=utf-8", body: Self.page(catalogOnly: catalogOnly))
            return
        }
        guard request[0] == "POST", ["/spotify", "/csv", "/export", "/library"].contains(parts.path) else { respond(id, status: "404 Not Found"); return }
        guard !catalogOnly || parts.path == "/library" else { respond(id, status: "404 Not Found"); return }
        let lengths = lines.compactMap { line -> Int? in
            guard line.lowercased().hasPrefix("content-length:") else { return nil }
            return Int(line.dropFirst(15).trimmingCharacters(in: .whitespaces))
        }
        let limit = parts.path == "/export" ? Self.maxExport : (parts.path == "/library" ? Self.maxLibrary : Self.maxBody)
        guard lengths.count == 1, let length = lengths.first, length > 0, length <= limit else {
            respond(id, status: "400 Bad Request"); return
        }
        let body = data[split.upperBound...]
        if body.count < length {
            if complete { respond(id, status: "400 Bad Request") } else { receive(id, buffer: data) }
            return
        }
        if parts.path == "/library" {
            let file = Data(body.prefix(length)), name = query["name"] ?? "apple-music-library.json"
            Task { [weak self] in
                do {
                    let payload = try await Task.detached(priority: .userInitiated) { try AppleMusicFile.decode(file) }.value
                    guard let self, self.connections[id] != nil else { return }
                    self.respond(id, status: "200 OK", body: L("Received. Look at the TV.")) { [weak self] in
                        self?.onUpload?(.library(payload, name: name))
                    }
                } catch {
                    self?.respond(id, status: "422 Unprocessable Content", body: L("Invalid music library file"))
                }
            }
            return
        }
        if parts.path == "/export" {
            let payload = Data(body.prefix(length))
            guard (try? SpotifyExport.collections(from: payload)) != nil else {
                respond(id, status: "422 Unprocessable Content", body: L("No playlists found. Upload the zip from Spotify (my_spotify_data.zip)."))
                return
            }
            respond(id, status: "200 OK", body: L("Received. Look at the TV.")) { [weak self] in self?.onUpload?(.spotifyExport(payload, name: query["name"] ?? "Spotify")) }
            return
        }
        guard let text = String(data: body.prefix(length), encoding: .utf8) ?? String(data: body.prefix(length), encoding: .isoLatin1) else {
            respond(id, status: "400 Bad Request"); return
        }
        if parts.path == "/spotify" {
            guard SpotifyEmbed.playlistID(text) != nil else { respond(id, status: "422 Unprocessable Content", body: L("This is not a Spotify playlist link")); return }
            respond(id, status: "200 OK", body: L("Received. Look at the TV.")) { [weak self] in self?.onUpload?(.spotify(text)) }
        } else {
            respond(id, status: "200 OK", body: L("Received. Look at the TV.")) { [weak self] in self?.onUpload?(.csv(text, name: query["name"])) }
        }
    }

    private func respond(_ id: UUID, status: String, type: String = "text/plain; charset=utf-8", body: String = "", afterSend: (() -> Void)? = nil) {
        guard let connection = connections[id] else { return }
        let bytes = Data(body.utf8)
        let head = "HTTP/1.1 \(status)\r\nContent-Type: \(type)\r\nContent-Length: \(bytes.count)\r\nConnection: close\r\nCache-Control: no-store\r\n\r\n"
        connection.send(content: Data(head.utf8) + bytes, completion: .contentProcessed { [weak self] _ in
            Task { @MainActor in
                self?.close(id)
                afterSend?()
            }
        })
    }

    private static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    static func page(catalogOnly: Bool = false) -> String {
        let title = escape(catalogOnly ? L("Apple Music Library (file)") : "Spotify")
        let label = escape(catalogOnly ? L("Music library file (Library.xml / Library.musicdb / JSON)") : L("Spotify file (ZIP / JSON / CSV)"))
        let upload = escape(L("Upload file"))
        let hint = escape(catalogOnly ? L(AppleMusicFile.hint) : L("Request it at spotify.com/account/privacy › Account data. Spotify emails a link in a few days; download my_spotify_data.zip and choose it here."))
        let distinct = ""
        let linkSection = catalogOnly ? "" : """
        <h2>\(escape(L("Or one playlist")))</h2>
        <label for="l">\(escape(L("Spotify playlist link")))</label>
        <input id="l" type="url" placeholder="https://open.spotify.com/playlist/">
        <button id="send" type="button">\(escape(L("Send")))</button>
        """
        let choose = escape(L("Choose a library file first."))
        let loading = escape(L("Uploading library…"))
        let tooLarge = escape(L("The selected file is too large."))
        return """
        <!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
        <title>\(title)</title><style>
        body{font:17px -apple-system,system-ui,sans-serif;margin:0;padding:24px;background:#101511;color:#fff}
        h1{font-size:24px;margin:0 0 24px}label{display:block;margin:20px 0 8px}
        input{width:100%;box-sizing:border-box;font:inherit;padding:14px;border-radius:14px;border:0;background:#2a302b;color:#fff}
        button{margin-top:16px;width:100%;font:inherit;font-weight:600;padding:14px;border-radius:14px;border:0;background:#fff;color:#000}
        button:disabled{opacity:.5}p{color:#aaa;font-size:15px}#s{margin-top:16px;overflow-wrap:anywhere}
        </style></head><body><h1>\(title)</h1>
        <label for="am">\(label)</label><input id="am" type="file">
        <button id="upload" type="button">\(upload)</button>
        <div id="s" role="status" aria-live="polite"></div>
        <p>\(hint)</p>\(distinct)\(linkSection)
        <span id="choose" hidden>\(choose)</span><span id="loading" hidden>\(loading)</span><span id="large" hidden>\(tooLarge)</span>
        <script>
        const k=new URLSearchParams(location.search).get('k'),apple=\(catalogOnly ? "true" : "false");
        const input=document.getElementById('am'),button=document.getElementById('upload'),status=document.getElementById('s');
        input.addEventListener('change',()=>{const f=input.files[0];status.textContent=f?f.name+' ('+Math.ceil(f.size/1024)+' KB)':'';});
        button.addEventListener('click',async()=>{
          const f=input.files[0];
          if(!f){status.textContent=document.getElementById('choose').textContent;return;}
          const csv=!apple && f.name.toLowerCase().endsWith('.csv');
          const limit=apple?32:csv?6:96;
          if(f.size>limit*1024*1024){status.textContent=document.getElementById('large').textContent;return;}
          button.disabled=true;status.textContent=document.getElementById('loading').textContent;
          try {
            const path=apple?'/library':csv?'/csv':'/export';
            const response=await fetch(path+'?name='+encodeURIComponent(f.name)+'&k='+encodeURIComponent(k),{method:'POST',body:f});
            const message=await response.text();status.textContent=message||('HTTP '+response.status);
          } catch(e){status.textContent=String(e);}
          finally {button.disabled=false;}
        });
        const send=document.getElementById('send');
        if(send)send.addEventListener('click',async()=>{
          const v=document.getElementById('l').value.trim();if(!v)return;
          send.disabled=true;button.disabled=true;status.textContent=document.getElementById('loading').textContent;
          try{const r=await fetch('/spotify?k='+encodeURIComponent(k),{method:'POST',body:v});status.textContent=await r.text();}
          catch(e){status.textContent=String(e);}finally{send.disabled=false;button.disabled=false;}
        });
        </script></body></html>
        """
    }

    static func localAddress() -> String? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let head = list else { return nil }
        defer { freeifaddrs(head) }
        var result: [(String, String)] = []
        var cursor: UnsafeMutablePointer<ifaddrs>? = head
        while let current = cursor {
            let value = current.pointee
            cursor = value.ifa_next
            guard let address = value.ifa_addr, address.pointee.sa_family == UInt8(AF_INET),
                  (value.ifa_flags & UInt32(IFF_UP)) != 0, (value.ifa_flags & UInt32(IFF_LOOPBACK)) == 0 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let ip = String(cString: host)
            let parts = ip.split(separator: ".").compactMap { Int($0) }
            guard parts.count == 4, parts[0] == 10 || (parts[0] == 172 && (16...31).contains(parts[1])) ||
                  (parts[0] == 192 && parts[1] == 168) else { continue }
            result.append((String(cString: value.ifa_name), ip))
        }
        return result.first(where: { $0.0 == "en0" })?.1 ?? result.first(where: { $0.0.hasPrefix("en") })?.1 ?? result.first?.1
    }
}
