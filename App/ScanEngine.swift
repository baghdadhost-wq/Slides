import UIKit
import Vision
import CoreImage
import ImageIO
import PDFKit

enum ScanFilter: String, CaseIterable {
    case document = "وثيقة ملونة"
    case ink = "أبيض وأسود"
    case gray = "رمادي"
    case stamps = "أختام وألوان"
    case light = "إزالة الظلال"
    case original = "أصلي"
}

struct ScanPage: Identifiable, Equatable {
    let id = UUID()
    let url: URL
    static let full = [CGPoint.zero, CGPoint(x: 1, y: 0), CGPoint(x: 1, y: 1), CGPoint(x: 0, y: 1)]
    let detected: [CGPoint]
    var corners: [CGPoint]
    var turns = 0
    var filter: ScanFilter = .document
    var exposure = 0.0
    var contrast = 1.0
    var threshold = 0.6

    static func valid(_ points: [CGPoint]) -> Bool {
        for i in 0..<4 {
            let a = points[i], b = points[(i+1)%4], c = points[(i+2)%4]
            if (b.x-a.x)*(c.y-b.y) - (b.y-a.y)*(c.x-b.x) < 0.005 { return false }
        }
        return true
    }
}

actor ScanEngine {
    static let shared = ScanEngine()
    private let context = CIContext(options: [.cacheIntermediates: false])

    private func decode(_ url: URL, limit: Int) throws -> CGImage {
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: limit]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw SlideError("تعذر قراءة الصورة. اختر صورة سليمة من الصور أو الملفات.")
        }
        return image
    }

    func add(_ data: Data, in folder: URL, scanned: Bool = false) throws -> ScanPage {
        let url = folder.appendingPathComponent(UUID().uuidString)
        try data.write(to: url, options: .atomic)
        let image = try decode(url, limit: 1500)
        var points = ScanPage.full
        if !scanned {
            let request = VNDetectDocumentSegmentationRequest()
            try? VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
            if let paper = request.results?.first, paper.confidence >= 0.45 {
                let quad = [paper.topLeft, paper.topRight, paper.bottomRight, paper.bottomLeft].map {
                    CGPoint(x: min(1,max(0,$0.x)), y: min(1,max(0,1-$0.y)))
                }
                if ScanPage.valid(quad) { points = quad }
            }
        }
        return ScanPage(url: url, detected: points, corners: points)
    }

    func file(_ url: URL, in folder: URL) throws -> ScanPage {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        return try add(Data(contentsOf: url, options: .mappedIfSafe), in: folder)
    }

    func render(_ page: ScanPage, editing: Bool = false, limit: Int = 1440) throws -> UIImage {
        let source = try decode(page.url, limit: limit)
        if editing { return UIImage(cgImage: source) }
        var image = CIImage(cgImage: source)
        if page.corners != ScanPage.full {
            guard ScanPage.valid(page.corners) else { throw SlideError("راجع زوايا الورقة.") }
            let p = page.corners.map { CIVector(x: $0.x * image.extent.width, y: (1-$0.y) * image.extent.height) }
            image = image.applyingFilter("CIPerspectiveCorrection", parameters: [
                "inputTopLeft": p[0], "inputTopRight": p[1], "inputBottomRight": p[2], "inputBottomLeft": p[3]])
        }
        for _ in 0..<page.turns { image = image.oriented(.right) }
        let bounds = image.extent.integral
        guard bounds.width > 1, bounds.height > 1, bounds.width * bounds.height < 36_000_000 else {
            throw SlideError("تعذر تصحيح المنظور. عدل الزوايا أو اختر الصورة كاملة.")
        }
        let mode = page.filter
        if mode != .original {
            image = image.applyingFilter("CINoiseReduction", parameters: ["inputNoiseLevel": 0.012, "inputSharpness": 0.35])
            if mode == .light || mode == .ink {
                // Estimate local paper brightness to preserve faint lines in shaded regions.
                let radius = max(bounds.width, bounds.height) / 55
                let paper = image.clampedToExtent().applyingGaussianBlur(sigma: radius).cropped(to: bounds)
                image = paper.applyingFilter("CIDivideBlendMode", parameters: [kCIInputBackgroundImageKey: image]).cropped(to: bounds)
            } else {
                image = image.applyingFilter("CIDocumentEnhancer", parameters: ["inputAmount": mode == .stamps ? 0.35 : 0.75])
            }
            image = image.applyingFilter("CIUnsharpMask", parameters: [kCIInputRadiusKey: max(1,bounds.width/1500), kCIInputIntensityKey: 0.45])
        }
        let saturation = mode == .ink || mode == .gray ? 0.0 : (mode == .stamps ? 1.4 : 1.0)
        image = image.applyingFilter("CIExposureAdjust", parameters: ["inputEV": page.exposure])
            .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: saturation, kCIInputContrastKey: page.contrast])
        if mode == .ink { image = image.applyingFilter("CIColorThreshold", parameters: ["inputThreshold": page.threshold]) }
        guard let output = context.createCGImage(image, from: bounds) else { throw SlideError("تعذرت معالجة الصفحة.") }
        return UIImage(cgImage: output)
    }

    // Measure the cropped original so repeated taps never compound an earlier edit.
    func smartAdjust(_ page: ScanPage) throws -> ScanPage {
        try autoreleasepool {
            var result = page
            result.filter = .original
            result.exposure = 0
            result.contrast = 1
            guard let sample = try render(result, limit: 768).cgImage else { throw SlideError("تعذر تحليل الصفحة.") }
            let side = 256
            var pixels = [UInt8](repeating: 0, count: side * side * 4)
            try pixels.withUnsafeMutableBytes { bytes in
                guard let bitmap = CGContext(data: bytes.baseAddress, width: side, height: side, bitsPerComponent: 8,
                    bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
                else { throw SlideError("تعذر تحليل إضاءة الصفحة.") }
                bitmap.draw(sample, in: CGRect(x: 0, y: 0, width: side, height: side))
            }

            // The upper quartile in each tile estimates paper brightness without most ink.
            var tiles = Array(repeating: [Int](), count: 64)
            var colored = 0
            var dark = 0
            for y in 0..<side {
                for x in 0..<side {
                    let offset = (y * side + x) * 4
                    let r = Int(pixels[offset]), g = Int(pixels[offset+1]), b = Int(pixels[offset+2])
                    let light = (54*r + 183*g + 19*b) / 256
                    tiles[(y / 32) * 8 + x / 32].append(light)
                    if light < 85 { dark += 1 }
                    if max(r,g,b) - min(r,g,b) > 45 && light > 25 { colored += 1 }
                }
            }
            let paper = tiles.map { $0.sorted()[$0.count * 3 / 4] }.sorted()
            let white = Double(paper[57])
            let shadow = paper[57] - paper[6]
            // Avoid flattening photographic pages, colored seals or fine handwritten marks.
            if colored > 16000 || dark > 32000 {
                result.filter = .original
                result.exposure = white < 160 ? 0.18 : 0
            } else if shadow > 42 && colored < 40 {
                result.filter = .light
                result.contrast = 1.08
            } else {
                result.filter = colored >= 40 ? .stamps : .document
                result.exposure = min(0.8, max(0, 2.2 * log2(238 / max(white, 1))))
                result.contrast = colored >= 40 ? 1.03 : (dark < 500 ? 1.14 : 1.06)
            }
            return result
        }
    }

    func save(_ pages: [ScanPage], destination: URL) throws {
        guard let first = pages.first else { throw SlideError("أضف صفحة أولا.") }
        let fm = FileManager.default
        let temporary = destination.deletingLastPathComponent().appendingPathComponent(".scan-" + UUID().uuidString)
        defer { try? fm.removeItem(at: temporary) }
        if destination.pathExtension == "jpg" {
            guard pages.count == 1, let data = try render(first, limit: 4096).jpegData(compressionQuality: 0.96) else {
                throw SlideError("يتطلب JPG صفحة واحدة.")
            }
            try data.write(to: temporary)
        } else {
            let pdf = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 595, height: 842))
            var failure: Error?
            try pdf.writePDF(to: temporary) { writer in
                for page in pages {
                    do {
                        try autoreleasepool {
                            let image = try render(page, limit: 4096)
                            let scale = 842 / max(image.size.width, image.size.height)
                            let rect = CGRect(origin: .zero, size: CGSize(width: image.size.width * scale, height: image.size.height * scale))
                            writer.beginPage(withBounds: rect, pageInfo: [:])
                            image.draw(in: rect)
                        }
                    } catch { failure = error; break }
                }
            }
            if let failure { throw failure }
            guard PDFDocument(url: temporary)?.pageCount == pages.count else { throw SlideError("تعذر حفظ كل الصفحات.") }
        }
        try fm.moveItem(at: temporary, to: destination)
    }
}
