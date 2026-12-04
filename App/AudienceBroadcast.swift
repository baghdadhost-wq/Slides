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
    private var latestPhotoSize: (width: Int, height: Int)?
    private var photoSettings = PhotoSettings.default
    private var server: AudienceHTTP?
    private var video: AudienceVideo?
    private var hlsReady = false
    private var castLoaded = false
    private var dlnaLoaded = false
    private var liveDLNA = true
    private var videoSettings = VideoSettings.default
    private var lastRestart = Date.distantPast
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
        http.playable = { [weak self, weak http] in
            Task { @MainActor in
                guard let self, let http, self.server === http else { return }
                self.hlsReady = true; self.loadCast()
            }
        }
        http.start()
    }
    func connectDLNA(_ address: String, live: Bool, settings: VideoSettings = .default, photos: PhotoSettings = .default) {
        guard !connecting, renderer == nil else { return }
        connecting = true; message = ""
        connectionTask = Task {
            do {
                let device = try await DLNARenderer.connect(address)
                try Task.checkCancellation()
                liveDLNA = live; videoSettings = settings; photoSettings = photos; dlnaLoaded = false; renderer = device; connecting = false
                start(); server?.setPadding(settings.paddingPackets); refresh()
            } catch {
                if !Task.isCancelled { connecting = false; message = error.localizedDescription }
            }
        }
    }

    func disconnectDLNA() {
        connectionTask?.cancel(); connecting = false
        latestFrame = nil; latestPhotoSize = nil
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
        if !casting { releaseVideo() }
    }

    private func releaseVideo() {
        guard video != nil else { return }
        video?.stop(); video = nil
        hlsReady = false; castLoaded = false; dlnaLoaded = false
        server?.resetVideo()
    }

    private func restartVideo() {
        guard video != nil else { return }
        guard Date().timeIntervalSince(lastRestart) > 3 else {
            message = "تعذر ترميز الفيديو المباشر. أوقف البث الشبكي وأعد تشغيله."
            return
        }
        lastRestart = Date()
        releaseVideo()
        refresh()
    }

    private func deliverLatest() {
        guard delivery == nil, let device = renderer, let next = latestFrame else { return }
        let live = liveDLNA
        let activeGeneration = generation
        let size = latestPhotoSize
        latestFrame = nil; latestPhotoSize = nil
        delivery = Task {
            do { try await device.display(next, live: live, resolution: size) }
            catch { if generation == activeGeneration { message = live ? "تعذر تشغيل الفيديو المباشر. افصل التلفزيون واختر وضع الصور للتوافق. " + error.localizedDescription : error.localizedDescription } }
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
        video?.stop(); video = nil; hlsReady = false; castLoaded = false; request = nil
        server?.stop(); server = nil; url = nil
    }
    private func refresh() {
        guard let server, let url else { return }
        let frame: UIImage
        if let image { frame = image }
        else {
            frame = UIGraphicsImageRenderer(size: CGSize(width: 16, height: 9)).image { ctx in
                UIColor.black.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 16, height: 9))
            }
        }
        if casting || (renderer != nil && liveDLNA) {
            if video == nil {
                let encoder = AudienceVideo(videoSettings)
                encoder.output = { [weak server] bytes, pts, key in server?.publishVideo(bytes, pts: pts, key: key) }
                encoder.failed = { [weak self, weak encoder] in
                    Task { @MainActor in
                        guard let self, let encoder, self.video === encoder else { return }
                        self.restartVideo()
                    }
                }
                video = encoder
                encoder.update(frame.cgImage); encoder.start()
            } else { video?.update(frame.cgImage) }
            if renderer != nil && liveDLNA && !dlnaLoaded {
                dlnaLoaded = true
                latestFrame = url.appendingPathComponent("live.ts")
                deliverLatest()
            }
            loadCast()
        }
        // Keep the browser/MJPEG feed unchanged. DLNA photos have a separate
        // fixed-pixel canvas and immutable URL so metadata matches the actual JPEG.
        if let jpeg = frame.jpegData(compressionQuality: 0.88) { server.publish(jpeg) }
        if renderer != nil && !liveDLNA {
            guard let photo = photoSettings.render(image?.cgImage) else {
                message = "تعذر تجهيز صورة التلفزيون."; return
            }
            let id = UUID().uuidString
            server.publishPhoto(photo.bytes, id: id)
            latestFrame = url.appendingPathComponent("photo-\(id).jpg")
            latestPhotoSize = (photo.width, photo.height)
            deliverLatest()
        }
    }
    private func loadCast() {
        guard casting, hlsReady, !castLoaded, let url, let media = manager.currentCastSession?.remoteMediaClient else { return }
        let info = GCKMediaInformationBuilder(contentURL: url.appendingPathComponent("live.m3u8"))
        info.contentType = "application/x-mpegURL"; info.streamType = .live
        let data = GCKMediaLoadRequestDataBuilder()
        data.mediaInformation = info.build()
        let load = media.loadMedia(with: data.build())
        castLoaded = true; request = load; load.delegate = self
    }
    func request(_ request: GCKRequest, didFailWithError error: GCKError) {
        if self.request === request { message = error.localizedDescription }
    }
    func sessionManager(_ sessionManager: GCKSessionManager, didStart session: GCKSession) { connected() }
    func sessionManager(_ sessionManager: GCKSessionManager, didResumeSession session: GCKSession) { connected() }
    func sessionManager(_ sessionManager: GCKSessionManager, didEnd session: GCKSession, withError error: Error?) {
        casting = false; castLoaded = false
        if let error { message = error.localizedDescription }
    }
    private func connected() { castLoaded = false; casting = true; start(); refresh() }

}

private struct CastPicker: UIViewRepresentable {
    func makeUIView(context: Context) -> GCKUICastButton { GCKUICastButton(frame: .zero) }
    func updateUIView(_ view: GCKUICastButton, context: Context) {}
}

struct BroadcastOptions: View {
    @ObservedObject var broadcast: AudienceBroadcast
    @AppStorage("liveDLNA") private var liveDLNA = true
    @AppStorage("videoHeight") private var videoHeight = 1080
    @AppStorage("videoFPS") private var videoFPS = 30
    @AppStorage("videoMbps") private var videoMbps = 4
    @AppStorage("videoPadding") private var videoPadding = 180
    @AppStorage("dlnaPhotoFit") private var photoFit = PhotoFit.fit
    @AppStorage("dlnaPhotoHeight") private var photoHeight = 1080
    private var photoSettings: PhotoSettings { PhotoSettings(mode: photoFit, height: photoHeight) }
    private var videoSettings: VideoSettings {
        VideoSettings(height: videoHeight, fps: videoFPS, megabits: videoMbps, paddingKBps: videoPadding)
    }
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
                        Picker("طريقة العرض", selection: $liveDLNA) {
                            Text("بث فيديو مباشر").tag(true)
                            Text("صور للتوافق").tag(false)
                        }.disabled(broadcast.connecting)
                        if liveDLNA {
                            Picker("الدقة", selection: $videoHeight) {
                                Text("360p").tag(360)
                                Text("720p").tag(720)
                                Text("1080p").tag(1080)
                            }.disabled(broadcast.connecting)
                            Picker("عدد الفريمات", selection: $videoFPS) {
                                ForEach([5, 10, 15, 24, 30], id: \.self) { Text("\($0) fps").tag($0) }
                            }.disabled(broadcast.connecting)
                            Picker("معدل البيانات", selection: $videoMbps) {
                                ForEach([1, 2, 4, 6, 8, 12], id: \.self) { Text("\($0) Mbps").tag($0) }
                            }.disabled(broadcast.connecting)
                            Picker("حشو البيانات للتلفزيون", selection: $videoPadding) {
                                Text("بدون").tag(0)
                                Text("عادي").tag(180)
                                Text("عالٍ").tag(720)
                            }.disabled(broadcast.connecting)
                            Text("تُطبَّق الإعدادات عند الاتصال. إن تأخر ظهور الصورة جرّب حشو «عالٍ»، وإن تقطّعت فخفّض الدقة أو الفريمات.").font(.footnote)
                        } else {
                            Picker("حجم عرض الصورة", selection: $photoFit) {
                                ForEach(PhotoFit.allCases, id: \.self) { mode in
                                    Text(mode.title).tag(mode)
                                }
                            }.disabled(broadcast.connecting)
                            if photoFit != .original {
                                Picker("دقة الصورة", selection: $photoHeight) {
                                    Text("HD — 720p").tag(720)
                                    Text("Full HD — 1080p").tag(1080)
                                    Text("QHD — 1440p").tag(1440)
                                    Text("4K — 2160p").tag(2160)
                                }.disabled(broadcast.connecting)
                            }
                            Text("ملاءمة الشاشة تحفظ كل النص، وقد تضيف هوامش عند اختلاف النسبة. ملء الشاشة يقص الحواف. اختر دقة التلفزيون. تطبق الخيارات عند الاتصال.").font(.footnote)
                        }
                        ForEach(devices, id: \.control) { device in
                            Button {
                                dlnaAddress = device.location.absoluteString
                                broadcast.connectDLNA(dlnaAddress, live: liveDLNA, settings: videoSettings, photos: photoSettings)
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
                        else { Button("الاتصال بالتلفزيون") { broadcast.connectDLNA(dlnaAddress, live: liveDLNA, settings: videoSettings, photos: photoSettings) }.disabled(dlnaAddress.isEmpty) }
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