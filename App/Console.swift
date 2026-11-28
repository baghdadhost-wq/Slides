import SwiftUI
import UniformTypeIdentifiers

struct Console: View {
    @ObservedObject var session: Session
    var body: some View {
        GeometryReader { proxy in
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Slides").font(.title2.bold())
                    Spacer()
                    Label(session.external.isEmpty ? "الشاشة غير متصلة" : "الشاشة متصلة", systemImage: "airplayvideo")
                        .font(.caption)
                }
                let layout = proxy.size.width > proxy.size.height ? AnyLayout(HStackLayout(spacing: 12)) : AnyLayout(VStackLayout(spacing: 12))
                layout {
                    Panel(deck: session.notes, title: "ملفي الخاص", symbol: "lock.fill")
                    Panel(deck: session.audience, title: "عرض الجمهور", symbol: "display")
                }
                Button {
                    session.blank.toggle()
                } label: {
                    Label(session.blank ? "استئناف عرض الجمهور" : "تعتيم شاشة الجمهور", systemImage: session.blank ? "play.fill" : "rectangle.fill")
                }.buttonStyle(.bordered)
            }.padding(12)
        }.environment(\.layoutDirection, .rightToLeft)
    }
}

struct Panel: View {
    @ObservedObject var deck: Deck
    let title: String
    let symbol: String
    @State private var picking = false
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
                Menu {
                    Button("اختيار ملف") { picking = true }
                    Button("رابط Google Slides") { link = ""; enteringLink = true }
                } label: { Image(systemName: "folder.badge.plus").frame(minWidth: 44, minHeight: 36) }
                    .accessibilityLabel("فتح عرض في " + title).disabled(deck.busy)
            }
            ZStack {
                Color.black
                if let image = deck.image {
                    Image(uiImage: image).resizable().scaledToFit()
                } else {
                    Text("اختر ملفا أو رابط عرض").font(.callout).foregroundStyle(.white)
                }
                if deck.busy { ProgressView().tint(.white).padding(10).background(.black.opacity(0.75), in: Capsule()) }
            }.clipShape(RoundedRectangle(cornerRadius: 8))
            HStack {
                Button { Task { await deck.move(-1) } } label: {
                    Image(systemName: "chevron.forward").frame(minWidth: 40, minHeight: 34)
                }.disabled(deck.index == 0 || deck.busy).accessibilityLabel("الشريحة السابقة")
                VStack(spacing: 1) {
                    if !deck.name.isEmpty { Text(deck.name).lineLimit(1).font(.caption2) }
                    Text(deck.count == 0 ? "—" : "شريحة \(deck.index + 1) من \(deck.count)").font(.caption.monospacedDigit())
                }.frame(maxWidth: .infinity)
                Button { Task { await deck.move(1) } } label: {
                    Image(systemName: "chevron.backward").frame(minWidth: 40, minHeight: 34)
                }.disabled(deck.index + 1 >= deck.count || deck.busy).accessibilityLabel("الشريحة التالية")
            }
        }.padding(8).frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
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
