import Foundation
import Network
import Darwin

// Only three audience resources are accessible; request paths never reach the filesystem.
final class AudienceHTTP {
    private let queue = DispatchQueue(label: "Slides.AudienceHTTP")
    private let token = UUID().uuidString
    private var listener: NWListener?
    private var connections: [UUID: NWConnection] = [:]
    private var pendingHeaders = Set<UUID>()
    private var frame = Data()
    private var revision = 0
    private var movie: (String, Data)?
    var ready: ((Result<URL, Error>) -> Void)?

    func start() {
        queue.async {
            do {
                guard let ip = Self.wifiAddress() else { throw NSError(domain: "Slides", code: 1, userInfo: [NSLocalizedDescriptionKey: "اتصل بشبكة Wi-Fi مشتركة مع الشاشة."]) }
                let params = NWParameters.tcp
                params.requiredInterfaceType = .wifi
                let server = try NWListener(using: params)
                self.listener = server
                server.newConnectionHandler = { [weak self] in self?.accept($0) }
                server.stateUpdateHandler = { [weak self, weak server] state in
                    guard let self, let server, self.listener === server else { return }
                    switch state {
                    case .ready:
                        if let port = server.port, let url = URL(string: "http://\(ip):\(port.rawValue)/\(self.token)/") { self.ready?(.success(url)) }
                    case .failed(let error): self.ready?(.failure(error))
                    default: break
                    }
                }
                server.start(queue: self.queue)
            } catch { self.ready?(.failure(error)) }
        }
    }
    func stop() {
        queue.async {
            self.listener?.cancel(); self.listener = nil
            for connection in self.connections.values { connection.cancel() }
            self.connections.removeAll(); self.frame = Data(); self.movie = nil
        }
    }
    func publish(_ image: Data) { queue.async { self.frame = image; self.revision += 1 } }
    func publishMovie(_ name: String, _ bytes: Data) { queue.async { self.movie = (name, bytes) } }

    private static func wifiAddress() -> String? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return nil }
        defer { freeifaddrs(list) }
        var item = list
        while let address = item?.pointee {
            item = address.ifa_next
            guard String(cString: address.ifa_name) == "en0", let socket = address.ifa_addr,
                  socket.pointee.sa_family == UInt8(AF_INET) else { continue }
            var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(socket, socklen_t(socket.pointee.sa_len), &buffer, socklen_t(buffer.count), nil, 0, NI_NUMERICHOST) == 0 { return String(cString: buffer) }
        }
        return nil
    }
    private func accept(_ c: NWConnection) {
        guard connections.count < 32 else { c.cancel(); return }
        let id = UUID()
        connections[id] = c
        c.stateUpdateHandler = { [weak self] state in
            switch state { case .cancelled, .failed: self?.connections[id] = nil; default: break }
        }
        c.start(queue: queue)
        pendingHeaders.insert(id)
        queue.asyncAfter(deadline: .now() + 10) { [weak self, weak c] in if self?.pendingHeaders.remove(id) != nil { c?.cancel() } }
        receive(c, Data(), id)
    }
    private func receive(_ c: NWConnection, _ partial: Data, _ id: UUID) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] chunk, _, ended, error in
            guard let self, error == nil, let chunk else { c.cancel(); return }
            let data = partial + chunk
            guard data.count <= 16384 else { c.cancel(); return }
            if let end = data.range(of: Data("\r\n\r\n".utf8)) {
                self.pendingHeaders.remove(id)
                self.respond(c, String(decoding: data[..<end.lowerBound], as: UTF8.self))
            } else if ended { c.cancel() } else { self.receive(c, data, id) }
        }
    }
    private func respond(_ c: NWConnection, _ request: String) {
        let lines = request.components(separatedBy: "\r\n")
        let parts = (lines.first ?? "").split(separator: " ")
        let head = parts.first == "HEAD"
        var body = Data(), status = "404 Not Found", mime = "text/plain", headers = ""
        if parts.count == 3, head || parts[0] == "GET" || parts[0] == "OPTIONS" {
            let path = String(parts[1].prefix { $0 != "?" })
            let base = "/" + token + "/"
            if parts[0] == "OPTIONS" {
                if let (name, _) = movie, path == base + name { status = "204 No Content"; headers = Self.castHeaders }
            } else if path == base {
                body = Data(Self.page.utf8); mime = "text/html; charset=utf-8"; status = "200 OK"
            } else if path == base + "live.mjpg" {
                let header = Data("HTTP/1.1 200 OK\r\nContent-Type: multipart/x-mixed-replace; boundary=slides\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n".utf8)
                c.send(content: header, completion: .contentProcessed { [weak self] error in
                    if error != nil || head { c.cancel() } else { self?.stream(c) }
                })
                return
            } else if path == base + "version" {
                body = Data(String(revision).utf8); status = "200 OK"
            } else if path == base + "slide.jpg", !frame.isEmpty {
                body = frame; mime = "image/jpeg"; status = "200 OK"; headers = "transferMode.dlna.org: Interactive\r\n"
            } else if let (name, bytes) = movie, path == base + name {
                body = bytes; mime = "video/mp4"; status = "200 OK"; headers = Self.castHeaders + "Accept-Ranges: bytes\r\n"
                if let range = lines.first(where: { $0.lowercased().hasPrefix("range:") }) {
                    let spec = range.dropFirst(6).trimmingCharacters(in: .whitespaces)
                    let pair = spec.dropFirst(6).split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
                    let length = bytes.count
                    if spec.hasPrefix("bytes="), pair.count == 2, let a = Int(pair[0]), a >= 0, a < length,
                       let b = pair[1].isEmpty ? length - 1 : Int(pair[1]), b >= a {
                        let end = min(b, length - 1)
                        status = "206 Partial Content"; headers += "Content-Range: bytes \(a)-\(end)/\(length)\r\n"
                        body = bytes.subdata(in: a..<(end + 1))
                    } else {
                        status = "416 Range Not Satisfiable"; headers += "Content-Range: bytes */\(length)\r\n"; body = Data()
                    }
                }
            }
        }
        var response = Data("HTTP/1.1 \(status)\r\nContent-Type: \(mime)\r\nContent-Length: \(body.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\(headers)\r\n".utf8)
        if !head { response.append(body) }
        c.send(content: response, completion: .contentProcessed { _ in c.cancel() })
    }
    private func stream(_ c: NWConnection) {
        guard listener != nil, case .ready = c.state else { c.cancel(); return }
        let again: () -> Void = { [weak self, weak c] in
            self?.queue.asyncAfter(deadline: .now() + 0.5) { [weak self, weak c] in
                if let c { self?.stream(c) }
            }
        }
        guard !frame.isEmpty else { again(); return }
        var part = Data("--slides\r\nContent-Type: image/jpeg\r\nContent-Length: \(frame.count)\r\n\r\n".utf8)
        part.append(frame); part.append(Data("\r\n".utf8))
        c.send(content: part, completion: .contentProcessed { error in
            if error != nil { c.cancel() } else { again() }
        })
    }
    private static let castHeaders = "Access-Control-Allow-Origin: *\r\nAccess-Control-Allow-Methods: GET, HEAD, OPTIONS\r\nAccess-Control-Allow-Headers: Range\r\nAccess-Control-Expose-Headers: Content-Range, Accept-Ranges\r\n"
    private static let page = """
    <!doctype html><meta charset=utf-8><meta name=viewport content="width=device-width,initial-scale=1"><title>Slides</title>
    <style>*{margin:0}html,body{background:black;width:100%;height:100%}img{height:100%;width:100%;object-fit:contain}</style>
    <img id="slide" alt=""><script>
    var shown='';function poll(){var x=new XMLHttpRequest();x.open('GET','version?t='+Date.now());x.timeout=4000;
    x.onload=function(){if(x.status!==200)return lost();var rev=x.responseText;if(rev===shown)return setTimeout(poll,450);
    var img=new Image();img.onload=function(){document.getElementById('slide').src=img.src;shown=rev;setTimeout(poll,450)};
    img.onerror=lost;img.src='slide.jpg?v='+rev};x.onerror=x.ontimeout=lost;x.send()}
    function lost(){shown='';document.getElementById('slide').removeAttribute('src');setTimeout(poll,900)}poll();
    document.body.onclick=function(){if(document.documentElement.requestFullscreen)document.documentElement.requestFullscreen()};
    </script>
    """
}