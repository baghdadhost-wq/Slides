import UIKit
import WebKit
import PDFKit
import Combine
import CoreText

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

enum GlassesMode: String, CaseIterable {
    case text = "النص فقط"
    case full = "السلايد الكامل"
}

struct GlassesTextFrames {
    let pages: [Data]
    let warning: String?
}

// The G2 canvas has 16 brightness levels. Zero is unlit/transparent on the lens.
// Keep compact PNGs, rather than retaining full-size slide bitmaps.
@MainActor
enum GlassesRaster {
    static let width = 576
    static let height = 288

    // Lay out native logical Unicode text (including joined Arabic and bidirectional
    // runs) before rasterizing. No source backgrounds, images or shape fills are drawn.
    static func textFrames(_ raw: String, warning: String? = nil) throws -> GlassesTextFrames {
        let cleaned = raw.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let size = CGSize(width: width, height: height)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        let bounds = CGRect(x: 12, y: 12, width: width - 24, height: height - 24)
        func draw(_ frame: CTFrame?) -> UIImage {
            renderer.image { context in
                UIColor.black.setFill()
                context.fill(CGRect(origin: .zero, size: size))
                guard let frame else { return }
                let ctx = context.cgContext
                ctx.saveGState()
                ctx.textMatrix = .identity
                ctx.translateBy(x: 0, y: size.height)
                ctx.scaleBy(x: 1, y: -1)
                CTFrameDraw(frame, ctx)
                ctx.restoreGState()
            }
        }
        if cleaned.isEmpty {
            return GlassesTextFrames(pages: [try png(from: draw(nil))],
                warning: warning ?? "لا يوجد نص قابل للاستخراج في هذه الشريحة. الصور مستثناة.")
        }

        func framesetter(_ pointSize: CGFloat) -> CTFramesetter {
            let style = NSMutableParagraphStyle()
            style.alignment = .natural
            style.baseWritingDirection = .natural
            style.lineBreakMode = .byWordWrapping
            style.lineSpacing = 3
            let attributed = NSAttributedString(string: cleaned, attributes: [
                .font: UIFont.systemFont(ofSize: pointSize, weight: .medium),
                .foregroundColor: UIColor.white,
                .paragraphStyle: style
            ])
            return CTFramesetterCreateWithAttributedString(attributed)
        }
        let path = CGPath(rect: bounds, transform: nil)
        let length = (cleaned as NSString).length
        // Prefer a large readable single page. Dense slides retain a readable
        // font and are paginated rather than clipped or reduced indefinitely.
        var chosen = framesetter(24)
        for fontSize: CGFloat in [30, 27, 24, 22, 20] {
            let candidate = framesetter(fontSize)
            let frame = CTFramesetterCreateFrame(candidate, CFRange(location: 0, length: 0), path, nil)
            if CTFrameGetVisibleStringRange(frame).length >= length {
                chosen = candidate
                break
            }
        }
        var offset = 0
        var pages: [Data] = []
        while offset < length {
            try Task.checkCancellation()
            let frame = CTFramesetterCreateFrame(chosen, CFRange(location: offset, length: 0), path, nil)
            let visible = CTFrameGetVisibleStringRange(frame)
            guard visible.location == offset, visible.length > 0 else {
                throw SlideError("تعذر توزيع نص الشريحة على صفحات النظارة.")
            }
            pages.append(try png(from: draw(frame)))
            offset += visible.length
        }
        return GlassesTextFrames(pages: pages, warning: warning)
    }

    static func png(from image: UIImage) throws -> Data {
        guard image.size.width > 0, image.size.height > 0 else {
            throw SlideError("أبعاد صورة النظارة غير صالحة.")
        }
        let factor = min(CGFloat(width) / image.size.width, CGFloat(height) / image.size.height)
        let w = max(1, min(width, Int((image.size.width * factor).rounded())))
        let h = max(1, min(height, Int((image.size.height * factor).rounded())))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let size = CGSize(width: w, height: h)
        let scaled = UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        guard let cg = scaled.cgImage else { throw SlideError("تعذر تحويل صورة النظارة.") }
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        let ok = rgba.withUnsafeMutableBytes { bytes -> Bool in
            guard let ctx = CGContext(data: bytes.baseAddress, width: w, height: h,
                bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { throw SlideError("تعذر معالجة ألوان النظارة.") }
        func luminance(_ x: Int, _ y: Int) -> Int {
            let i = (y * w + x) * 4
            return (54 * Int(rgba[i]) + 183 * Int(rgba[i+1]) + 19 * Int(rgba[i+2])) / 256
        }
        // Most lecture slides are light-background. Invert those to avoid a bright rectangle.
        let edge = [luminance(0,0), luminance(w-1,0), luminance(0,h-1), luminance(w-1,h-1)]
        let invert = edge.reduce(0, +) >= 4 * 128
        var gray = [UInt8](repeating: 0, count: width * height)
        let x0 = (width - w) / 2, y0 = (height - h) / 2
        for y in 0..<h {
            for x in 0..<w {
                let l = luminance(x,y)
                let v = invert ? 255 - l : l
                gray[(y+y0)*width+x+x0] = UInt8(((v + 8) / 17) * 17)
            }
        }
        guard let provider = CGDataProvider(data: Data(gray) as CFData),
              let result = CGImage(width: width, height: height, bitsPerComponent: 8,
                bitsPerPixel: 8, bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
              let png = UIImage(cgImage: result).pngData()
        else { throw SlideError("تعذر حفظ صورة النظارة.") }
        return png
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
    @Published private(set) var glassesProgress: Double?
    @Published private(set) var glassesRevision = UUID()
    private var glassesFrames: [Data] = []
    private var glassesTextFrames: [GlassesTextFrames] = []
    private var document: Document?

    var glassesCount: Int { glassesFrames.count }
    func glassesPartCount(at index: Int, mode: GlassesMode) -> Int {
        guard glassesFrames.indices.contains(index) else { return 0 }
        if mode == .full { return 1 }
        return glassesTextFrames.indices.contains(index) ? glassesTextFrames[index].pages.count : 0
    }

    func glassesWarning(at index: Int, mode: GlassesMode) -> String? {
        guard mode == .text, glassesTextFrames.indices.contains(index) else { return nil }
        return glassesTextFrames[index].warning
    }

    func glassesPNG(at index: Int, mode: GlassesMode, part: Int = 0) -> Data? {
        guard glassesFrames.indices.contains(index) else { return nil }
        if mode == .full { return part == 0 ? glassesFrames[index] : nil }
        guard glassesTextFrames.indices.contains(index),
              glassesTextFrames[index].pages.indices.contains(part) else { return nil }
        return glassesTextFrames[index].pages[part]
    }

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
            guard next.count > 0 else { throw SlideError("العرض فارغ.") }
            glassesProgress = 0
            defer { glassesProgress = nil }
            var prepared: [Data] = []
            prepared.reserveCapacity(next.count)
            var preparedText: [GlassesTextFrames] = []
            preparedText.reserveCapacity(next.count)
            var first: UIImage?
            for i in 0..<next.count {
                try Task.checkCancellation()
                let rendered = try await next.image(at: i)
                if i == 0 { first = rendered }
                prepared.append(try GlassesRaster.png(from: rendered))
                var text = ""
                var warning: String?
                do {
                    text = try await next.text(at: i)
                    // Reject corrupt PDF font mappings instead of showing meaningless glyphs.
                    if text.unicodeScalars.contains(where: {
                        $0.properties.generalCategory == .privateUse || $0.value == 0xfffd
                    }) {
                        text = ""
                        warning = "ترميز النص غير صالح. استخدم السلايد الكامل أو نسخة تحتوي على نص قابل للتحديد."
                    }
                } catch {
                    try Task.checkCancellation()
                    warning = "تعذر استخراج النص. يبقى السلايد الكامل متاحا."
                }
                try Task.checkCancellation()
                do {
                    preparedText.append(try GlassesRaster.textFrames(text, warning: warning))
                } catch {
                    try Task.checkCancellation()
                    preparedText.append(try GlassesRaster.textFrames("", warning: "تعذر تنسيق النص. استخدم السلايد الكامل."))
                }
                glassesProgress = Double(i + 1) / Double(next.count)
                await Task.yield()
            }
            // Publish only after all frames succeed. An import failure preserves the old deck.
            document = next
            glassesFrames = prepared
            glassesTextFrames = preparedText
            self.name = name
            index = 0
            count = next.count
            image = first
            glassesRevision = UUID()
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
            notes.glassesRevision = UUID()
            audience.glassesRevision = UUID()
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
            glassesRevision = UUID()
        } catch { self.error = error.localizedDescription }
    }
}
