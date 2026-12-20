import SwiftUI

struct DeviceLinkView: View {
    @ObservedObject var link: DeviceLink
    let companion: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var radio = DeviceLink.Radio.wifi
    @State private var code = ""
    @State private var editing = false
    @State private var showingPhysical = false
    @AppStorage("Slides.RemotePanel.v1") private var layout = "audienceNext,audiencePrevious,read,blank,notesNext,notesPrevious"
    @AppStorage("Slides.didAddJointAdvance") private var didAddJointAdvance = false
    @AppStorage("Slides.didAddJointPrevious") private var addedPrevious = false
    private var buttons: [RemoteAction] {
        layout.split(separator: ",").compactMap { RemoteAction(rawValue: String($0)) }
    }
    private func save(_ items: [RemoteAction]) { layout = items.map(\.rawValue).joined(separator: ",") }
    private var digits: String { code.compactMap(\.wholeNumberValue).map(String.init).joined() }
    private func icon(_ action: RemoteAction) -> String {
        switch action {
        case .bothNext: return "chevron.forward.2"
        case .bothPrevious: return "chevron.backward.2"
        case .audienceNext, .notesNext: return "arrow.forward"
        case .audiencePrevious, .notesPrevious: return "arrow.backward"
        case .read: return "speaker.wave.2.fill"
        case .blank: return "eye.slash.fill"
        case .expandNotes, .expandAudience: return "arrow.up.left.and.arrow.down.right"
        default: return "rectangle.on.rectangle"
        }
    }

    var body: some View {
        NavigationStack {
            List {
                HStack(spacing: 16) {
                    Image(systemName: link.connected ? "checkmark.circle.fill" : "iphone.radiowaves.left.and.right")
                        .font(.largeTitle).foregroundStyle(link.connected ? Studio.mint : .white)
                        .frame(width: 60,height: 60).background(.white.opacity(0.14),in: Circle())
                    VStack(alignment: .leading,spacing: 6) {
                        Text(link.connected ? "متصل" : (link.mode == .idle ? "ربط الأجهزة" : "بانتظار الاتصال")).font(.title3.bold())
                        Text(link.status.isEmpty ? "اختر طريقة الاتصال لبدء التحكم بالعرض." : link.status)
                            .font(.subheadline).foregroundStyle(.white.opacity(0.9))
                    }
                }.foregroundStyle(.white).padding(.vertical,12).listRowBackground(Studio.ink(true))
                if link.mode == .idle {
                    Picker("طريقة الاتصال", selection: $radio) {
                        ForEach(DeviceLink.Radio.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.pickerStyle(.segmented)
                    if !companion {
                        Button("السماح لجهاز آخر بالتحكم") { link.start(.host, radio: radio) }
                    }
                    Button(companion ? "البحث عن جهاز العرض" : "استخدام هذا الجهاز كجهاز تحكم") {
                        code = ""; link.start(.remote, radio: radio)
                    }
                } else if link.mode == .host {
                    if !link.connected {
                        Section("رمز الاقتران") {
                            Text(link.pin).font(.largeTitle.monospacedDigit()).textSelection(.enabled)
                            Text("أدخل الرمز في Slides Remote على الجهاز الثاني واختر جهاز العرض.")
                        }
                    } else {
                        Button("العودة إلى العرض والتحكم من الجهاز الثاني") { dismiss() }
                    }
                } else if !link.connected {
                    Section("الاتصال بجهاز العرض") {
                        TextField("رمز الاقتران من 6 أرقام", text: $code).keyboardType(.numberPad)
                        ForEach(link.hosts.keys.sorted(), id: \.self) { id in
                            Button(link.hosts[id] ?? "Slides") { link.connect(id, pin: digits) }
                                .disabled(digits.count != 6 || link.busy)
                        }
                        if link.hosts.isEmpty { Text("افتح استقبال التحكم على الجهاز الرئيسي واختر طريقة الاتصال نفسها.").foregroundStyle(.secondary) }
                    }
                }
                if link.mode == .remote && link.connected {
                    Section("لوحة التحكم") {
                        if editing {
                            ForEach(Array(buttons.enumerated()), id: \.offset) { index, action in
                                HStack {
                                    Menu(action.title) {
                                        ForEach(RemoteAction.allCases, id: \.self) { choice in
                                            Button(choice.title) { var next = buttons; next[index] = choice; save(next) }
                                        }
                                    }
                                    Spacer()
                                    Button(role: .destructive) { var next = buttons; next.remove(at: index); save(next) } label: { Image(systemName: "trash") }
                                        .buttonStyle(.borderless)
                                }
                            }
                            Menu("إضافة زر") {
                                ForEach(RemoteAction.allCases, id: \.self) { action in Button(action.title) { save(buttons + [action]) } }
                            }
                        } else {
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 125),spacing: 10)],spacing: 10) {
                                ForEach(Array(buttons.enumerated()), id: \.offset) { _, action in
                                    Button { link.send(action) } label: {
                                        VStack(spacing: 9) {
                                            Image(systemName: icon(action)).font(.title2.bold())
                                            Text(action.title).font(.subheadline.bold()).multilineTextAlignment(.center)
                                        }.foregroundStyle(.white).padding(6).frame(maxWidth: .infinity,minHeight: 90)
                                            .background(Studio.ink(action != .notesNext && action != .notesPrevious && action != .read),in: RoundedRectangle(cornerRadius: 18))
                                    }.buttonStyle(StudioPress()).disabled(link.busy)
                                }
                            }.padding(.vertical,6).listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
                        }
                        Button(editing ? "حفظ الأزرار" : "تخصيص الأزرار") { editing.toggle() }
                    }
                }
                if companion || link.mode == .remote {
                    Section("الأزرار الفعلية") {
                        Text("للتحكم بعد قفل الشاشة، اتصل أولا عبر Bluetooth ثم شغّل اختصار إرسال أمر عرض من زر الإجراءات على آيفون يدعمه.").font(.footnote)
                        Button("تخصيص أزرار لوحة المفاتيح أو يد التحكم") { link.editingPhysicalControls = true; showingPhysical = true }
                        Text("على الآيفون، أنشئ اختصارا بإجراء «إرسال أمر عرض» من Slides Remote واختر وظيفته. اربط الاختصار بزر الإجراءات إذا كان جهازك يدعمه، أو بالنقر الخلفي من إعدادات تسهيلات الاستخدام.")
                            .font(.footnote)
                    }
                }
                if link.mode != .idle {
                    Button("إنهاء الاتصال", role: .destructive) { link.stop(); editing = false }
                }
            }
            .sheet(isPresented: $showingPhysical, onDismiss: { link.editingPhysicalControls = false }) { RemoteSetup(bindings: Session.shared.remote) }
            .navigationTitle(companion ? "Slides Remote" : "ربط جهاز ثان")
            .toolbar { if !companion { Button("تم") { dismiss() } } }
        }.onAppear {
            if !didAddJointAdvance {
                if !buttons.contains(.bothNext) { save([.bothNext] + buttons) }
                didAddJointAdvance = true
            }
            if !addedPrevious {
                var next = buttons
                if !next.contains(.bothPrevious) { next.insert(.bothPrevious, at: next.firstIndex(of: .bothNext) ?? 0); save(next) }
                addedPrevious = true
            }
        }.environment(\.layoutDirection, .rightToLeft)
    }
}