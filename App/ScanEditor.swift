import SwiftUI
import PhotosUI
import VisionKit
import AVFoundation

struct ScanEditor: View {
    let folder: URL
    @Environment(\.dismiss) private var dismiss
    @Environment(\.verticalSizeClass) private var verticalSize
    @State private var staging = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    @State private var pages: [ScanPage] = []
    @State private var index = 0
    @State private var photos: [PhotosPickerItem] = []
    @State private var camera = false
    @State private var files = false
    @State private var processors = false
    @State private var allPages = true
    @State private var steps: Set<PaperStep> = []
    @AppStorage("scanCompute") private var compute: ScanCompute = .automatic
    @State private var beforeSmart: [UUID: ScanPage] = [:]
    @State private var editing = false
    @State private var progress = ""
    @State private var issue: String?
    @State private var saveError: String?
    @State private var saving = false
    @State private var discard = false
    @State private var jpg = false
    @State private var name = "وثيقة " + Date.now.formatted(.dateTime.year().month(.twoDigits).day().hour().minute()).replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")

    var body: some View {
        NavigationStack {
            VStack(spacing: 8) {
                if pages.indices.contains(index) {
                    pageControls
                        .onChange(of: pages[index].corners) { _, _ in
                            if editing {
                                pages[index].steps.subtract([.flatten, .fsenet, .docres])
                                pages[index].restoredURL = nil
                                pages[index].grid = []
                            }
                        }
                    if verticalSize == .compact {
                        HStack {
                            preview
                            ScrollView {
                                if editing { cropControls } else { adjustments }
                                if !editing { sources }
                            }.frame(maxWidth: 320)
                        }
                    } else {
                        preview
                        if editing { cropControls } else { adjustments }
                    }
                } else {
                    Spacer()
                    VStack(spacing: 14) {
                        if verticalSize != .compact {
                            StudioArtwork(slides: false).frame(height: 152)
                                .padding(.vertical, 14).background(Studio.ink(false), in: RoundedRectangle(cornerRadius: 26))
                                .frame(maxWidth: 390)
                        }
                        Text("أضف أول صفحة").font(.title2.bold())
                        Text("امسح الورقة بالكاميرا أو اختر الصور بترتيب الصفحات.")
                            .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    }.padding(.horizontal,14)
                    Spacer()
                }
                if !editing && (verticalSize != .compact || pages.isEmpty) { sources }
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Studio.paper.ignoresSafeArea())
            .tint(Studio.jade)
            .navigationTitle("وثيقة جديدة").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("إلغاء") { if pages.isEmpty { finish() } else { discard = true } }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("حفظ") { saveError = nil; saving = true }.disabled(pages.isEmpty || editing)
                }
            }
            .disabled(!progress.isEmpty)
            .overlay {
                if !progress.isEmpty {
                    ZStack {
                        Color.black.opacity(0.2).ignoresSafeArea()
                        ProgressView(progress).padding(24).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
                    }
                }
            }
            .confirmationDialog("تجاهل الصفحات غير المحفوظة؟", isPresented: $discard, titleVisibility: .visible) {
                Button("تجاهل الوثيقة", role: .destructive) { finish() }
            }
            .alert("تعذر إكمال العملية", isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) {
                Button("حسنا") {}
            } message: { Text(issue ?? "") }
            .sheet(isPresented: $processors) { processorSheet }
            .sheet(isPresented: $saving) { saveOptions }
            .fullScreenCover(isPresented: $camera) {
                PaperCamera { result in
                    camera = false
                    switch result {
                    case .success(let scan):
                        guard let scan else { return }
                        append(scan.pageCount) { i in
                            guard let bytes = autoreleasepool(invoking: { scan.imageOfPage(at: i).jpegData(compressionQuality: 0.98) }) else {
                                throw SlideError("تعذر استيراد صورة الكاميرا.")
                            }
                            return try await ScanEngine.shared.add(bytes, in: staging, scanned: true)
                        }
                    case .failure(let error): issue = error.localizedDescription
                    }
                }.ignoresSafeArea()
            }
            .fileImporter(isPresented: $files, allowedContentTypes: [.image], allowsMultipleSelection: true) { result in
                switch result {
                case .success(let urls):
                    append(urls.count) { i in try await ScanEngine.shared.file(urls[i], in: staging) }
                case .failure(let error): issue = error.localizedDescription
                }
            }
            .onChange(of: photos) { _, items in
                guard !items.isEmpty else { return }
                photos = []
                append(items.count) { i in
                    guard let data = try await items[i].loadTransferable(type: Data.self) else {
                        throw SlideError("تعذر تنزيل الصورة من مكتبة الصور.")
                    }
                    return try await ScanEngine.shared.add(data, in: staging)
                }
            }
        }.environment(\.layoutDirection, .rightToLeft)
    }

    private var preview: some View {
        ScanPreview(page: currentPage, cropping: editing) { issue = $0 }
            .id(pages[index].id)
    }

    private var currentPage: Binding<ScanPage> {
        let snapshot = pages[index]
        return Binding(get: { pages.first(where: { $0.id == snapshot.id }) ?? snapshot }, set: { updated in
            if let i = pages.firstIndex(where: { $0.id == snapshot.id }) { pages[i] = updated }
        })
    }

    private var sources: some View {
        HStack {
            Button {
                Task {
                    guard VNDocumentCameraViewController.isSupported,
                          await AVCaptureDevice.requestAccess(for: .video) else {
                        issue = "تأكد من توفر ماسح المستندات والسماح للكاميرا من إعدادات الجهاز."
                        return
                    }
                    camera = true
                }
            } label: { Label("كاميرا", systemImage: "camera.fill").frame(maxWidth: .infinity) }.buttonStyle(.borderedProminent)
            PhotosPicker(selection: $photos, selectionBehavior: .ordered, matching: .images) {
                Label("الصور", systemImage: "photo.on.rectangle").frame(maxWidth: .infinity)
            }
            Button { files = true } label: { Label("ملفات", systemImage: "folder.fill").frame(maxWidth: .infinity) }
        }.buttonStyle(.bordered).font(.subheadline.bold()).lineLimit(1).minimumScaleFactor(0.7)
            .padding(7).background(.thinMaterial,in: RoundedRectangle(cornerRadius: 18)).padding(.bottom,4)
    }

    private var pageControls: some View {
        HStack {
            Button { index -= 1 } label: { Image(systemName: "chevron.backward") }.disabled(index == 0)
            Text("صفحة \(index+1) من \(pages.count)").monospacedDigit()
            Button { index += 1 } label: { Image(systemName: "chevron.forward") }.disabled(index+1 == pages.count)
            Spacer()
            Menu {
                Button("نقل إلى السابق") { pages.swapAt(index, index-1); index -= 1 }.disabled(index == 0)
                Button("نقل إلى التالي") { pages.swapAt(index, index+1); index += 1 }.disabled(index+1 == pages.count)
                Button("حذف الصفحة", role: .destructive) {
                    pages.remove(at: index)
                    index = max(0, min(index,pages.count-1))
                }
            } label: { Label("ترتيب الصفحات", systemImage: "ellipsis.circle").labelStyle(.iconOnly) }
        }.disabled(editing).buttonStyle(.bordered)
    }

    private var cropControls: some View {
        VStack {
            Text("اسحب الزوايا الأربع إلى حواف الورقة").font(.caption)
            HStack {
                Button("تلقائي") { pages[index].corners = pages[index].detected }
                Button("كامل الصورة") { pages[index].corners = ScanPage.full }
                Button("تم") { editing = false }.buttonStyle(.borderedProminent)
            }.buttonStyle(.bordered)
        }.padding(.bottom)
    }

    private var processorSheet: some View {
        NavigationStack {
            Form {
                Section("محركات المعالجة") {
                    Button("تحديد الكل") { steps = Set(PaperStep.allCases) }
                    Button("إلغاء تحديد الكل") { steps.removeAll() }
                    ForEach(PaperStep.allCases, id: \.self) { step in
                        Toggle(step.rawValue, isOn: Binding(get: { steps.contains(step) }, set: { enabled in
                            if enabled { steps.insert(step) } else { steps.remove(step) }
                        }))
                    }
                }
                if !steps.isDisjoint(with: [.flatten, .fsenet, .docres]) {
                    Section("وحدات تشغيل النماذج") {
                        Picker("Core ML", selection: $compute) {
                            ForEach(ScanCompute.allCases, id: \.self) { option in Text(option.rawValue).tag(option) }
                        }
                        if steps.contains(.flatten) { Text("يحمل نموذج الفرد من Hugging Face مرة واحدة (٨ ميغابايت). تبقى الصور على جهازك. راجع أطراف الصفحة بعد الفرد.").font(.footnote) }
                        if steps.contains(.fsenet) || steps.contains(.docres) {
                            Text("FSENet و DocRes مدمجان ويعملان محليا. قد يستغرق تقليل الضبابية وقتا أطول للصفحات الكبيرة.").font(.footnote)
                        }
                    }
                }
                if pages.count > 1 {
                    Picker("النطاق", selection: $allPages) {
                        Text("الصفحة الحالية").tag(false)
                        Text("كل الصفحات").tag(true)
                    }.pickerStyle(.segmented)
                }
                Button("تطبيق المعالجة المختارة") {
                    processors = false
                    enhanceAll(manual: steps)
                }.disabled(steps.isEmpty)
            }.navigationTitle("اختيار المحركات").navigationBarTitleDisplayMode(.inline)
             .toolbar { Button("إلغاء") { processors = false } }
        }
    }

    private func enhanceAll(manual: Set<PaperStep>? = nil) {
        let originals = pages
        progress = "تحليل الوثيقة…"
        Task {
            defer { progress = "" }
            do {
                if manual?.contains(.flatten) == true {
                    progress = "تجهيز نموذج فرد الورقة…"
                    try await PaperModel.prepare()
                }
                var adjusted: [ScanPage] = []
                for (i, page) in originals.enumerated() {
                    progress = "تحسين الصفحة \(i+1) من \(originals.count)"
                    if let manual {
                        if allPages || i == index {
                            adjusted.append(try await ScanEngine.shared.manual(page, steps: manual, compute: compute))
                        } else { adjusted.append(page) }
                    } else {
                        adjusted.append(try await ScanEngine.shared.smartAdjust(page))
                    }
                }
                if adjusted != originals {
                    beforeSmart = Dictionary(uniqueKeysWithValues: originals.map { ($0.id, $0) })
                    pages = adjusted
                }
            } catch { issue = error.localizedDescription }
        }
    }

    private func undoSmart() {
        for i in pages.indices {
            guard let prior = beforeSmart[pages[i].id] else { continue }
            pages[i].steps = prior.steps
            pages[i].grid = prior.grid
            pages[i].restoredURL = prior.restoredURL
            if prior.restoredURL != nil || prior.steps.contains(.flatten) { pages[i].corners = prior.corners }
            pages[i].filter = prior.filter
            pages[i].exposure = prior.exposure
            pages[i].contrast = prior.contrast
        }
        beforeSmart.removeAll()
    }

    private var adjustments: some View {
        VStack(spacing: 6) {
            HStack {
                Button { enhanceAll() } label: {
                    Label("تحسين ذكي للكل", systemImage: "wand.and.stars")
                        .frame(maxWidth: .infinity)
                }.buttonStyle(.borderedProminent).tint(.teal)
                Button("المحركات") {
                    steps = pages[index].steps
                    processors = true
                }.buttonStyle(.bordered)
                if !beforeSmart.isEmpty {
                    Button("تراجع", action: undoSmart).buttonStyle(.bordered)
                }
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack {
                    ForEach(ScanFilter.allCases, id: \.self) { mode in
                        Button(mode.rawValue) {
                            pages[index].steps = []
                            pages[index].grid = []
                            pages[index].filter = mode
                            if mode == .original { pages[index].contrast = 1; pages[index].exposure = 0 }
                        }.buttonStyle(.borderedProminent).tint(pages[index].steps.isEmpty && pages[index].filter == mode ? .teal : .secondary)
                    }
                }
            }
            HStack {
                Button { editing = true } label: { Label("الحواف", systemImage: "crop") }
                Button { pages[index].turns = (pages[index].turns+1)%4 } label: { Label("تدوير", systemImage: "rotate.right") }
                Menu("ضبط") {
                    if pages[index].steps.isEmpty {
                    Button("تطبيق التحسين على الكل") {
                        let source = pages[index]
                        for i in pages.indices {
                            pages[i].steps = []
                            pages[i].grid = []
                            pages[i].filter = source.filter
                            pages[i].contrast = source.contrast
                            pages[i].exposure = source.exposure
                            pages[i].threshold = source.threshold
                        }
                    }
                    }
                    Button("إعادة ضبط التحسين") {
                        pages[index].grid = []
                        pages[index].steps = []
                        pages[index].filter = .original
                        pages[index].contrast = 1
                        pages[index].exposure = 0
                        pages[index].threshold = 0.6
                    }
                }
            }.buttonStyle(.bordered)
            slider("الإضاءة", currentPage.exposure, -1.5...1.5)
            slider("التباين", currentPage.contrast, 0.5...2)
            if pages[index].filter == .ink { slider("كثافة الحبر", currentPage.threshold, 0.15...0.95) }
        }.font(.footnote)
    }

    private func slider(_ label: String, _ value: Binding<Double>, _ range: ClosedRange<Double>) -> some View {
        HStack {
            Text(label).frame(width: 78, alignment: .leading)
            Slider(value: value, in: range).accessibilityLabel(label)
        }
    }

    private var saveOptions: some View {
        NavigationStack {
            Form {
                TextField("اسم الوثيقة", text: $name)
                if pages.count == 1 {
                    Picker("الصيغة", selection: $jpg) { Text("PDF").tag(false); Text("JPG").tag(true) }.pickerStyle(.segmented)
                } else { Text("PDF · \(pages.count) صفحات") }
                Text("المجلد: " + folder.lastPathComponent)
                Button("حفظ الوثيقة") { save() }.disabled(name.isEmpty || !progress.isEmpty)
                if !progress.isEmpty { ProgressView(progress) }
                if let saveError { Text(saveError).foregroundStyle(.red) }
            }.navigationTitle("حفظ باسم").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("رجوع") { saving = false }.disabled(!progress.isEmpty) }
        }.interactiveDismissDisabled(!progress.isEmpty).presentationDetents([.medium, .large])
    }

    private func save() {
        progress = "جار حفظ الصفحات…"
        issue = nil
        Task {
            defer { progress = "" }
            do {
                let url = try ScanStorage.destination(in: folder, name: name, suffix: pages.count == 1 && jpg ? "jpg" : "pdf")
                try await ScanEngine.shared.save(pages, destination: url)
                saving = false
                finish()
            } catch { saveError = error.localizedDescription }
        }
    }

    private func finish() {
        try? FileManager.default.removeItem(at: staging)
        dismiss()
    }

    private func append(_ count: Int, load: @escaping (Int) async throws -> ScanPage) {
        guard count > 0 else { return }
        progress = "تجهيز الصفحات…"
        Task {
            defer { progress = "" }
            do {
                try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
                let first = pages.count
                for i in 0..<count {
                    progress = "معالجة \(i+1) من \(count)"
                    let page = try await load(i)
                    pages.append(page)
                    if i == 0 { index = first }
                }
            } catch { issue = error.localizedDescription }
        }
    }
}

private struct ScanPreview: View {
    @Binding var page: ScanPage
    let cropping: Bool
    let failed: (String) -> Void
    @State private var image: UIImage?
    private struct Request: Equatable { let page: ScanPage?; let crop: Bool }
    var body: some View {
        GeometryReader { proxy in
            if let image {
                let scale = min(max(1,proxy.size.width-38)/image.size.width, max(1,proxy.size.height-38)/image.size.height)
                let size = CGSize(width: image.size.width*scale, height: image.size.height*scale)
                ZStack(alignment: .topLeading) {
                    Image(uiImage: image).resizable().frame(width: size.width, height: size.height)
                    if cropping {
                        Path { path in
                            path.addLines(page.corners.map { CGPoint(x: $0.x*size.width, y: $0.y*size.height) })
                            path.closeSubpath()
                        }.stroke(.cyan, lineWidth: 2)
                        ForEach(0..<4, id: \.self) { i in
                            Circle().fill(.cyan).frame(width: 18, height: 18).overlay(Circle().stroke(.white, lineWidth: 2))
                                .frame(width: 44, height: 44).contentShape(Rectangle())
                                .position(x: page.corners[i].x*size.width, y: page.corners[i].y*size.height)
                                .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("paper")).onChanged { event in
                                    var corners = page.corners
                                    corners[i] = CGPoint(x: min(1,max(0,event.location.x/size.width)), y: min(1,max(0,event.location.y/size.height)))
                                    if ScanPage.valid(corners) { page.corners = corners }
                                })
                        }
                    }
                }.frame(width: size.width, height: size.height).coordinateSpace(name: "paper")
                 .position(x: proxy.size.width/2, y: proxy.size.height/2)
            } else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
        }
        .environment(\.layoutDirection, .leftToRight)
        .background(Color.black.opacity(0.85), in: RoundedRectangle(cornerRadius: 16))
        .task(id: Request(page: cropping ? nil : page, crop: cropping)) {
            do {
                if cropping { image = nil }
                if !cropping { try await Task.sleep(for: .milliseconds(100)) }
                let result = try await ScanEngine.shared.render(page, editing: cropping)
                try Task.checkCancellation()
                image = result
            } catch { if !Task.isCancelled { failed(error.localizedDescription) } }
        }
    }
}

private struct PaperCamera: UIViewControllerRepresentable {
    let completion: (Result<VNDocumentCameraScan?, Error>) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(completion) }
    func makeUIViewController(context: Context) -> VNDocumentCameraViewController {
        let camera = VNDocumentCameraViewController()
        camera.delegate = context.coordinator
        return camera
    }
    func updateUIViewController(_ controller: VNDocumentCameraViewController, context: Context) {}
    final class Coordinator: NSObject, VNDocumentCameraViewControllerDelegate {
        let done: (Result<VNDocumentCameraScan?, Error>) -> Void
        init(_ done: @escaping (Result<VNDocumentCameraScan?, Error>) -> Void) { self.done = done }
        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFinishWith scan: VNDocumentCameraScan) { done(.success(scan)) }
        func documentCameraViewControllerDidCancel(_ controller: VNDocumentCameraViewController) { done(.success(nil)) }
        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFailWithError error: Error) { done(.failure(error)) }
    }
}
