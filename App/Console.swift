import SwiftUI
import UniformTypeIdentifiers
import Combine
import AVFoundation
import UIKit

private enum LocalPane: Hashable { case notes, audience }

struct Console: View {
    @State private var expanded: LocalPane?
    @ObservedObject var session: Session
    let commands: PassthroughSubject<RemoteAction, Never>
    @ObservedObject var link: DeviceLink
    @State private var showingBroadcast = false
    @State private var showingGlasses = false
    @StateObject private var glasses = GlassesBridge()
    @State private var showingLink = false
    @State private var showingRemote = false
    @State private var showingVoice = false
    @AppStorage("arabicVoiceSetupSeen") private var setupSeen = false
    @Environment(\.scenePhase) private var phase
    @State private var voiceDescription = ""
    @AppStorage("Slides.arabicVoiceID") private var preferredVoice = ""
    @State private var voices: [AVSpeechSynthesisVoice] = []
    private func updateVoice() {
        voices = SlideReader.arabicVoices
        if let voice = SlideReader.bestVoice {
            let grade = voice.quality == .premium ? "ممتاز" : voice.quality == .enhanced ? "محسن" : "أساسي"
            voiceDescription = "الصوت المتاح: " + voice.name + " (" + grade + ")"
        } else { voiceDescription = "لم يُعثر على صوت عربي مثبت." }
    }
    private var blankButton: some View {
        Button { session.blank.toggle() } label: {
            Label(session.blank ? "استئناف عرض الجمهور" : "تعتيم شاشة الجمهور",
                  systemImage: session.blank ? "play.fill" : "rectangle.fill")
        }.buttonStyle(.bordered)
    }

    private var glassesButton: some View {
        Button { showingGlasses = true } label: {
            Label("معاينة النظارة G2", systemImage: "eyeglasses")
        }.buttonStyle(.bordered)
    }

    private func sendCurrentGlasses() {
        let deck = glasses.source == .notes ? session.notes : session.audience
        if let png = deck.glassesPNG(at: deck.index, mode: glasses.mode) { glasses.enqueue(png) }
    }

    var body: some View {
        GeometryReader { proxy in
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Slides").font(.title2.bold())
                    Button { updateVoice(); showingVoice = true } label: {
                        Image(systemName: "waveform.circle").frame(minWidth: 36, minHeight: 36)
                    }.accessibilityLabel("إعداد صوت القراءة")
                    Button { showingRemote = true } label: {
                        Image(systemName: "keyboard").frame(minWidth: 36, minHeight: 36)
                    }.accessibilityLabel("تخصيص أزرار الريموت")
                    Button { showingLink = true } label: {
                        Image(systemName: "iphone.radiowaves.left.and.right").frame(minWidth: 36, minHeight: 36)
                    }.accessibilityLabel("ربط جهاز ثان")
                    Spacer()
                    Button { showingBroadcast = true } label: {
                        Label("بث الجمهور", systemImage: "airplayvideo").font(.caption)
                    }
                }
                let layout = proxy.size.width > proxy.size.height ? AnyLayout(HStackLayout(spacing: 12)) : AnyLayout(VStackLayout(spacing: 12))
                layout {
                    Panel(deck: session.notes, notes: session.notes, audience: session.audience, title: "ملفي الخاص", symbol: "lock.fill", commands: commands, expand: { expanded = .notes }, reader: session.reader)
                    Panel(deck: session.audience, notes: session.notes, audience: session.audience, title: "عرض الجمهور", symbol: "display", commands: commands, expand: { expanded = .audience })
                }
                ViewThatFits(in: .horizontal) {
                    HStack { blankButton; glassesButton }
                    VStack { blankButton; glassesButton }
                }
            }.padding(12)
             .allowsHitTesting(expanded == nil)
             .accessibilityHidden(expanded != nil)
             .overlay {
                 if let expanded {
                     ExpandedSlide(deck: expanded == .notes ? session.notes : session.audience,
                                   notes: session.notes, audience: session.audience,
                                   reader: expanded == .notes ? session.reader : nil,
                                   close: { self.expanded = nil },
                                   previewGlasses: { showingGlasses = true })
                         .id(expanded)
                 }
             }
        }.statusBarHidden(expanded != nil)
         .environment(\.layoutDirection, .rightToLeft)
        .onAppear {
            if !setupSeen {
                setupSeen = true
                updateVoice()
                showingVoice = true
            }
        }
        .onChange(of: phase) { _, value in if value == .active { updateVoice() } }
        .onReceive(NotificationCenter.default.publisher(for: AVSpeechSynthesizer.availableVoicesDidChangeNotification)) { _ in updateVoice() }
        .onReceive(commands) { action in
            switch action {
            case .expandNotes: expanded = expanded == .notes ? nil : .notes
            case .expandAudience: expanded = expanded == .audience ? nil : .audience
            case .bothNext: Task { await Deck.moveTogether(session.notes, session.audience, by: 1) }
            case .bothPrevious: Task { await Deck.moveTogether(session.notes, session.audience, by: -1) }
            case .read: session.reader.toggle(session.notes)
            case .audienceNext: Task { await session.audience.move(1) }
            case .audiencePrevious: Task { await session.audience.move(-1) }
            case .notesNext: Task { await session.notes.move(1) }
            case .notesPrevious: Task { await session.notes.move(-1) }
            case .blank: session.blank.toggle()
            case .voice: updateVoice(); showingVoice = true
            case .settings: showingRemote = true
            default: break // File and link pickers are owned by their respective panels.
            }
        }
        .onReceive(session.notes.$glassesRevision.dropFirst()) { _ in
            if glasses.source == .notes { sendCurrentGlasses() }
        }
        .onReceive(session.audience.$glassesRevision.dropFirst()) { _ in
            if glasses.source == .audience { sendCurrentGlasses() }
        }
        .sheet(isPresented: $showingGlasses) {
            GlassesPreview(notes: session.notes, audience: session.audience, bridge: glasses,
                           sendCurrent: sendCurrentGlasses)
        }
        .sheet(isPresented: $showingBroadcast) { BroadcastOptions(broadcast: session.broadcast) }
        .sheet(isPresented: $showingLink) { DeviceLinkView(link: link, companion: false) }
        .sheet(isPresented: $showingRemote) { RemoteSetup(bindings: session.remote) }
        .sheet(isPresented: $showingVoice) {
            VStack(alignment: .leading, spacing: 16) {
                Text("صوت القراءة العربية").font(.title2.bold())
                Text(voiceDescription).font(.headline)
                Picker("الصوت العربي", selection: $preferredVoice) {
                    Text("اختيار تلقائي").tag("")
                    ForEach(voices, id: \.identifier) { voice in
                        Text(voice.name + " · " + voice.language + " · " +
                             (voice.quality == .premium ? "ممتاز" : voice.quality == .enhanced ? "محسن" : "أساسي")).tag(voice.identifier)
                    }
                }.pickerStyle(.menu)
                 .onChange(of: preferredVoice) { _, _ in session.reader.stop(); updateVoice() }
                Text("لأفضل جودة، افتح الإعدادات ← تسهيلات الاستخدام ← VoiceOver ← النطق، ثم اختر العربية ونزّل صوتا محسنا أو ممتازا إن توفر. يكفي تنزيله مرة واحدة ويمكن إبقاء VoiceOver متوقفا.")
                Text("تعرض القائمة أسماء الأصوات العربية التي يتيحها النظام للتطبيق. قد يتوفر صوت Siri في إعدادات النظام فقط.").font(.footnote)
                Text("يمكنك تغيير الصوت في أي وقت. اضغط زر القراءة أو زر الريموت المخصص للإيقاف المؤقت والاستئناف.")
                Button("تم") { showingVoice = false }.buttonStyle(.borderedProminent)
            }.padding().environment(\.layoutDirection, .rightToLeft)
        }
    }
}

struct Panel: View {
    @ObservedObject var deck: Deck
    let notes: Deck
    let audience: Deck
    let title: String
    let symbol: String
    let commands: PassthroughSubject<RemoteAction, Never>
    let expand: () -> Void
    var reader: SlideReader? = nil
    @State private var picking = false
    @State private var savedSlides = false
    @State private var enteringLink = false
    @State private var link = ""
    private var formats: [UTType] {
        ["pptx", "ppsx", "pdf", "gslides"].compactMap { UTType(filenameExtension: $0) }
    }

    var body: some View {
        VStack(spacing: 5) {
            HStack {
                Label(title, systemImage: symbol).font(.headline)
                Spacer()
                Button(action: expand) {
                    Image(systemName: "arrow.up.left.and.arrow.down.right").frame(width: 44, height: 44)
                }.disabled(deck.image == nil).accessibilityLabel("ملء الشاشة: " + title)
                Menu {
                    Button("اختيار ملف") { picking = true }
                    Button("العروض المحفوظة") { savedSlides = true }
                    Button("رابط Google Slides") { link = ""; enteringLink = true }
                } label: { Image(systemName: "folder.badge.plus").frame(minWidth: 44, minHeight: 36) }
                    .accessibilityLabel("فتح عرض في " + title).disabled(deck.busy)
            }
            if let reader { ReadControl(reader: reader, deck: deck) }
            ZStack {
                Color.black
                if let image = deck.image {
                    Image(uiImage: image).resizable().scaledToFit()
                } else {
                    Text("اختر ملفا أو رابط عرض").font(.callout).foregroundStyle(.white)
                }
                if deck.busy {
                    VStack(spacing: 8) {
                        if let progress = deck.glassesProgress {
                            Text("تجهيز صور النظارة: \(Int(progress * 100))٪").font(.caption)
                            ProgressView(value: progress).frame(width: 140)
                        } else { ProgressView() }
                    }.foregroundStyle(.white).tint(.white).padding(10)
                     .background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 12))
                }
            }.clipShape(RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
            .modifier(JointSwipe(notes: notes, audience: audience))
            HStack {
                Text(deck.name).lineLimit(1)
                Spacer()
                Text(deck.count == 0 ? "—" : "\(deck.index + 1) / \(deck.count)").monospacedDigit()
            }.font(.caption)
            SlideNavigation(deck: deck, notes: notes, audience: audience)
        }.padding(8).frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
            .onReceive(commands) { action in
                guard !deck.busy else { return }
                switch (reader != nil, action) {
                case (true, .openNotes), (false, .openAudience): picking = true
                case (true, .linkNotes), (false, .linkAudience): link = ""; enteringLink = true
                default: break
                }
            }
            .sheet(isPresented: $savedSlides) { SavedSlidesView(deck: deck) }
            .fileImporter(isPresented: $picking, allowedContentTypes: formats) { result in
                switch result {
                case .success(let url): Task { await deck.replace(named: url.lastPathComponent) { try await Document.local(url) } }
                case .failure(let error): if (error as NSError).code != NSUserCancelledError { deck.error = error.localizedDescription }
                }
            }
            .alert("فتح Google Slides", isPresented: $enteringLink) {
                TextField("رابط المشاركة", text: $link).textInputAutocapitalization(.never).keyboardType(.URL)
                Button("فتح") { let url = link; Task { await deck.replace(named: "Google Slides") { try await Document.google(url) } } }
                Button("إلغاء", role: .cancel) {}
            } message: { Text("للعروض التي تسمح بالتنزيل عبر الرابط. يمكنك أيضا فتح نسخة PDF أو PPTX من الملفات.") }
            .alert("تعذر عرض الشريحة", isPresented: Binding(get: { deck.error != nil }, set: { if !$0 { deck.error = nil } })) {
                Button("حسنا") { deck.error = nil }
            } message: { Text(deck.error ?? "") }
    }
}

private struct JointSwipe: ViewModifier {
    let notes: Deck
    let audience: Deck

    func body(content: Content) -> some View {
        content.simultaneousGesture(DragGesture(minimumDistance: 24, coordinateSpace: .global)
            .onEnded { value in
                let dx = value.translation.width
                guard abs(dx) >= 45, abs(dx) > abs(value.translation.height) * 1.4 else { return }
                Task { await Deck.moveTogether(notes, audience, by: dx > 0 ? 1 : -1) }
            })
    }
}

private struct SlideNavigation: View {
    @ObservedObject var deck: Deck
    @ObservedObject var notes: Deck
    @ObservedObject var audience: Deck

    private func pair(_ delta: Int) -> some View {
        HStack(spacing: 5) {
            Button(delta > 0 ? "التالي" : "السابق") {
                Task { await deck.move(delta) }
            }.buttonStyle(.bordered).disabled(!deck.canMove(delta))
            Button(delta > 0 ? "التالي للجهتين" : "السابق للجهتين") {
                Task { await Deck.moveTogether(notes, audience, by: delta) }
            }.buttonStyle(.borderedProminent).tint(.blue)
             .disabled(!notes.canMove(delta) || !audience.canMove(delta))
        }
    }
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack { pair(-1); Spacer(minLength: 4); pair(1) }.fixedSize(horizontal: true, vertical: false)
            VStack(spacing: 2) { pair(-1); pair(1) }
        }.font(.subheadline)
    }
}

private struct ExpandedSlide: View {
    @ObservedObject var deck: Deck
    let notes: Deck
    let audience: Deck
    let reader: SlideReader?
    let close: () -> Void
    let previewGlasses: () -> Void
    @State private var controls = true

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let image = deck.image {
                Image(uiImage: image).resizable().scaledToFit()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .onTapGesture { controls.toggle() }
        .modifier(JointSwipe(notes: notes, audience: audience))
        .accessibilityAction(named: "إظهار أو إخفاء أدوات العرض") { controls.toggle() }
        .accessibilityAction(.escape, close)
        .overlay(alignment: .topTrailing) {
            if controls {
                Button("رجوع إلى القسمين", action: close)
                    .padding(8).background(.black.opacity(0.8), in: Capsule()).padding(8)
            }
        }
        .overlay(alignment: .bottom) {
            if controls {
                HStack {
                    Text(deck.count == 0 ? "—" : "\(deck.index + 1) / \(deck.count)").font(.caption.monospacedDigit())
                    if let reader { ReadControl(reader: reader, deck: deck) }
                }.padding(8).background(.black.opacity(0.8), in: Capsule())
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 4) {
                SlideNavigation(deck: deck, notes: notes, audience: audience).tint(.blue)
                Button(action: previewGlasses) {
                    Label("معاينة النظارة G2", systemImage: "eyeglasses")
                }.buttonStyle(.bordered)
            }
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity)
                .background(Color.black)
        }
        .foregroundStyle(.white).tint(.white)
    }
}


private enum GlassesSource: String, CaseIterable {
    case notes = "ملفي الخاص"
    case audience = "عرض الجمهور"
}

// Optional transport to the OpenEvenSdk iOS bridge on a separate trusted LAN device.
// It accepts PNGs at POST /image; the bridge handles the G2 BLE protocol and tiling.
// Do not follow redirects or send private slides to public IPs.
private final class GlassesNoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

@MainActor
private final class GlassesBridge: ObservableObject {
    @Published var source: GlassesSource = .notes
    @Published var mode: GlassesMode = .text
    @Published var host = ""
    @Published var enabled = false
    @Published private(set) var status = "غير متصل"
    private var pending: Data?
    private var worker: Task<Void, Never>?
    private var activeURL: URL?
    private let client: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 20
        return URLSession(configuration: config, delegate: GlassesNoRedirect(), delegateQueue: nil)
    }()

    private var endpoint: URL? {
        let address = host.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = address.split(separator: ".", omittingEmptySubsequences: false)
        let octets = parts.compactMap { UInt8($0) }
        guard parts.count == 4, octets.count == 4,
              zip(parts, octets).allSatisfy({ String($0.0) == String($0.1) }) else { return nil }
        guard octets[0] == 10 ||
            (octets[0] == 172 && (16...31).contains(octets[1])) ||
            (octets[0] == 192 && octets[1] == 168) else { return nil }
        return URL(string: "http://\(address):8080/image")
    }

    func start() -> Bool {
        guard let endpoint else {
            status = "أدخل عنوان IPv4 محليا صالحا للجهاز الوسيط."
            return false
        }
        activeURL = endpoint
        enabled = true
        status = "جاهز للإرسال إلى الوسيط"
        return true
    }

    func stop() {
        enabled = false
        activeURL = nil
        pending = nil
        worker?.cancel()
        status = "متوقف"
    }

    func enqueue(_ frame: Data) {
        guard enabled, activeURL != nil else { return }
        pending = frame
        // At most one request in flight and one newest waiting frame.
        guard worker == nil else { return }
        worker = Task { [weak self] in
            guard let self else { return }
            defer {
                self.worker = nil
                if self.enabled, let newest = self.pending { self.enqueue(newest) }
            }
            while !Task.isCancelled, self.enabled, let url = self.activeURL, let frame = self.pending {
                self.pending = nil
                self.status = "جار إرسال الصورة..."
                var request = URLRequest(url: url)
                request.httpMethod = "POST"
                request.setValue("image/png", forHTTPHeaderField: "Content-Type")
                request.httpBody = frame
                do {
                    let (_, response) = try await self.client.data(for: request)
                    guard !Task.isCancelled, self.enabled else { break }
                    guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                        throw SlideError("لم يقبل الوسيط الصورة.")
                    }
                    self.status = "استلم الوسيط الصورة"
                } catch {
                    if !Task.isCancelled {
                        self.enabled = false
                        self.activeURL = nil
                        self.pending = nil
                        self.status = "تعذر الإرسال: " + error.localizedDescription
                    }
                    break
                }
            }
        }
    }
}

private struct GlassesPreview: View {
    @ObservedObject var notes: Deck
    @ObservedObject var audience: Deck
    @ObservedObject var bridge: GlassesBridge
    let sendCurrent: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var index = 0
    @State private var part = 0
    private var deck: Deck { bridge.source == .notes ? notes : audience }
    private var partCount: Int { deck.glassesPartCount(at: index, mode: bridge.mode) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    Picker("مصدر العرض", selection: $bridge.source) {
                        ForEach(GlassesSource.allCases, id: \.self) { source in Text(source.rawValue).tag(source) }
                    }.pickerStyle(.segmented)
                     .disabled(bridge.enabled)
                    Picker("نمط التحويل", selection: $bridge.mode) {
                        ForEach(GlassesMode.allCases, id: \.self) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }.pickerStyle(.segmented)
                    Text(bridge.mode == .text ? "النص المستخرج فقط، دون الصور والخلفيات." : "صورة السلايد الأصلية بكامل عناصرها.")
                        .font(.caption)
                    ZStack {
                        Color.black
                        if let data = deck.glassesPNG(at: index, mode: bridge.mode, part: part),
                           let image = UIImage(data: data) {
                            Image(uiImage: image).resizable().interpolation(.none).scaledToFit()
                                .colorMultiply(Color(red: 0.48, green: 1, blue: 0.36))
                        } else {
                            Text("أضف ملفا لتجهيز صور النظارة").foregroundStyle(.white)
                        }
                    }.aspectRatio(2, contentMode: .fit).clipShape(RoundedRectangle(cornerRadius: 10))
                    Text("576 × 288 • 16 مستوى إضاءة • معاينة تقريبية").font(.caption)
                    if let warning = deck.glassesWarning(at: index, mode: bridge.mode) {
                        Text(warning).font(.footnote).foregroundStyle(.orange)
                    }
                    if partCount > 1 {
                        HStack {
                            Button("الجزء السابق") { part -= 1 }.disabled(part == 0)
                            Spacer()
                            Text("جزء \(part + 1) / \(partCount)").monospacedDigit()
                            Spacer()
                            Button("الجزء التالي") { part += 1 }.disabled(part + 1 >= partCount)
                        }.buttonStyle(.bordered)
                        if bridge.enabled && index == deck.index {
                            Button("إرسال هذا الجزء إلى النظارة") {
                                if let png = deck.glassesPNG(at: index, mode: bridge.mode, part: part) {
                                    bridge.enqueue(png)
                                }
                            }.buttonStyle(.bordered)
                        }
                    }
                    HStack {
                        Button("السابق") { index -= 1; part = 0 }.disabled(index <= 0)
                        Spacer()
                        Text(deck.glassesCount == 0 ? "—" : "\(index + 1) / \(deck.glassesCount)").monospacedDigit()
                        Spacer()
                        Button("التالي") { index += 1; part = 0 }.disabled(index + 1 >= deck.glassesCount)
                    }.buttonStyle(.bordered)
                    Button("العودة إلى الشريحة الحالية") { index = deck.index; part = 0 }
                        .disabled(deck.glassesCount == 0)
                    Text("التنقل هنا للمعاينة فقط ولا يغير شريحة الجمهور أو المحاضر.").font(.footnote)
                    Divider()
                    Text("الإرسال إلى G2 عبر وسيط محلي").font(.headline)
                    Text("شغّل OpenEvenSdk (g2-bridge) على جهاز آخر متصل بالنظارة وبشبكة Wi-Fi موثوقة. الاتصال المحلي غير مشفر وغير مصادق عليه. لا تستخدمه على شبكة عامة أو لشرائح سرية.").font(.footnote)
                    TextField("عنوان الجهاز الوسيط، مثال 192.168.1.42", text: $bridge.host)
                        .keyboardType(.decimalPad).textInputAutocapitalization(.never)
                        .textFieldStyle(.roundedBorder).disabled(bridge.enabled)
                    Button(bridge.enabled ? "إيقاف المزامنة" : "تشغيل المزامنة مع النظارة") {
                        if bridge.enabled { bridge.stop() }
                        else if bridge.start() { sendCurrent() }
                    }.buttonStyle(.borderedProminent)
                     .disabled(!bridge.enabled && deck.glassesCount == 0)
                    Text(bridge.status).font(.footnote)
                    Text("المزامنة تتبع الشريحة الفعلية في المصدر المختار وترسل الجزء الأول تلقائيا. يمكن إرسال الأجزاء الأخرى من معاينة الشريحة الحالية دون تغيير عرض الجمهور.").font(.caption)
                }.padding()
            }
            .navigationTitle("معاينة Even G2")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("تم") { dismiss() } } }
            .onAppear { index = deck.index; part = 0 }
            .onChange(of: bridge.source) { _, _ in index = deck.index; part = 0 }
            .onChange(of: bridge.mode) { _, _ in
                part = 0
                if bridge.enabled { sendCurrent() }
            }
            .onChange(of: deck.glassesRevision) { _, _ in index = deck.index; part = 0 }
        }.environment(\.layoutDirection, .rightToLeft)
    }
}
