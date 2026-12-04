import Foundation
import Darwin

private struct RendererError: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

struct DLNARenderer {
    let name: String
    let control: URL
    let location: URL
    let service: String

    static func connect(_ address: String) async throws -> Self {
        let address = address.trimmingCharacters(in: .whitespacesAndNewlines)
        let location: URL
        if let url = URL(string: address), ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host != nil {
            location = url
        } else {
            guard let first = try await Task.detached(operation: { try locations(host: address, firstOnly: true) }).value.first else {
                throw RendererError("لم يرد التلفزيون. أدخل رابط وصف UPnP أو تحقق من عنوانه.")
            }
            location = first
        }
        var request = URLRequest(url: location)
        request.timeoutInterval = 5
        let (xml, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw RendererError("تعذر فتح وصف جهاز DLNA.") }
        let description = RendererDescription()
        let parser = XMLParser(data: xml)
        parser.shouldProcessNamespaces = true
        parser.delegate = description
        let parsed = parser.parse()
        let base = URL(string: description.base).flatMap { $0.host == nil ? nil : $0 } ?? response.url ?? location
        guard parsed, let (service, path) = description.transport,
              let control = URL(string: path, relativeTo: base)?.absoluteURL,
              ["http","https"].contains(control.scheme ?? "") else {
            throw RendererError("لم يعرض الجهاز خدمة AVTransport. تأكد من دعمه لاستقبال الصور عبر DLNA.")
        }
        return Self(name: description.name.isEmpty ? (location.host ?? "DLNA") : description.name, control: control, location: location, service: service)
    }

    static func discover(host: String = "239.255.255.250", port: UInt16 = 1900) async throws -> [Self] {
        let probe = Task.detached { try locations(host: host, port: port, firstOnly: false) }
        let urls = try await withTaskCancellationHandler(operation: { try await probe.value }, onCancel: { probe.cancel() })
        try Task.checkCancellation()
        return await withTaskGroup(of: Self?.self) { group in
            for url in urls { group.addTask { try? await connect(url.absoluteString) } }
            var devices: [URL: Self] = [:]
            for await device in group {
                if let device { devices[device.control] = device }
            }
            return devices.values.sorted { ($0.name, $0.control.absoluteString) < ($1.name, $1.control.absoluteString) }
        }
    }

    private static func locations(host: String, port: UInt16 = 1900, firstOnly: Bool) throws -> [URL] {
        var peer = sockaddr_in()
        peer.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        peer.sin_family = sa_family_t(AF_INET)
        peer.sin_port = port.bigEndian
        guard inet_pton(AF_INET, host, &peer.sin_addr) == 1 else {
            throw RendererError("أدخل عنوان IPv4 للتلفزيون أو رابط ملف وصف UPnP الكامل.")
        }
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { throw RendererError("تعذر فتح اتصال DLNA.") }
        defer { close(fd) }
        if host == "239.255.255.250" {
            var wifi = if_nametoindex("en0")
            if wifi != 0 { _ = setsockopt(fd, IPPROTO_IP, IP_BOUND_IF, &wifi, socklen_t(MemoryLayout<UInt32>.size)) }
        }
        let query = "M-SEARCH * HTTP/1.1\r\nHOST: \(host):\(port)\r\nMAN: \"ssdp:discover\"\r\nMX: 1\r\nST: urn:schemas-upnp-org:device:MediaRenderer:1\r\n\r\n"
        let sent = withUnsafePointer(to: &peer) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { destination in
                query.utf8CString.withUnsafeBytes { Darwin.sendto(fd, $0.baseAddress, $0.count - 1, 0, destination, socklen_t(MemoryLayout<sockaddr_in>.size)) }
            }
        }
        guard sent > 0 else {
            throw RendererError("تعذر إرسال طلب البحث. تحقق من إذن الشبكة المحلية وصلاحية Multicast للنسخة المثبتة، أو اتصل يدويا.")
        }
        var event = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        var results = Set<URL>()
        let deadline = ProcessInfo.processInfo.systemUptime + 3.5
        while ProcessInfo.processInfo.systemUptime < deadline, results.count < 64 {
            try Task.checkCancellation()
            let ready = poll(&event, 1, 150)
            if ready < 0 { if errno == EINTR { continue }; throw RendererError("تعذر استقبال نتائج البحث.") }
            if ready == 0 { continue }
            guard event.revents & Int16(POLLIN) != 0 else { break }
            var bytes = [UInt8](repeating: 0, count: 8192)
            let count = bytes.withUnsafeMutableBytes { recv(fd, $0.baseAddress, $0.count, 0) }
            guard count > 0 else { continue }
            let lines = String(decoding: bytes.prefix(count), as: UTF8.self).components(separatedBy: "\r\n")
            guard lines.first?.split(separator: " ").dropFirst().first == "200" else { continue }
            for line in lines.dropFirst() {
                let pair = line.split(separator: ":", maxSplits: 1)
                guard pair.count == 2, pair[0].lowercased() == "location",
                      let url = URL(string: pair[1].trimmingCharacters(in: .whitespaces)),
                      ["http","https"].contains(url.scheme?.lowercased() ?? ""), url.host != nil else { continue }
                if firstOnly { return [url] }
                results.insert(url)
                break
            }
        }
        return Array(results)
    }

    func display(_ image: URL, live: Bool = false, resolution: (width: Int, height: Int)? = nil) async throws {
        let mediaClass = live ? "object.item.videoItem" : "object.item.imageItem.photo"
        let mime = live ? "video/mpeg" : "image/jpeg"
        let uri = Self.escape(image.absoluteString)
        let dimensions = !live && resolution != nil ? " resolution=\"\(resolution!.width)x\(resolution!.height)\"" : ""
        let metadata = "<DIDL-Lite xmlns=\"urn:schemas-upnp-org:metadata-1-0/DIDL-Lite/\" xmlns:dc=\"http://purl.org/dc/elements/1.1/\" xmlns:upnp=\"urn:schemas-upnp-org:metadata-1-0/upnp/\"><item id=\"1\" parentID=\"0\" restricted=\"1\"><dc:title>Slides</dc:title><upnp:class>\(mediaClass)</upnp:class><res protocolInfo=\"http-get:*:\(mime):*\"\(dimensions)>\(uri)</res></item></DIDL-Lite>"
        try await command("SetAVTransportURI", "<CurrentURI>\(uri)</CurrentURI><CurrentURIMetaData>\(Self.escape(metadata))</CurrentURIMetaData>")
        var attempt = 0
        while true {
            do { try await command("Play", "<Speed>1</Speed>"); break }
            catch {
                attempt += 1
                if attempt >= 4 { throw error }
                try await Task.sleep(nanoseconds: 300_000_000)
            }
        }
    }

    func stop() async throws { try await command("Stop", "") }

    private static func escape(_ value: String) -> String {
        value.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
    }

    private func command(_ action: String, _ arguments: String) async throws {
        var request = URLRequest(url: control)
        request.timeoutInterval = 5
        request.httpMethod = "POST"
        request.setValue("text/xml; charset=\"utf-8\"", forHTTPHeaderField: "Content-Type")
        request.setValue("\"\(service)#\(action)\"", forHTTPHeaderField: "SOAPAction")
        request.httpBody = Data("<?xml version=\"1.0\"?><s:Envelope xmlns:s=\"http://schemas.xmlsoap.org/soap/envelope/\" s:encodingStyle=\"http://schemas.xmlsoap.org/soap/encoding/\"><s:Body><u:\(action) xmlns:u=\"\(service)\"><InstanceID>0</InstanceID>\(arguments)</u:\(action)></s:Body></s:Envelope>".utf8)
        let (_, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw RendererError("رفض التلفزيون أمر DLNA ‏\(action). تحقق من صيغة العرض المدعومة في التلفزيون.")
        }
    }
}

private final class RendererDescription: NSObject, XMLParserDelegate {
    var base = "", name = ""
    var transport: (String, String)?
    private var type = "", path = "", text = ""
    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        text = ""
        if elementName == "service" { type = ""; path = "" }
    }
    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }
    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch elementName {
        case "friendlyName" where name.isEmpty: name = value
        case "URLBase": base = value
        case "serviceType": type = value
        case "controlURL": path = value
        case "service" where transport == nil && type.hasPrefix("urn:schemas-upnp-org:service:AVTransport:") && Int(type.components(separatedBy: ":").last ?? "") != nil && !path.isEmpty: transport = (type, path)
        default: break
        }
    }
}
