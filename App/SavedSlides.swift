import SwiftUI
import UniformTypeIdentifiers
import PDFKit

struct SavedPresentation: Codable {
    let title: String
    let pdf: Data
    let speech: [String]

    static func folder() throws -> URL {
        let root = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let folder = root.appendingPathComponent("GoogleSlides", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    func save(id: String) throws {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let target = try Self.folder().appendingPathComponent(id).appendingPathExtension("slides")
        try encoder.encode(self).write(to: target, options: .atomic)
    }

    static func load(_ url: URL) throws -> Self {
        try PropertyListDecoder().decode(Self.self, from: Data(contentsOf: url, options: .mappedIfSafe))
    }

    @MainActor func open() throws -> Document {
        guard let doc = PDFDocument(data: pdf), doc.pageCount > 0 else { throw SlideError("تعذر فتح العرض المحفوظ.") }
        return .googleCopy(doc, speech)
    }
}

private struct PDFExport: FileDocument {
    static var readableContentTypes: [UTType] { [.pdf] }
    let data: Data
    init(_ data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

struct SavedSlidesView: View {
    let deck: Deck
    @Environment(\.dismiss) private var dismiss
    @State private var items: [URL] = []
    @State private var titles: [URL: String] = [:]
    @State private var removing: URL?
    @State private var export: PDFExport?
    @State private var exportName = "Slides"
    @State private var exporting = false
    @State private var error: String?

    private func refresh() {
        do {
            items = try FileManager.default.contentsOfDirectory(at: SavedPresentation.folder(), includingPropertiesForKeys: [.contentModificationDateKey])
                .filter { $0.pathExtension == "slides" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
            titles = Dictionary(uniqueKeysWithValues: items.map { ($0, (try? SavedPresentation.load($0).title) ?? $0.deletingPathExtension().lastPathComponent) })
        } catch { self.error = error.localizedDescription }
    }
    var body: some View {
        NavigationStack {
            List {
                if items.isEmpty { Text("ستظهر هنا عروض Google بعد فتح روابطها.") }
                ForEach(items, id: \.self) { url in
                    HStack {
                        Button(titles[url] ?? "عرض") {
                            Task { await deck.replace(named: titles[url] ?? "عرض") { try SavedPresentation.load(url).open() }; dismiss() }
                        }
                        Spacer()
                        Menu {
                            Button("تصدير PDF") {
                                do {
                                    let item = try SavedPresentation.load(url)
                                    exportName = item.title
                                    export = PDFExport(item.pdf)
                                    exporting = true
                                } catch { self.error = error.localizedDescription }
                            }
                            Button("حذف", role: .destructive) { removing = url }
                        } label: { Image(systemName: "ellipsis.circle") }
                    }
                }
            }.navigationTitle("العروض المحفوظة").toolbar { Button("تم") { dismiss() } }
        }.onAppear { refresh() }
        .fileExporter(isPresented: $exporting, document: export, contentType: .pdf, defaultFilename: exportName) { result in
            if case .failure(let e) = result { error = e.localizedDescription }
            export = nil
        }
        .confirmationDialog("حذف النسخة المحلية؟", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { url in
            Button("حذف", role: .destructive) {
                do { try FileManager.default.removeItem(at: url); refresh() } catch { self.error = error.localizedDescription }
            }
        }
        .alert("تعذر إكمال العملية", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) { Button("حسنا") { error = nil } } message: { Text(error ?? "") }
    }
}
