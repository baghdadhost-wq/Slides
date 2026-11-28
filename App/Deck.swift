import UIKit
import WebKit
import PDFKit
import Combine

struct SlideError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

@MainActor
final class PowerPoint: NSObject, WKNavigationDelegate {
    private let web = WKWebView()
    private var loading: CheckedContinuation<Void, Error>?

    func open(_ data: Data) async throws -> Int {
        guard let url = Bundle.main.url(forResource: "viewer", withExtension: "html", subdirectory: "Renderer") else {
            throw SlideError("تعذر العثور على مكون عرض PowerPoint.")
        }
        web.navigationDelegate = self
        try await withCheckedThrowingContinuation { continuation in
            loading = continuation
            web.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        }
        let result = try await web.callAsyncJavaScript("return await openDeck(bytes)", arguments: ["bytes": data.base64EncodedString()], in: nil, contentWorld: .page)
        return (result as? NSNumber)?.intValue ?? 0
    }

    func text(at index: Int) async throws -> String {
        let value = try await web.callAsyncJavaScript("return await readSlideText(index)", arguments: ["index": index], in: nil, contentWorld: .page)
        return value as? String ?? ""
    }

    func image(_ index: Int) async throws -> UIImage {
        let result = try await web.callAsyncJavaScript("return await drawSlide(index)", arguments: ["index": index], in: nil, contentWorld: .page)
        guard let base64 = result as? String, let data = Data(base64Encoded: base64), let image = UIImage(data: data) else {
            throw SlideError("تعذر رسم هذه الشريحة.")
        }
        return image
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finish(.success(())) }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { finish(.failure(error)) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { finish(.failure(error)) }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { finish(.failure(SlideError("توقف عارض PowerPoint. أعد فتح الملف."))) }
    private func finish(_ result: Result<Void, Error>) {
        loading?.resume(with: result)
        loading = nil
    }
}

@MainActor
enum Document {
    case pdf(PDFDocument)
    case office(PowerPoint, Int)
    case googleCopy(PDFDocument, [String])

    var count: Int {
        switch self {
        case .pdf(let doc), .googleCopy(let doc, _): return doc.pageCount
        case .office(_, let count): return count
        }
    }

    func text(at index: Int) async throws -> String {
        switch self {
        case .pdf(let document): return document.page(at: index)?.string ?? ""
        case .googleCopy(let document, let speech):
            if speech.indices.contains(index), !speech[index].isEmpty { return speech[index] }
            let text = document.page(at: index)?.string ?? ""
            // Font subsets in a PDF can map a line to private-use codepoints.
            if text.unicodeScalars.contains(where: { $0.properties.generalCategory == .privateUse || $0.value == 0xfffd }) { return "" }
            return text
        case .office(let renderer, _): return try await renderer.text(at: index)
        }
    }

    func image(at index: Int) async throws -> UIImage {
        switch self {
        case .office(let renderer, _): return try await renderer.image(index)
        case .pdf(let document), .googleCopy(let document, _):
            guard let page = document.page(at: index) else { throw SlideError("تعذر فتح الصفحة.") }
            let bounds = page.bounds(for: .cropBox)
            guard bounds.width > 0, bounds.height > 0 else { throw SlideError("أبعاد الصفحة غير صالحة.") }
            let scale = 1920 / max(bounds.width, bounds.height)
            var size = CGSize(width: bounds.width * scale, height: bounds.height * scale)
            if page.rotation % 180 != 0 { size = CGSize(width: size.height, height: size.width) }
            return page.thumbnail(of: size, for: .cropBox)
        }
    }

    static func pdf(_ data: Data) throws -> Document {
        guard let pdf = PDFDocument(data: data), !pdf.isLocked, pdf.pageCount > 0 else {
            throw SlideError("تعذرت قراءة العرض. تأكد من صلاحية الملف أو صدّره بصيغة PDF.")
        }
        return .pdf(pdf)
    }

    static func google(_ link: String) async throws -> Document {
        guard let url = URL(string: link.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.scheme == "https", url.host == "docs.google.com",
              let first = url.pathComponents.firstIndex(of: "d"), url.pathComponents.contains("presentation"),
              first + 1 < url.pathComponents.count else { throw SlideError("أدخل رابط مشاركة من Google Slides.") }
        let id = url.pathComponents[first + 1]
        guard id.range(of: #"^[A-Za-z0-9_-]+$"#, options: .regularExpression) != nil, id != "e" else {
            throw SlideError("استخدم رابط مشاركة العرض من مستندات Google.")
        }
        var target = URLComponents(string: "https://docs.google.com/presentation/d/" + id + "/export/pdf")!
        target.queryItems = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.filter { $0.name.lowercased() == "resourcekey" }
        let (file, response) = try await URLSession.shared.download(from: target.url!)
        guard (response as? HTTPURLResponse)?.statusCode == 200, response.mimeType == "application/pdf" else {
            throw SlideError("تعذر تنزيل العرض. للعروض المقيدة صدّر نسخة PDF أو PPTX وافتحها من الملفات.")
        }
        let data = try Data(contentsOf: file)
        let pdfDocument = try pdf(data)
        var officeURL = target
        officeURL.path = "/presentation/d/" + id + "/export/pptx"
        var speech: [String] = []
        // Read logical text runs rather than glyph positions from the Google PDF.
        if let (officeFile, officeResponse) = try? await URLSession.shared.download(from: officeURL.url!),
           (officeResponse as? HTTPURLResponse)?.statusCode == 200,
           let bytes = try? Data(contentsOf: officeFile, options: .mappedIfSafe) {
            let office = PowerPoint()
            if let count = try? await office.open(bytes), count == pdfDocument.count {
                for index in 0..<count {
                    speech.append((try? await office.text(at: index))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "")
                }
            }
        }
        let filename = response.suggestedFilename ?? ""
        var title = (filename as NSString).deletingPathExtension
        if title.isEmpty || ["pdf", "export"].contains(title.lowercased()) { title = "Google Slides " + String(id.suffix(8)) }
        let copy = SavedPresentation(title: title, pdf: data, speech: speech)
        try copy.save(id: id)
        return try copy.open()
    }

    static func local(_ url: URL) async throws -> Document {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let data = try await Task.detached(priority: .userInitiated) {
            try Data(contentsOf: url, options: .mappedIfSafe)
        }.value
        switch url.pathExtension.lowercased() {
        case "pdf": return try pdf(data)
        case "pptx", "ppsx":
            let viewer = PowerPoint()
            let count = try await viewer.open(data)
            guard count > 0 else { throw SlideError("العرض فارغ.") }
            return .office(viewer, count)
        case "gslides":
            let fields = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            if let link = fields?["url"] as? String { return try await google(link) }
            if let id = fields?["doc_id"] as? String { return try await google("https://docs.google.com/presentation/d/" + id + "/edit") }
            throw SlideError("تعذرت قراءة اختصار Google Slides. الصق رابط المشاركة.")
        default: throw SlideError("احفظ العرض بصيغة PPTX أو PDF ثم افتحه هنا.")
        }
    }
}

@MainActor
final class Deck: ObservableObject {
    @Published private(set) var image: UIImage?
    @Published private(set) var name = ""
    @Published private(set) var index = 0
    @Published private(set) var count = 0
    @Published private(set) var busy = false
    @Published var error: String?
    private var document: Document?

    var onWillChangeSlide: (() -> Void)?

    func visibleText() async throws -> String {
        guard let document else { return "" }
        return try await document.text(at: index)
    }

    func replace(named name: String, load: () async throws -> Document) async {
        guard !busy else { return }
        onWillChangeSlide?()
        busy = true
        defer { busy = false }
        do {
            let next = try await load()
            let first = try await next.image(at: 0)
            document = next
            self.name = name
            index = 0
            count = next.count
            image = first
        } catch { self.error = error.localizedDescription }
    }

    var canAdvance: Bool { canMove(1) }
    func canMove(_ delta: Int) -> Bool { !busy && (0..<count).contains(index + delta) }

    static func moveTogether(_ notes: Deck, _ audience: Deck, by delta: Int) async {
        guard notes.canMove(delta), audience.canMove(delta),
              let privateFile = notes.document, let publicFile = audience.document else { return }
        notes.busy = true
        audience.busy = true
        defer { notes.busy = false; audience.busy = false }
        var rendering = notes
        do {
            let privateImage = try await privateFile.image(at: notes.index + delta)
            rendering = audience
            let publicImage = try await publicFile.image(at: audience.index + delta)
            notes.onWillChangeSlide?()
            audience.onWillChangeSlide?()
            notes.image = privateImage
            notes.index += delta
            audience.image = publicImage
            audience.index += delta
        } catch { rendering.error = error.localizedDescription }
    }

    func move(_ delta: Int) async {
        let target = index + delta
        guard !busy, let document, (0..<count).contains(target) else { return }
        onWillChangeSlide?()
        busy = true
        defer { busy = false }
        do {
            image = try await document.image(at: target)
            index = target
        } catch { self.error = error.localizedDescription }
    }
}
