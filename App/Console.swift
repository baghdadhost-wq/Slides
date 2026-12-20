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
    let home: () -> Void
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
            Label(session.blank ? "استئناف العرض" : "تعتيم الجمهور",
                  systemImage: session.blank ? "play.fill" : "eye.slash.fill")
        }.buttonStyle(.bordered)
    }

    private var glassesButton: some View {
        Button { showingGlasses = true } label: {
            Label("نظارة G2", systemImage: "eyeglasses")
        }.buttonStyle(.bordered)
    }

    private func sendCurrentGlasses() {
        let deck = glasses.source == .notes ? session.notes : session.audience
        if let png = deck.glassesPNG(at: deck.index, mode: glasses.mode) { glasses.enqueue(png) }
    }

    var body: some View {
        GeometryReader { proxy in
            let compact = proxy.size.height < 490
            VStack(alignment: .leading, spacing: compact ? 4 : 9) {
                HStack(spacing: 5) {
                    Button(action: home) { Image(systemName: "house.fill").frame(width: 40,height: 40) }
                        .accessibilityLabel("الرئيسية")
                    if proxy.size.width > 520 {
                        Text("Slides").font(.system(.title2,design: .rounded,weight: .bold))
                        Spacer()
                    }
                    Button { updateVoice(); showingVoice = true } label: {
                        Image(systemName: "waveform").frame(width: 40,height: 40)
                    }.accessibilityLabel("إعداد صوت القراءة")
                    Button { showingRemote = true } label: {
                        Image(systemName: "keyboard").frame(width: 40,height: 40)
                    }.accessibilityLabel("تخصيص أزرار الريموت")
                    Button { showingLink = true } label: {
                        Image(systemName: "iphone.radiowaves.left.and.right").frame(width: 40,height: 40)
                    }.accessibilityLabel("ربط جهاز ثان")
                    if proxy.size.width <= 520 { Spacer(minLength: 2) }
                    Button { showingBroadcast = true } label: {
                        Label("بث الجمهور", systemImage: "airplayvideo").font(.subheadline.bold())
                            .lineLimit(1).minimumScaleFactor(0.75)
                            .padding(.horizontal,14).frame(height: 38)
                            .background(Studio.violet.gradient,in: Capsule())
                    }
                }.foregroundStyle(.white).buttonStyle(StudioPress())
                let layout = proxy.size.width > proxy.size.height ? AnyLayout(HStackLayout(spacing: 12)) : AnyLayout(VStackLayout(spacing: 12))
                layout {
                    Panel(deck: session.notes, notes: session.notes, audience: session.audience, title: "ملفي الخاص", symbol: "lock.fill", commands: commands, expand: { expanded = .notes }, reader: session.reader)
                    Panel(deck: session.audience, notes: session.notes, audience: session.audience, title: "عرض الجمهور", symbol: "display", commands: commands, expand: { expanded = .audience })
                }
                HStack(spacing: 8) {
                    blankButton.tint(session.blank ? Color.orange : Studio.mint)
                    glassesButton.tint(Studio.lavender)
                }.font(.subheadline.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.7)
                    .frame(maxWidth: .infinity)
            }.padding(.horizontal, compact ? 8 : 12).padding(.vertical, compact ? 3 : 8)
             .background(Studio.night.ignoresSafeArea())
             .environment(\.colorScheme, .dark)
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

    private var accent: Color { reader == nil ? Studio.mint : Studio.lavender }

    @ViewBuilder private var sources: some View {
        Button("اختيار ملف", systemImage: "folder") { picking = true }
        Button("العروض المحفوظة", systemImage: "bookmark") { savedSlides = true }
        Button("رابط Google Slides", systemImage: "link") { link = ""; enteringLink = true }
    }

    private var placeholder: some View {
        Menu { sources } label: {
            VStack(spacing: 7) {
                ViewThatFits(in: .vertical) {
                    VStack(spacing: 9) {
                        Image(systemName: reader == nil ? "rectangle.on.rectangle" : "doc.text")
                            .font(.system(size: 27,weight: .medium))
                            .frame(width: 58,height: 58).background(accent.opacity(0.12),in: Circle())
                        Text(reader == nil ? "اختر ما يشاهده الجمهور" : "أضف ملاحظاتك الخاصة")
                            .font(.headline).foregroundStyle(.white)
                    }.fixedSize(horizontal: false,vertical: true)
                    Color.clear.frame(height: 0)
                }
                Label("فتح عرض",systemImage: "plus").font(.subheadline.bold())
                    .padding(.horizontal,16).padding(.vertical,8).background(accent.opacity(0.14),in: Capsule())
            }.foregroundStyle(accent)
                .frame(maxWidth: .infinity,maxHeight: .infinity).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    var body: some View {
        VStack(spacing: 5) {
            HStack(spacing: 4) {
                Label(title, systemImage: symbol).font(.subheadline.bold()).foregroundStyle(accent)
                    .lineLimit(1).minimumScaleFactor(0.7)
                Spacer(minLength: 2)
                if let reader {
                    ReadControl(reader: reader, deck: deck).labelStyle(.iconOnly)
                        .tint(accent).accessibilityHint("اقرأ الشريحة الخاصة أو أوقف القراءة")
                }
                Button(action: expand) {
                    Image(systemName: "arrow.up.left.and.arrow.down.right").frame(width: 38, height: 40)
                }.disabled(deck.image == nil).accessibilityLabel("ملء الشاشة: " + title)
                Menu { sources } label: {
                    Image(systemName: "folder.badge.plus").frame(width: 38,height: 40)
                }.accessibilityLabel("فتح عرض في " + title).disabled(deck.busy)
            }.tint(accent)
            ZStack {
                if let image = deck.image {
                    Color.black
                    Image(uiImage: image).resizable().scaledToFit()
                } else {
                    LinearGradient(colors: [accent.opacity(0.12),Studio.night], startPoint: .topLeading,endPoint: .bottomTrailing)
                    if !deck.busy { placeholder }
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
            if deck.count > 0 {
                HStack(spacing: 10) {
                    Text(deck.name).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                    ProgressView(value: Double(deck.index + 1), total: Double(deck.count))
                        .tint(accent).frame(maxWidth: 96)
                    Text("\(deck.index + 1) / \(deck.count)").monospacedDigit()
                        .environment(\.layoutDirection,.leftToRight)
                }.font(.caption).foregroundStyle(.secondary)
                SlideNavigation(deck: deck, notes: notes, audience: audience)
            }
        }.padding(.horizontal,9).padding(.top,2).padding(.bottom,9)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Studio.panel, in: RoundedRectangle(cornerRadius: 19))
            .overlay { RoundedRectangle(cornerRadius: 19).strokeBorder(accent.opacity(0.18)).allowsHitTesting(false) }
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

    private func step(_ delta: Int, both: Bool) -> some View {
        let title = delta > 0 ? (both ? "التالي للجهتين" : "التالي") : (both ? "السابق للجهتين" : "السابق")
        let enabled = both ? notes.canMove(delta) && audience.canMove(delta) : deck.canMove(delta)
        return Button {
            Task {
                if both { await Deck.moveTogether(notes, audience, by: delta) }
                else { await deck.move(delta) }
            }
        } label: {
            VStack(spacing: 3) {
                Image(systemName: delta > 0 ? (both ? "chevron.forward.2" : "chevron.forward") : (both ? "chevron.backward.2" : "chevron.backward"))
                    .font(.subheadline.bold())
                Text(title).font(.caption.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.65)
            }.frame(maxWidth: .infinity,minHeight: 46)
                .foregroundStyle(.white)
                .background(both ? Studio.violet : Color.white.opacity(0.11),in: RoundedRectangle(cornerRadius: 11))
                .opacity(enabled ? 1 : 0.46)
        }.buttonStyle(StudioPress()).disabled(!enabled).accessibilityLabel(title)
    }

    var body: some View {
        HStack(spacing: 5) {
            step(-1,both: true)
            step(-1,both: false)
            step(1,both: false)
            step(1,both: true)
        }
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
                SlideNavigation(deck: deck, notes: notes, audience: audience).padding(.horizontal, 12)
                Button(action: previewGlasses) {
                    Label("نظارة G2", systemImage: "eyeglasses")
                }.buttonStyle(.bordered)
            }
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity)
                .background(Studio.night)
        }
        .foregroundStyle(.white).tint(Studio.lavender)
    }
}


private enum GlassesSource: String, CaseIterable {
    case notes = "ملفي الخاص"
    case audience = "عرض الجمهور"
}

// Direct Bluetooth transport: no server, HTTP, Wi-Fi or companion app.
@MainActor
private final class GlassesBridge: ObservableObject {
    @Published var source: GlassesSource = .notes
    @Published var mode: GlassesMode = .text
    @Published private(set) var enabled = false
    @Published private(set) var status = "غير متصل"
    private var connection: G2Connection?
    private var observation: AnyCancellable?
    private var newest: Data?
    private var pending: Data?
    private var worker: Task<Void, Never>?
    private var generation = UUID()

    func start() -> Bool {
        guard !enabled else { return true }
        generation = UUID()
        let token = generation
        let g2 = G2Connection()
        connection = g2
        enabled = true
        status = "جار البحث عن النظارة..."
        observation = g2.$status.sink { [weak self, weak g2] value in
            Task { @MainActor in
                guard let self, let g2, self.generation == token, self.enabled else { return }
                switch value {
                case .scanning: self.status = "جار البحث عن G2..."
                case .connecting: self.status = "جار ربط جانبي النظارة..."
                case .authenticating: self.status = "جار تهيئة الاتصال..."
                case .ready:
                    self.status = "النظارة متصلة"
                    self.pending = self.newest
                    self.drain()
                case .error:
                    self.stop()
                    self.status = "تعذر الاتصال: " + g2.detail
                case .disconnected:
                    self.status = "الاتصال منقطع"
                }
            }
        }
        g2.connect()
        return true
    }

    func stop() {
        generation = UUID()
        enabled = false
        observation?.cancel()
        observation = nil
        newest = nil
        pending = nil
        worker?.cancel()
        worker = nil
        connection?.disconnect()
        connection = nil
        status = "متوقف"
    }

    func enqueue(_ frame: Data) {
        guard enabled else { return }
        newest = frame
        pending = frame
        drain()
    }

    private func drain() {
        guard enabled, worker == nil, let g2 = connection, g2.status == .ready else { return }
        let token = generation
        worker = Task { [weak self, weak g2] in
            guard let self, let g2 else { return }
            defer {
                if self.generation == token {
                    self.worker = nil
                    if self.pending != nil { self.drain() }
                }
            }
            while !Task.isCancelled, self.generation == token,
                  self.enabled, g2.status == .ready, let frame = self.pending {
                self.pending = nil
                guard let image = UIImage(data: frame)?.cgImage,
                      image.width == 576, image.height == 288 else {
                    self.status = "صورة النظارة غير صالحة"
                    continue
                }
                self.status = "جار إرسال الصورة عبر Bluetooth..."
                await g2.displayComponent { context in
                    context.draw(image, in: CGRect(x: 0, y: 0, width: 576, height: 288))
                }
                guard !Task.isCancelled, self.generation == token, self.enabled else { return }
                if g2.status != .ready {
                    self.pending = self.newest
                    break
                }
                self.status = g2.lastImageTransferOK
                    ? "اكتمل نقل الصورة (تحقق من عرضها على النظارة)"
                    : "تعذر نقل الصورة. أعد المحاولة أو الاتصال."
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
                    Text("اتصال مباشر بنظارة G2").font(.headline)
                    Text("أيقظ النظارة وأغلق تطبيق Even الرسمي إذا كان متصلا بها. اجعل زوج G2 واحدا فقط قريبا ومتاحا للاتصال. لا تحتاج إلى Wi-Fi أو جهاز وسيط. الاتصال غير رسمي وتجريبي.").font(.footnote)
                    Button(bridge.enabled ? "قطع الاتصال بالنظارة" : "بحث واتصال مباشر عبر Bluetooth") {
                        if bridge.enabled { bridge.stop() }
                        else if bridge.start() { sendCurrent() }
                    }.buttonStyle(.borderedProminent)
                     .disabled(!bridge.enabled && deck.glassesCount == 0)
                    Text(bridge.status).font(.footnote)
                    if bridge.enabled {
                        Button("إعادة إرسال الشريحة الحالية", action: sendCurrent)
                            .buttonStyle(.bordered).disabled(deck.glassesCount == 0)
                    }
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
