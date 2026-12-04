import SwiftUI
import AVFoundation
import Combine
import GoogleCast

@MainActor
final class AudienceBroadcast: NSObject, ObservableObject, GCKSessionManagerListener, GCKRequestDelegate {
    @Published private(set) var url: URL?
    @Published private(set) var enabled = false
    @Published private(set) var casting = false
    @Published private(set) var message = ""
    @Published private(set) var renderer: DLNARenderer?
    @Published private(set) var connecting = false
    private var connectionTask: Task<Void, Never>?
    private var delivery: Task<Void, Never>?
    private var generation = 0
    private var latestFrame: URL?
    private var server: AudienceHTTP?
    private var task: Task<Void, Never>?
    private var feed: AnyCancellable?
    private var request: GCKRequest?
    private var image: UIImage?
    private let manager = GCKCastContext.sharedInstance().sessionManager

    init(session: Session) {
        super.init()
        manager.add(self)
        feed = session.audience.$image.combineLatest(session.$blank).sink { [weak self] image, blank in
            self?.image = blank ? nil : image
            self?.refresh()
        }
        casting = manager.currentCastSession != nil
        if casting { start() }
    }

    func start() {
        guard !enabled else { return }
        enabled = true; message = ""
        let http = AudienceHTTP()
        server = http
        http.ready = { [weak self, weak http] result in
            Task { @MainActor in
                guard let self, let http, self.server === http else { return }
                switch result {
                case .success(let url): self.url = url; self.refresh()
                case .failure(let e): self.stop(); self.message = e.localizedDescription
                }
            }
        }
        http.start()
    }
    func connectDLNA(_ address: String) {
        guard !connecting, renderer == nil else { return }
        connecting = true; message = ""
        connectionTask = Task {
            do {
                let device = try await DLNARenderer.connect(address)
                try Task.checkCancellation()
                renderer = device; connecting = false
                start(); refresh()
            } catch {
                if !Task.isCancelled { connecting = false; message = error.localizedDescription }
            }
        }
    }

    func disconnectDLNA() {
        connectionTask?.cancel(); connecting = false
        latestFrame = nil
        let previous = delivery
        if let device = renderer {
            generation += 1
            let stoppedGeneration = generation
            renderer = nil
            delivery = Task {
                await previous?.value
                try? await device.stop()
                guard self.generation == stoppedGeneration else { return }
                self.delivery = nil
                self.deliverLatest()
            }
        }
    }

    private func deliverLatest() {
        guard delivery == nil, let device = renderer, let next = latestFrame else { return }
        let activeGeneration = generation
        latestFrame = nil
        delivery = Task {
            do { try await device.display(next) }
            catch { if generation == activeGeneration { message = error.localizedDescription } }
            if generation == activeGeneration {
                delivery = nil
                deliverLatest()
            }
        }
    }

    func stop() {
        disconnectDLNA()
        if casting { manager.endSessionAndStopCasting(true) }
        casting = false; enabled = false
        task?.cancel(); task = nil; request = nil
        server?.stop(); server = nil; url = nil
    }
    private func refresh() {
        guard let server, let url else { return }
        task?.cancel()
        let frame: UIImage
        if let image { frame = image }
        else {
            frame = UIGraphicsImageRenderer(size: CGSize(width: 16, height: 9)).image { ctx in
                UIColor.black.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 16, height: 9))
            }
        }
        if let jpeg = frame.jpegData(compressionQuality: 0.88) { server.publish(jpeg)
            if renderer != nil {
                latestFrame = url.appendingPathComponent("slide.jpg").appending(queryItems: [URLQueryItem(name: "v", value: UUID().uuidString)])
                deliverLatest()
            }
        }
        guard casting, let media = manager.currentCastSession?.remoteMediaClient else { return }
        task = Task {
            do {
                let bytes = try await Self.movie(frame)
                try Task.checkCancellation()
                let name = UUID().uuidString + ".mp4"
                server.publishMovie(name, bytes)
                let info = GCKMediaInformationBuilder(contentURL: url.appendingPathComponent(name))
                info.contentType = "video/mp4"; info.streamType = .buffered
                let data = GCKMediaLoadRequestDataBuilder()
                data.mediaInformation = info.build()
                let load = media.loadMedia(with: data.build())
                request = load; load.delegate = self
            } catch {
                if !Task.isCancelled { message = error.localizedDescription }
            }
        }
    }
    func request(_ request: GCKRequest, didFailWithError error: GCKError) {
        if self.request === request { message = error.localizedDescription }
    }
    func sessionManager(_ sessionManager: GCKSessionManager, didStart session: GCKSession) { connected() }
    func sessionManager(_ sessionManager: GCKSessionManager, didResumeSession session: GCKSession) { connected() }
    func sessionManager(_ sessionManager: GCKSessionManager, didEnd session: GCKSession, withError error: Error?) {
        casting = false; task?.cancel()
        if let error { message = error.localizedDescription }
    }
    private func connected() { casting = true; start(); refresh() }

    // Two identical H.264 frames keep even receivers without still-image playback
    // on the current page until the next LOAD. No microphone or audio track.
    private static func movie(_ image: UIImage) async throws -> Data {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let w = 1920, h = 1080
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: w, AVVideoHeightKey: h])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        writer.add(input); writer.shouldOptimizeForNetworkUse = true
        guard writer.startWriting() else { throw writer.error ?? SlideError("تعذر تجهيز البث.") }
        writer.startSession(atSourceTime: .zero)
        var pixel: CVPixelBuffer?
        guard CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_32BGRA, [kCVPixelBufferCGImageCompatibilityKey: true, kCVPixelBufferCGBitmapContextCompatibilityKey: true] as CFDictionary, &pixel) == kCVReturnSuccess,
              let pixel, let cg = image.cgImage else { writer.cancelWriting(); throw SlideError("تعذر تجهيز الصورة.") }
        CVPixelBufferLockBaseAddress(pixel, [])
        let ctx = CGContext(data: CVPixelBufferGetBaseAddress(pixel), width: w, height: h, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(pixel), space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue)
        guard let ctx else { CVPixelBufferUnlockBaseAddress(pixel, []); writer.cancelWriting(); throw SlideError("تعذر رسم الشريحة.") }
        ctx.setFillColor(UIColor.black.cgColor); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        let scale = min(CGFloat(w) / CGFloat(cg.width), CGFloat(h) / CGFloat(cg.height))
        let width = CGFloat(cg.width) * scale, height = CGFloat(cg.height) * scale
        ctx.draw(cg, in: CGRect(x: (CGFloat(w)-width)/2, y: (CGFloat(h)-height)/2, width: width, height: height))
        CVPixelBufferUnlockBaseAddress(pixel, [])
        do {
            for tick in [0, 86400] {
                let deadline = Date().addingTimeInterval(8)
                while !input.isReadyForMoreMediaData {
                    guard writer.status == .writing, Date() < deadline else { throw writer.error ?? SlideError("تعذر ترميز البث.") }
                    try await Task.sleep(nanoseconds: 10_000_000)
                }
                try Task.checkCancellation()
                guard adaptor.append(pixel, withPresentationTime: CMTime(value: Int64(tick), timescale: 1)) else { throw writer.error ?? SlideError("تعذر ترميز الشريحة.") }
            }
            input.markAsFinished()
            writer.endSession(atSourceTime: CMTime(value: 86401, timescale: 1))
            await writer.finishWriting()
            guard writer.status == .completed else { throw writer.error ?? SlideError("تعذر إكمال البث.") }
            return try Data(contentsOf: url)
        } catch { if writer.status == .writing { writer.cancelWriting() }; throw error }
    }
}

private struct CastPicker: UIViewRepresentable {
    func makeUIView(context: Context) -> GCKUICastButton { GCKUICastButton(frame: .zero) }
    func updateUIView(_ view: GCKUICastButton, context: Context) {}
}

struct BroadcastOptions: View {
    @ObservedObject var broadcast: AudienceBroadcast
    @State private var searchID = UUID()
    @State private var devices: [DLNARenderer] = []
    @State private var searchStatus = ""
    @State private var searching = false
    @AppStorage("dlnaDeviceAddress") private var dlnaAddress = ""
    @Environment(\.dismiss) var dismiss
    var body: some View {
        NavigationStack {
            Form {
                Section("Chromecast و Google TV") {
                    HStack { Text(broadcast.casting ? "Google Cast متصل" : "اختيار جهاز Google Cast"); Spacer(); CastPicker().frame(width: 48, height: 44) }
                }
                Section("تلفزيون DLNA / UPnP") {
                    if let device = broadcast.renderer {
                        Text(device.name)
                        Button("قطع اتصال DLNA") { broadcast.disconnectDLNA() }
                    } else {
                        ForEach(devices, id: \.control) { device in
                            Button {
                                dlnaAddress = device.location.absoluteString
                                broadcast.connectDLNA(dlnaAddress)
                            } label: {
                                VStack(alignment: .leading) {
                                    Text(device.name)
                                    Text(device.control.host ?? "").font(.caption)
                                }
                            }.disabled(broadcast.connecting)
                        }
                        if searching { ProgressView("جار البحث عن الشاشات…") }
                        else if !searchStatus.isEmpty { Text(searchStatus).font(.footnote) }
                        Button("إعادة البحث") { searchID = UUID() }
                        Text("أدخل عنوان IP من إعدادات شبكة التلفزيون، أو رابط وصف UPnP إذا كان متوفرا.")
                        TextField("192.168.1.20", text: $dlnaAddress)
                            .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                            .environment(\.layoutDirection, .leftToRight)
                        if broadcast.connecting { Button("إلغاء الاتصال") { broadcast.disconnectDLNA() } }
                        else { Button("الاتصال بالتلفزيون") { broadcast.connectDLNA(dlnaAddress) }.disabled(dlnaAddress.isEmpty) }
                    }
                }
                .task(id: searchID) {
                    guard broadcast.renderer == nil else { return }
                    devices = []; searching = true; searchStatus = ""
                    do {
                        let found = try await DLNARenderer.discover()
                        try Task.checkCancellation()
                        devices = found
                        if found.isEmpty { searchStatus = "لم تظهر شاشات. تأكد من اتصال الجهازين بنفس شبكة Wi-Fi وتفعيل DLNA، أو اتصل يدويا." }
                    } catch {
                        if Task.isCancelled { return }
                        searchStatus = error.localizedDescription
                    }
                    searching = false
                }
                Section("متصفح التلفزيون أو الحاسوب") {
                    if let url = broadcast.url {
                        Text("افتح هذا الرابط على الشاشة ضمن شبكة Wi-Fi نفسها.")
                        Text(url.absoluteString).environment(\.layoutDirection, .leftToRight).textSelection(.enabled)
                        ShareLink(item: url.appendingPathComponent("live.mjpg")) { Label("مشاركة رابط MJPEG لـ VLC أو OBS", systemImage: "video") }
                        ShareLink(item: url) { Label("مشاركة الرابط", systemImage: "square.and.arrow.up") }
                    } else { Button("إنشاء رابط عرض محلي") { broadcast.start() }.disabled(broadcast.enabled) }
                }
                Section("AirPlay و HDMI") { Text("اختر AirPlay من مركز التحكم أو صل كابل HDMI. تعرض الشاشة شريحة الجمهور تلقائيا.") }
                if !broadcast.message.isEmpty { Text(broadcast.message) }
                if broadcast.enabled || broadcast.casting { Button("إيقاف البث الشبكي", role: .destructive) { broadcast.stop() } }
            }.navigationTitle("بث عرض الجمهور").toolbar { Button("تم") { dismiss() } }
        }.environment(\.layoutDirection, .rightToLeft)
    }
}