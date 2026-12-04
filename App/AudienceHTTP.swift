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
    private var photos: [(id: String, bytes: Data)] = []
    private var revision = 0
    private var mux = AudienceTransport()
    private var units: [(id: Int, bytes: Data, key: Bool)] = []
    // Some renderers buffer a byte count before playback. Static slides otherwise
    // produce only a few TS packets per frame. Pad DLNA only, never the HLS track.
    private static let nullPackets: Data = {
        let packet = [UInt8]([0x47, 0x1f, 0xff, 0x10]) + [UInt8](repeating: 0xff, count: 184)
        return Data(Array(repeating: packet, count: 1024).joined())
    }()
    private var paddingPackets = 32
    func setPadding(_ packets: Int) { queue.async { self.paddingPackets = min(1024, max(0, packets)) } }
    private var waiting: [ObjectIdentifier: (NWConnection, Int?)] = [:]
    private var unitID = 0
    private var segmentStart: Int64?
    private var segment = Data()
    private var sequence = 0
    private var segments: [(id: Int, duration: Double, bytes: Data)] = []
    var playable: (() -> Void)?
    var ready: ((Result<URL, Error>) -> Void)?

    func start(loopback: Bool = false) {
        queue.async {
            do {
                guard let ip = loopback ? "127.0.0.1" : Self.wifiAddress() else { throw NSError(domain: "Slides", code: 1, userInfo: [NSLocalizedDescriptionKey: "اتصل بشبكة Wi-Fi مشتركة مع الشاشة."]) }
                let tcp = NWProtocolTCP.Options()
                tcp.noDelay = true
                let params = NWParameters(tls: nil, tcp: tcp)
                params.requiredInterfaceType = loopback ? .loopback : .wifi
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
            self.waiting.removeAll(); self.connections.removeAll(); self.frame = Data(); self.photos.removeAll(); self.units.removeAll(); self.segments.removeAll(); self.segment = Data()
        }
    }
    func resetVideo() {
        queue.async {
            self.units.removeAll(); self.segments.removeAll(); self.segment = Data()
            self.segmentStart = nil; self.sequence = 0; self.mux = AudienceTransport()
        }
    }
    func publishPhoto(_ bytes: Data, id: String) {
        queue.async {
            self.photos.append((id, bytes))
            if self.photos.count > 8 { self.photos.removeFirst(self.photos.count - 8) }
        }
    }
    func publish(_ image: Data) { queue.async { self.frame = image; self.revision += 1 } }
    func publishVideo(_ frame: Data, pts: Int64, key: Bool) {
        queue.async {
            guard self.listener != nil else { return }
            if key && (self.segmentStart == nil || pts / 90_000 != self.segmentStart! / 90_000) {
                if let start = self.segmentStart, !self.segment.isEmpty {
                    self.segments.append((self.sequence, Double(pts - start) / 90000, self.segment))
                    self.sequence += 1
                    if self.segments.count > 8 { self.segments.removeFirst() }
                    if self.sequence == 3 { self.playable?() }
                }
                self.segment = Data(); self.segmentStart = pts
            }
            guard self.segmentStart != nil else { return }
            let bytes = self.mux.packetize(frame, pts: pts, key: key)
            self.segment.append(bytes)
            self.units.append((self.unitID, bytes, key)); self.unitID += 1
            if self.units.count > 100 { self.units.removeFirst() }
            let waiting = self.waiting
            self.waiting.removeAll(keepingCapacity: true)
            for (connection, next) in waiting.values { self.sendVideo(connection, next: next) }
        }
    }

    private func sendVideo(_ connection: NWConnection, next: Int?) {
        guard listener != nil, case .ready = connection.state else { connection.cancel(); return }
        let unit: (id: Int, bytes: Data, key: Bool)?
        if let next, let first = units.first, next >= first.id {
            let index = next - first.id
            unit = index < units.count ? units[index] : nil
        } else { unit = units.last(where: { $0.key }) }
        guard let unit else {
            waiting[ObjectIdentifier(connection)] = (connection, next)
            return
        }
        var payload = unit.bytes
        let target = paddingPackets * 188
        if target > payload.count { payload.append(Self.nullPackets.prefix(target - payload.count)) }
        connection.send(content: payload, completion: .contentProcessed { [weak self] error in
            if error != nil { connection.cancel() } else { self?.sendVideo(connection, next: unit.id + 1) }
        })
    }

    private var playlist: Data {
        let target = 1   // segments are cut every second; a larger value delays Cast by 3x the value
        var lines = ["#EXTM3U", "#EXT-X-VERSION:3", "#EXT-X-TARGETDURATION:\(target)", "#EXT-X-MEDIA-SEQUENCE:\(segments.first?.id ?? 0)", "#EXT-X-INDEPENDENT-SEGMENTS"]
        for part in segments {
            lines.append("#EXTINF:\(part.duration),"); lines.append("part-\(part.id).ts")
        }
        return Data((lines.joined(separator: "\n") + "\n").utf8)
    }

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
        let connectionID = ObjectIdentifier(c)
        c.stateUpdateHandler = { [weak self] state in
            switch state {
            case .cancelled, .failed: self?.connections[id] = nil; self?.waiting[connectionID] = nil
            default: break
            }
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
                if path.hasPrefix(base) { status = "204 No Content"; headers = Self.castHeaders }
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
            } else if let photo = photos.first(where: { path == base + "photo-\($0.id).jpg" }) {
                body = photo.bytes; mime = "image/jpeg"; status = "200 OK"
                headers = "transferMode.dlna.org: Interactive\r\n"
            } else if path == base + "live.ts" {
                let features = "DLNA.ORG_OP=00;DLNA.ORG_CI=0;DLNA.ORG_FLAGS=01700000000000000000000000000000"
                let reply = "HTTP/1.1 200 OK\r\nContent-Type: video/mpeg\r\ntransferMode.dlna.org: Streaming\r\ncontentFeatures.dlna.org: \(features)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
                c.send(content: Data(reply.utf8), completion: .contentProcessed { [weak self] error in
                    if head || error != nil { c.cancel() } else { self?.sendVideo(c, next: nil) }
                })
                return
            } else if path == base + "live.m3u8" {
                body = playlist; status = "200 OK"; mime = "application/vnd.apple.mpegurl"; headers = Self.castHeaders
            } else if let part = segments.first(where: { path == base + "part-\($0.id).ts" }) {
                body = part.bytes; status = "200 OK"; mime = "video/mp2t"; headers = Self.castHeaders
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