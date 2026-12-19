import UniformTypeIdentifiers
import SwiftUI
import QuickLook
import Combine

struct SlidesHome: View {
    let commands: PassthroughSubject<RemoteAction, Never>
    @ObservedObject var link: DeviceLink
    private enum Choice { case slides, folders }
    @State private var choice: Choice?

    var body: some View {
        switch choice {
        case .slides:
            Console(session: .shared, commands: commands, link: link, home: {
                Session.shared.reader.stop()
                choice = nil
            })
        case .folders:
            NavigationStack {
                FolderBrowser(folder: ScanStorage.root)
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Button { choice = nil } label: { Label("الرئيسية", systemImage: "house") }
                        }
                    }
            }.environment(\.layoutDirection, .rightToLeft)
        case nil:
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text("اختر مساحة العمل").font(.largeTitle.bold()).padding(.bottom, 12)
                    tile("Slides", "عرض الشرائح والتحكم بشاشة الجمهور", "rectangle.on.rectangle", .indigo, .slides)
                    tile("My Folders", "مسح الوثائق وتنظيم الملفات", "folder.fill", .teal, .folders)
                }.padding(24).frame(maxWidth: 600).frame(maxWidth: .infinity)
            }.defaultScrollAnchor(.center)
             .background(Color(uiColor: .systemGroupedBackground))
             .environment(\.layoutDirection, .rightToLeft)
        }
    }

    private func tile(_ title: String, _ subtitle: String, _ symbol: String, _ color: Color, _ target: Choice) -> some View {
        Button { choice = target } label: {
            HStack(spacing: 16) {
                Image(systemName: symbol).font(.title).foregroundStyle(color)
                    .frame(width: 56, height: 56).background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 15))
                VStack(alignment: .leading, spacing: 6) {
                    Text(title).font(.title2.bold())
                    Text(subtitle).font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.forward").foregroundStyle(.secondary)
            }.padding(20).background(.background, in: RoundedRectangle(cornerRadius: 22))
        }.buttonStyle(.plain)
    }
}

private struct ExportedFolder: Identifiable {
    let id = UUID()
    let url: URL
}

private struct FolderBrowser: View {
    let folder: URL
    @State private var entries: [URL] = []
    @State private var creating = false
    @State private var name = ""
    @State private var scanning = false
    @State private var preview: URL?
    @State private var export: ExportedFolder?
    @State private var errorText: String?
    @State private var busy = false
    @State private var importing = false
    @State private var zipMode = false
    @State private var restoration: Task<URL, Error>?
    @State private var rename: URL?
    @State private var deleting: URL?
    @State private var tools: FolderAction?
    @State private var report: String?
    @State private var pendingReport: String?
    @State private var activity = ""
    @Environment(\.scenePhase) private var phase

    private func reload() {
        do {
            if folder == ScanStorage.root { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
            entries = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])
                .sorted { a,b in
                    if a.hasDirectoryPath != b.hasDirectoryPath { return a.hasDirectoryPath }
                    return a.lastPathComponent.localizedStandardCompare(b.lastPathComponent) == .orderedAscending
                }
        } catch { errorText = error.localizedDescription }
    }

    private func share(_ url: URL) {
        activity = "تحضير ZIP…"
        busy = true
        Task {
            defer { busy = false }
            do {
                let result = try await Task.detached { try ScanStorage.archive(url) }.value
                export = ExportedFolder(url: result)
            } catch { errorText = error.localizedDescription }
        }
    }

    private func restore(_ url: URL) {
        activity = "فتح الأرشيف…"
        busy = true
        let parent = folder
        let worker = Task.detached(priority: .userInitiated) {
            try ScanStorage.restoreZIP(url, into: parent) { index, total in
                DispatchQueue.main.async {
                    if restoration != nil { activity = "استيراد ZIP · \(index) من \(total)" }
                }
            }
        }
        restoration = worker
        Task { @MainActor in
            defer { busy = false; restoration = nil; reload() }
            do {
                let target = try await worker.value
                report = "تم استيراد المجلد «\(target.lastPathComponent)» بكامل تفرعاته."
            } catch is CancellationError {
                report = "ألغي الاستيراد ولم تتغير ملفاتك."
            } catch { errorText = error.localizedDescription }
        }
    }

    private func receive(_ urls: [URL]) {
        busy = true
        activity = "استيراد PDF…"
        let parent = folder
        Task {
            let message = await Task.detached {
                var failed = [String]()
                for url in urls {
                    do { _ = try ScanStorage.importPDF(url, into: parent) }
                    catch { failed.append(url.lastPathComponent + " — " + error.localizedDescription) }
                }
                return "تم استيراد \(urls.count - failed.count) من \(urls.count)" + (failed.isEmpty ? "" : "\n" + failed.prefix(5).joined(separator: "\n"))
            }.value
            busy = false
            reload()
            report = message
        }
    }

    @ViewBuilder private func actions(_ url: URL) -> some View {
        Button("إعادة تسمية", systemImage: "pencil") {
            name = url.hasDirectoryPath ? url.lastPathComponent : url.deletingPathExtension().lastPathComponent
            rename = url
        }
        Button("نقل", systemImage: "folder") { tools = .move(url) }
        if url.hasDirectoryPath {
            Button("ضغط ملفات PDF داخله") { tools = .compress(url, nil) }
            Button("تصدير ZIP") { share(url) }
        } else if url.pathExtension.lowercased() == "pdf" {
            Button("ضغط PDF") { tools = .compress(folder, url) }
        }
        Button("حذف", systemImage: "trash", role: .destructive) { deleting = url }
    }

    private var browser: some View {
        List {
            Section {
                Button("استيراد PDF", systemImage: "square.and.arrow.down") { zipMode = false; importing = true }
                Button("استيراد ZIP بكامل المجلدات", systemImage: "doc.zipper") { zipMode = true; importing = true }
                Button("دمج ملفات PDF", systemImage: "doc.on.doc") { tools = .merge(folder) }
                Button(folder == ScanStorage.root ? "ضغط كل ملفات PDF" : "ضغط ملفات PDF في هذا المجلد",
                       systemImage: "arrow.down.right.and.arrow.up.left") { tools = .compress(folder, nil) }
            } footer: { Text("اضغط مطولا على الملف أو المجلد لإعادة التسمية أو النقل أو الحذف.") }
            if entries.isEmpty {
                ContentUnavailableView("المجلد فارغ", systemImage: "folder", description: Text("أنشئ مجلدا أو أضف وثيقة من الكاميرا أو الصور أو الملفات."))
                    .listRowBackground(Color.clear)
            }
            ForEach(entries, id: \.self) { url in
                if url.hasDirectoryPath {
                    NavigationLink {
                        FolderBrowser(folder: url)
                    } label: {
                        Label(url.lastPathComponent, systemImage: "folder.fill")
                    }.contextMenu { actions(url) }
                } else {
                    HStack {
                        Button { preview = url } label: {
                            Label(url.lastPathComponent, systemImage: url.pathExtension.lowercased() == "pdf" ? "doc.richtext" : "photo")
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }.buttonStyle(.plain)
                        ShareLink(item: url).labelStyle(.iconOnly).buttonStyle(.borderless)
                        Menu { actions(url) } label: { Image(systemName: "ellipsis.circle") }.buttonStyle(.borderless)
                    }.contextMenu { actions(url) }
                }
            }
        }
        .navigationTitle(folder.lastPathComponent)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { share(folder) } label: { Label("تصدير المجلد ZIP", systemImage: "square.and.arrow.up") }
            }
            ToolbarItemGroup(placement: .bottomBar) {
                Button { name = ""; creating = true } label: { Label("مجلد جديد", systemImage: "folder.badge.plus") }
                Spacer()
                Button { scanning = true } label: { Label("وثيقة جديدة", systemImage: "doc.viewfinder") }.buttonStyle(.borderedProminent)
            }
        }
        .disabled(busy)
        .overlay { if busy { VStack(spacing: 12) {
                ProgressView(activity)
                if let restoration { Button("إلغاء الاستيراد") { restoration.cancel() } }
            }.padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16)) } }
    }

    var body: some View {
        browser
        .fileImporter(isPresented: $importing, allowedContentTypes: zipMode ? [.zip] : [.pdf], allowsMultipleSelection: !zipMode) { result in
            do {
                let urls = try result.get()
                if zipMode {
                    if let url = urls.first { restore(url) }
                } else { receive(urls) }
            }
            catch { errorText = error.localizedDescription }
        }
        .sheet(item: $tools, onDismiss: {
            reload()
            report = pendingReport
            pendingReport = nil
        }) { action in
            FolderTools(action: action) { message in
                pendingReport = message
                tools = nil
            }
        }
        .alert("إعادة تسمية", isPresented: Binding(get: { rename != nil }, set: { if !$0 { rename = nil } }), presenting: rename) { url in
            TextField("الاسم", text: $name)
            Button("حفظ") {
                do { try ScanStorage.relocate(url, to: folder, name: name); reload() }
                catch { errorText = error.localizedDescription }
            }
            Button("إلغاء", role: .cancel) {}
        }
        .alert("تأكيد الحذف", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { url in
            Button("حذف نهائيا", role: .destructive) {
                do { try ScanStorage.remove(url); reload() }
                catch { errorText = error.localizedDescription }
            }
            Button("إلغاء", role: .cancel) {}
        } message: { url in
            Text(url.hasDirectoryPath ? "سيحذف المجلد «\(url.lastPathComponent)» وكل محتوياته نهائيا." : "سيحذف «\(url.lastPathComponent)» نهائيا.")
        }
        .alert("نتيجة العملية", isPresented: Binding(get: { report != nil }, set: { if !$0 { report = nil } })) {
            Button("حسنا") {}
        } message: { Text(report ?? "") }
        .onAppear(perform: reload)
        .onChange(of: phase) { _, phase in if phase == .active { reload() } }
        .quickLookPreview($preview)
        .fullScreenCover(isPresented: $scanning, onDismiss: reload) { ScanEditor(folder: folder) }
        .sheet(item: $export) { item in
            VStack(spacing: 24) {
                Image(systemName: "doc.zipper").font(.largeTitle)
                Text(item.url.lastPathComponent)
                ShareLink(item: item.url) { Label("حفظ أو مشاركة ZIP", systemImage: "square.and.arrow.up") }.buttonStyle(.borderedProminent)
            }.presentationDetents([.medium])
        }
        .alert("مجلد جديد", isPresented: $creating) {
            TextField("اسم المجلد", text: $name)
            Button("إنشاء") {
                do {
                    let url = try ScanStorage.destination(in: folder, name: name)
                    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
                    reload()
                } catch { errorText = error.localizedDescription }
            }
            Button("إلغاء", role: .cancel) {}
        }
        .alert("تعذر إتمام العملية", isPresented: Binding(get: { errorText != nil }, set: { if !$0 { errorText = nil } })) {
            Button("حسنا") {}
        } message: { Text(errorText ?? "") }
    }
}

private enum FolderAction: Identifiable {
    case move(URL), merge(URL), compress(URL, URL?)
    var id: String { String(describing: self) }
}

private struct FolderTools: View {
    let action: FolderAction
    let finish: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var files: [URL] = []
    @State private var chosen: [URL] = []
    @State private var options = PDFSettings()
    @State private var recursive = true
    @State private var name = "ملف مدمج"
    @State private var status = ""
    @State private var issue: String?
    @State private var job: Task<String, Error>?
    @State private var preset = 1

    var body: some View {
        NavigationStack {
            Form {
                switch action {
                case .move(let item):
                    Section("نقل " + item.lastPathComponent + " إلى") {
                        ForEach(files, id: \.self) { folder in
                            Button(relative(folder, to: ScanStorage.root)) {
                                run("نقل…") {
                                    try ScanStorage.relocate(item, to: folder)
                                    return "تم النقل إلى " + folder.lastPathComponent
                                }
                            }
                        }
                        if files.isEmpty { Text("أنشئ مجلدا آخر أولا.") }
                    }
                case .merge(let folder):
                    Section("اسم الملف الجديد") { TextField("الاسم", text: $name) }
                    Section("اختر الملفات بالترتيب المطلوب · \(chosen.count)") {
                        selection(folder)
                    }
                    Button("دمج الملفات المختارة") {
                        let input = chosen, title = name
                        run("دمج الملفات…") {
                            let target = try ScanStorage.destination(in: folder, name: title, suffix: "pdf")
                            try ScanStorage.mergePDF(input, to: target)
                            return "تم حفظ " + target.lastPathComponent
                        }
                    }.disabled(chosen.count < 2)
                case .compress(let folder, let single):
                    settings
                    Section("ملفات الضغط · \(chosen.count)") {
                        if let single { Text(single.lastPathComponent) }
                        else {
                            Toggle("تضمين المجلدات الفرعية", isOn: $recursive)
                            Button(chosen.count == files.count ? "إلغاء تحديد الكل" : "تحديد الكل") {
                                chosen = chosen.count == files.count ? [] : files
                            }
                            selection(folder)
                        }
                    }
                    Section {
                        Button("ضغط \(chosen.count) وحفظ نسخ جديدة") {
                            let input = chosen, settings = options
                            let progress: @Sendable (String) -> Void = { message in
                                DispatchQueue.main.async { if job != nil { status = message } }
                            }
                            run("تحضير الضغط…") {
                                try ScanStorage.compressGroup(input, under: folder, options: settings, progress: progress)
                            }
                        }.disabled(chosen.isEmpty)
                    } footer: {
                        Text("تحفظ النسخ في \(folder.lastPathComponent) وتبقى الأصول كما هي. يتحول النص إلى صورة ويفقد البحث والنسخ. راجع الأختام والنص الباهت قبل حذف الأصل. يتخطى الاختيار التلقائي مجلدات نتائج الضغط السابقة.")
                    }
                }
            }
            .disabled(!status.isEmpty)
            .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("إغلاق") { dismiss() }.disabled(!status.isEmpty)
                }
            }
            .overlay {
                if !status.isEmpty {
                    VStack(spacing: 15) {
                        ProgressView()
                        Text(status)
                        if let job {
                            Button("إيقاف") { job.cancel() }
                            Text("تبقى النسخ المكتملة محفوظة.").font(.caption)
                        }
                    }.padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
                }
            }
            .interactiveDismissDisabled(!status.isEmpty)
            .task(id: recursive) { await loadFiles() }
            .alert("تعذر إتمام العملية", isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) {
                Button("حسنا") {}
            } message: { Text(issue ?? "") }
        }.environment(\.layoutDirection, .rightToLeft)
    }

    private var title: String {
        switch action {
        case .move: return "اختيار الوجهة"
        case .merge: return "دمج PDF"
        case .compress: return "ضغط PDF"
        }
    }

    private var settings: some View {
        Section {
            Picker("الضغط", selection: $preset) {
                Text("خفيف").tag(0)
                Text("متوازن").tag(1)
                Text("قوي").tag(2)
                Text("مخصص").tag(3)
            }.pickerStyle(.segmented)
            .onChange(of: preset) { _, value in
                if value < 3 {
                    options.dpi = [240,150,96][value]
                    options.quality = [0.87,0.68,0.40][value]
                }
            }
            Picker("الألوان", selection: $options.tone) {
                ForEach(PDFTone.allCases, id: \.self) { tone in Text(tone.rawValue).tag(tone) }
            }.pickerStyle(.segmented)
            Picker("الدقة", selection: $options.dpi) {
                ForEach([72,96,120,150,200,240,300,400], id: \.self) { n in Text("\(n) DPI").tag(n) }
            }.onChange(of: options.dpi) { _, v in
                if preset < 3 && [240,150,96][preset] != v { preset = 3 }
            }
            if options.tone == .mono {
                Text("عتبة الأسود \(Int(options.threshold))")
                Slider(value: $options.threshold, in: 60...245, step: 1)
            } else {
                Text("جودة الصورة \(Int((options.quality*100).rounded()))%")
                Slider(value: $options.quality, in: 0.1...1, step: 0.01) { editing in
                    if editing { preset = 3 }
                }
            }
        } header: { Text("إعدادات النسخة") }
          footer: { Text("تخفض الدقة تلقائيا للصفحات الكبيرة جدا لحماية ذاكرة الجهاز.") }
    }

    @ViewBuilder private func selection(_ parent: URL) -> some View {
        if files.isEmpty { Text("لا توجد ملفات PDF متاحة هنا.") }
        ForEach(files, id: \.self) { file in
            Button {
                if let i = chosen.firstIndex(of: file) { chosen.remove(at: i) }
                else { chosen.append(file) }
            } label: {
                HStack {
                    if let index = chosen.firstIndex(of: file) {
                        Text("\(index+1)").bold().foregroundStyle(.teal)
                    } else { Image(systemName: "circle").foregroundStyle(.secondary) }
                    Text(relative(file, to: parent)).foregroundStyle(.primary)
                }
            }
        }
    }

    private func relative(_ url: URL, to folder: URL) -> String {
        let parts = url.pathComponents.dropFirst(folder.pathComponents.count)
        return parts.isEmpty ? "My Folders" : parts.joined(separator: " / ")
    }

    @MainActor private func loadFiles() async {
        status = "قراءة المجلد…"
        defer { status = "" }
        let mode = action, deep = recursive
        do {
            files = try await Task.detached { () throws -> [URL] in
                switch mode {
                case .move(let item):
                    let root = ScanStorage.root
                    let folders = [root] + (try ScanStorage.list(root, directories: true))
                    return folders.filter { !ScanStorage.inside($0, item) && $0.standardizedFileURL.path != item.deletingLastPathComponent().standardizedFileURL.path }
                case .merge(let folder): return try ScanStorage.list(folder)
                case .compress(let folder, let single):
                    if let single { return [single] }
                    return try ScanStorage.list(folder, recursive: deep, skipOutputs: true)
                }
            }.value
            if case .compress = mode { chosen = files }
        } catch { issue = error.localizedDescription }
    }

    private func run(_ message: String, _ work: @escaping @Sendable () throws -> String) {
        status = message
        let worker = Task.detached(priority: .userInitiated, operation: work)
        job = worker
        Task { @MainActor in
            defer { job = nil; status = "" }
            do { finish(try await worker.value) }
            catch is CancellationError { finish("تم الإيقاف. بقيت النسخ المكتملة محفوظة.") }
            catch { issue = error.localizedDescription }
        }
    }
}
