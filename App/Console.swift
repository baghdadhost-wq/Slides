import SwiftUI
import UniformTypeIdentifiers
import Combine
import AVFoundation

private enum LocalPane: Hashable { case notes, audience }

struct Console: View {
    @State private var expanded: LocalPane?
    @ObservedObject var session: Session
    let commands: PassthroughSubject<RemoteAction, Never>
    @ObservedObject var link: DeviceLink
    @State private var showingBroadcast = false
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
                HStack {
                    Button {
                    session.blank.toggle()
                } label: {
                    Label(session.blank ? "استئناف عرض الجمهور" : "تعتيم شاشة الجمهور", systemImage: session.blank ? "play.fill" : "rectangle.fill")
                }.buttonStyle(.bordered)
                }
            }.padding(12)
             .allowsHitTesting(expanded == nil)
             .accessibilityHidden(expanded != nil)
             .overlay {
                 if let expanded {
                     ExpandedSlide(deck: expanded == .notes ? session.notes : session.audience,
                                   notes: session.notes, audience: session.audience,
                                   reader: expanded == .notes ? session.reader : nil,
                                   close: { self.expanded = nil })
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
                if deck.busy { ProgressView().tint(.white).padding(10).background(.black.opacity(0.75), in: Capsule()) }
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
            SlideNavigation(deck: deck, notes: notes, audience: audience)
                .tint(.blue)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity)
                .background(Color.black)
        }
        .foregroundStyle(.white).tint(.white)
    }
}
