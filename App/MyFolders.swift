import SwiftUI
import QuickLook
import ZIPFoundation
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

enum ScanStorage {
    static let root = URL.documentsDirectory.appendingPathComponent("My Folders", isDirectory: true)
    static func destination(in parent: URL, name: String, suffix: String = "") throws -> URL {
        var value = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !suffix.isEmpty && value.lowercased().hasSuffix("." + suffix) { value.removeLast(suffix.count+1) }
        guard !value.isEmpty, !value.hasPrefix("."), !value.contains("/"), !value.contains(":"),
              !value.contains("\\"), !value.contains(where: { $0.isNewline }) else {
            throw SlideError("أدخل اسما صالحا من دون فواصل مسارات أو نقطة في البداية.")
        }
        let url = parent.appendingPathComponent(value + (suffix.isEmpty ? "" : "." + suffix), isDirectory: suffix.isEmpty)
        guard !FileManager.default.fileExists(atPath: url.path) else { throw SlideError("الاسم مستخدم هنا. اختر اسما آخر.") }
        return url
    }

    static func archive(_ folder: URL) throws -> URL {
        let fm = FileManager.default
        let staging = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        let zip = staging.appendingPathComponent(folder.lastPathComponent + ".zip")
        do {
            try fm.zipItem(at: folder, to: zip, shouldKeepParent: true, compressionMethod: .deflate)
            return zip
        } catch {
            try? fm.removeItem(at: staging)
            throw error
        }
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
        busy = true
        Task {
            defer { busy = false }
            do {
                let result = try await Task.detached { try ScanStorage.archive(url) }.value
                export = ExportedFolder(url: result)
            } catch { errorText = error.localizedDescription }
        }
    }

    var body: some View {
        List {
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
                    }.contextMenu { Button("تصدير ZIP") { share(url) } }
                } else {
                    HStack {
                        Button { preview = url } label: {
                            Label(url.lastPathComponent, systemImage: url.pathExtension == "pdf" ? "doc.richtext" : "photo")
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }.buttonStyle(.plain)
                        ShareLink(item: url).labelStyle(.iconOnly).buttonStyle(.borderless)
                    }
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
        .overlay { if busy { ProgressView("تحضير ZIP…").padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16)) } }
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
