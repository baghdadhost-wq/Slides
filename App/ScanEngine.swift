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

enum PaperStep: String, CaseIterable {
    case flatten = "فرد انحناء الورقة · AADD / UVDoc"
    case fsenet = "إزالة الظلال · FSENet"
    case docres = "تقليل ضبابية النص · DocRes"
    case noise = "تقليل التشويش · Core Image"
    case shadow = "توحيد إضاءة الورقة وإزالة الظلال"
    case document = "تحسين الوثيقة · Apple Document Enhancer"
    case sharp = "زيادة حدة النص"
}

struct ScanPage: Identifiable, Equatable {
    let id = UUID()
    let url: URL
    static let full = [CGPoint.zero, CGPoint(x: 1, y: 0), CGPoint(x: 1, y: 1), CGPoint(x: 0, y: 1)]
    let detected: [CGPoint]
    var corners: [CGPoint]
    var turns = 0
    var filter: ScanFilter = .original
    var steps: Set<PaperStep> = []
    var restoredURL: URL?
    var grid: [Float] = []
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
        let cached = editing || page.steps.isDisjoint(with: [.fsenet, .docres]) ? nil : page.restoredURL
        let source = try decode(cached ?? page.url, limit: limit)
        if editing { return UIImage(cgImage: source) }
        var image = CIImage(cgImage: source)
        if cached == nil, page.corners != ScanPage.full {
            guard ScanPage.valid(page.corners) else { throw SlideError("راجع زوايا الورقة.") }
            let p = page.corners.map { CIVector(x: $0.x * image.extent.width, y: (1-$0.y) * image.extent.height) }
            image = image.applyingFilter("CIPerspectiveCorrection", parameters: [
                "inputTopLeft": p[0], "inputTopRight": p[1], "inputBottomRight": p[2], "inputBottomLeft": p[3]])
        }
        if cached == nil, page.steps.contains(.flatten) {
            let landscape = image.extent.width > image.extent.height
            if landscape { image = image.oriented(.right) }
            let rect = image.extent.integral
            guard rect.width * rect.height < 36_000_000, let pixels = context.createCGImage(image, from: rect) else {
                throw SlideError("تعذر تجهيز الصورة للفرد.")
            }
            image = CIImage(cgImage: try PaperModel.flatten(pixels, grid: page.grid))
            if landscape { image = image.oriented(.left) }
        }
        for _ in 0..<page.turns { image = image.oriented(.right) }
        let bounds = image.extent.integral
        guard bounds.width > 1, bounds.height > 1, bounds.width * bounds.height < 36_000_000 else {
            throw SlideError("تعذر تصحيح المنظور. عدل الزوايا أو اختر الصورة كاملة.")
        }
        let mode = page.filter
        if mode != .original || page.steps.contains(.noise) {
            image = image.applyingFilter("CINoiseReduction", parameters: ["inputNoiseLevel": 0.012, "inputSharpness": 0.35])
        }
        if mode == .light || mode == .ink || page.steps.contains(.shadow) {
                // Estimate local paper brightness to preserve faint lines in shaded regions.
                let radius = max(bounds.width, bounds.height) / 55
                let paper = image.clampedToExtent().applyingGaussianBlur(sigma: radius).cropped(to: bounds)
                image = paper.applyingFilter("CIDivideBlendMode", parameters: [kCIInputBackgroundImageKey: image]).cropped(to: bounds)
        }
        if (mode != .original && mode != .light && mode != .ink) || page.steps.contains(.document) {
                image = image.applyingFilter("CIDocumentEnhancer", parameters: ["inputAmount": mode == .stamps ? 0.35 : 0.75])
        }
        if mode != .original || page.steps.contains(.sharp) {
            image = image.applyingFilter("CIUnsharpMask", parameters: [kCIInputRadiusKey: max(1,bounds.width/1500), kCIInputIntensityKey: 0.45])
        }
        let saturation = mode == .ink || mode == .gray ? 0.0 : (mode == .stamps ? 1.4 : 1.0)
        image = image.applyingFilter("CIExposureAdjust", parameters: ["inputEV": page.exposure])
            .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: saturation, kCIInputContrastKey: page.contrast])
        if mode == .ink { image = image.applyingFilter("CIColorThreshold", parameters: ["inputThreshold": page.threshold]) }
        guard let output = context.createCGImage(image, from: bounds) else { throw SlideError("تعذرت معالجة الصفحة.") }
        return UIImage(cgImage: output)
    }

    func manual(_ page: ScanPage, steps: Set<PaperStep>, compute: ScanCompute) throws -> ScanPage {
        var result = ScanPage(url: page.url, detected: page.detected, corners: page.corners)
        if steps.contains(.flatten) {
            guard let image = try render(result, limit: 1024).cgImage else { throw SlideError("تعذر تجهيز الصفحة.") }
            var portrait = CIImage(cgImage: image)
            if image.width > image.height { portrait = portrait.oriented(.right) }
            guard let input = context.createCGImage(portrait, from: portrait.extent) else { throw SlideError("تعذر تجهيز الصفحة.") }
            result.grid = try PaperModel.predict(input, using: compute)
        }
        var updated = page
        updated.restoredURL = nil
        if !steps.isDisjoint(with: [.fsenet, .docres]) {
            if steps.contains(.flatten) { result.steps = [.flatten] }
            guard var pixels = try render(result, limit: 4096).cgImage else { throw SlideError("تعذر تجهيز الصفحة.") }
            if steps.contains(.fsenet) {
                pixels = try autoreleasepool { try restore(pixels, name: "FSENet", compute: compute) }
            }
            if steps.contains(.docres) {
                pixels = try autoreleasepool { try restore(pixels, name: "DocRes", compute: compute) }
            }
            let url = page.url.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + ".png")
            guard let data = UIImage(cgImage: pixels).pngData() else { throw SlideError("تعذر حفظ المعالجة.") }
            try data.write(to: url, options: .atomic)
            updated.restoredURL = url
        }
        updated.steps = steps
        updated.grid = result.grid
        updated.filter = .original
        updated.exposure = 0
        updated.contrast = 1
        return updated
    }

    // Measure the cropped original so repeated taps never compound an earlier edit.
    func smartAdjust(_ page: ScanPage) throws -> ScanPage {
        try autoreleasepool {
            var result = page
            result.filter = .original
            result.grid = []
            result.restoredURL = nil
            result.steps = []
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

import CoreML
import CryptoKit

enum ScanCompute: String, CaseIterable {
    case automatic = "تلقائي · كل الوحدات المتاحة"
    case cpu = "CPU فقط"
    case gpu = "CPU و GPU"
    case neural = "CPU و Neural Engine"

    var units: MLComputeUnits {
        switch self {
        case .automatic: return .all
        case .cpu: return .cpuOnly
        case .gpu: return .cpuAndGPU
        case .neural: return .cpuAndNeuralEngine
        }
    }
}

enum PaperModel {
    static let folder = URL.applicationSupportDirectory.appendingPathComponent("AADD-v1.mlmodelc")
    static let files = [
        "metadata.json": "a40f9e48b0ddc8593d8c28f9da90a65ab610eaf60d4befaa5ac90af4244d9171",
        "model.mil": "da8b3ac2cdb27598e07abc4cd7f3142beb65e63ed885d787733db069119ecb06",
        "analytics/coremldata.bin": "58ca7ff84de7bd417563bc5c347a515a8a1bd41711caffee2c4e4ec33bdac48b",
        "coremldata.bin": "e44a8245d9b2919be22a3bb3e4d2bf51d779ab11a552575e06f1860ba4fa5ddc",
        "weights/weight.bin": "be70e08463c9ed719a84b5eabf45b6b3c3054e59622f62c3646c04c5a97b445d"
    ]

    static func prepare() async throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: folder.path) { return }
        let base = "https://huggingface.co/BitesBytesLab/AADD-UVDoc-CoreML/resolve/e65d6ade6001717b932475f26bf05f052994f0bd/uvdoc_grid.mlmodelc/"
        let staging = folder.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + ".mlmodelc")
        defer { try? fm.removeItem(at: staging) }
        for (path, digest) in files {
            let (data, _) = try await URLSession.shared.data(from: URL(string: base + path)!)
            guard SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == digest else {
                throw SlideError("تعذر التحقق من ملفات فرد الورقة. أعد المحاولة عند توفر الإنترنت.")
            }
            let file = staging.appendingPathComponent(path)
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: file)
        }
        do { try fm.moveItem(at: staging, to: folder) }
        catch { if !fm.fileExists(atPath: folder.path) { throw error } }
    }

    static func predict(_ image: CGImage, using compute: ScanCompute) throws -> [Float] {
        let config = MLModelConfiguration()
        config.computeUnits = compute.units
        let model = try MLModel(contentsOf: folder, configuration: config)
        let value = try MLFeatureValue(cgImage: image, pixelsWide: 488, pixelsHigh: 712, pixelFormatType: kCVPixelFormatType_32BGRA, options: [.cropAndScale: 2])
        let input = try MLDictionaryFeatureProvider(dictionary: ["image": value])
        let output = try model.prediction(from: input)
        guard let grid = output.featureValue(for: "grid_2d")?.multiArrayValue,
              grid.shape.map(\.intValue) == [1,2,45,31] else { throw SlideError("تعذر قراءة شبكة تصحيح الورقة.") }
        var values = [Float]()
        for channel in 0..<2 {
            for y in 0..<45 {
                for x in 0..<31 {
                    let number = grid[[0, NSNumber(value: channel), NSNumber(value: y), NSNumber(value: x)]].floatValue
                    guard number.isFinite else { throw SlideError("تعذر تحديد انحناء الصفحة.") }
                    values.append(number)
                }
            }
        }
        return values
    }

    // Remap the full-size original from the small normalized UVDoc sampling grid.
    static func flatten(_ image: CGImage, grid: [Float]) throws -> CGImage {
        let w = image.width, h = image.height
        let space = CGColorSpaceCreateDeviceRGB()
        let flags = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        guard grid.count == 2790, w > 1, h > 1,
              let source = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 4*w, space: space, bitmapInfo: flags),
              let target = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 4*w, space: space, bitmapInfo: flags),
              let src = source.data?.assumingMemoryBound(to: UInt8.self),
              let dst = target.data?.assumingMemoryBound(to: UInt8.self) else { throw SlideError("تعذر تجهيز الصفحة للفرد.") }
        source.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        for y in 0..<h {
            let v = Float(y)*44/Float(h-1)
            let row = min(43,Int(v))
            let fy = v-Float(row)
            for x in 0..<w {
                let u = Float(x)*30/Float(w-1)
                let col = min(29,Int(u))
                let fx = u-Float(col)
                func position(_ offset: Int, _ length: Int) -> Float {
                    let i = offset + row*31 + col
                    let top = grid[i]*(1-fx) + grid[i+1]*fx
                    let bottom = grid[i+31]*(1-fx) + grid[i+32]*fx
                    return min(1,max(0,(top*(1-fy) + bottom*fy + 1)*0.5))*Float(length-1)
                }
                let px = position(0,w), py = position(1395,h)
                let ix = min(w-2,Int(px)), iy = min(h-2,Int(py))
                let dx = px-Float(ix), dy = py-Float(iy)
                let index = 4*(iy*w+ix)
                for c in 0..<4 {
                    let a = index+c, b = a+4*w
                    let top = Float(src[a])*(1-dx) + Float(src[a+4])*dx
                    let bottom = Float(src[b])*(1-dx) + Float(src[b+4])*dx
                    dst[4*(y*w+x)+c] = UInt8(clamping: Int((top*(1-dy)+bottom*dy).rounded()))
                }
            }
        }
        guard let result = target.makeImage() else { throw SlideError("تعذر فرد الورقة.") }
        return result
    }
}

// Perform inference once per manual edit. The source file remains available for undo and recropping.
private extension ScanEngine {
    func restore(_ source: CGImage, name: String, compute: ScanCompute) throws -> CGImage {
        let directory = ProcessInfo.processInfo.environment["SCAN_MODEL_DIR"].map { URL(fileURLWithPath: $0) }
            ?? Bundle.main.bundleURL
        let config = MLModelConfiguration()
        config.computeUnits = compute.units
        let model = try MLModel(contentsOf: directory.appendingPathComponent(name + ".mlmodelc"), configuration: config)
        let failure = SlideError("تعذرت معالجة الصفحة بواسطة " + name)
        let original = CIImage(cgImage: source)
        let bounds = original.extent
        let square = CGRect(x: 0, y: 0, width: 256, height: 256)
        func predict(_ pixels: CGImage) throws -> CIImage {
            let value = try MLFeatureValue(cgImage: pixels, pixelsWide: 256, pixelsHigh: 256,
                                           pixelFormatType: kCVPixelFormatType_32BGRA, options: [.cropAndScale: 2])
            let input = try MLDictionaryFeatureProvider(dictionary: ["image": value])
            let output = try model.prediction(from: input)
            guard let buffer = output.featureValue(for: "restored")?.imageBufferValue else { throw failure }
            return CIImage(cvPixelBuffer: buffer)
        }
        if name == "FSENet" {
            // Only transfer smooth lighting changes. Keep full-resolution ink and seal detail.
            let small = original.applyingFilter("CILanczosScaleTransform", parameters: [
                kCIInputScaleKey: 256 / bounds.height, kCIInputAspectRatioKey: bounds.height / bounds.width])
            guard let pixels = context.createCGImage(small, from: square) else { throw failure }
            func illumination(_ image: CIImage) -> CIImage {
                image.clampedToExtent().applyingGaussianBlur(sigma: 4).cropped(to: square)
                    .applyingFilter("CIColorMatrix", parameters: ["inputBiasVector": CIVector(x: 0.04, y: 0.04, z: 0.04, w: 0)])
            }
            let target = illumination(try predict(pixels)).applyingFilter("CIExposureAdjust", parameters: ["inputEV": -2])
            let gain = illumination(CIImage(cgImage: pixels)).applyingFilter("CIDivideBlendMode",
                parameters: [kCIInputBackgroundImageKey: target]).clampedToExtent()
                .transformed(by: CGAffineTransform(scaleX: bounds.width / 256, y: bounds.height / 256))
            let corrected = gain.applyingFilter("CIMultiplyBlendMode", parameters: [kCIInputBackgroundImageKey: original])
                .applyingFilter("CIExposureAdjust", parameters: ["inputEV": 2])
            guard let output = context.createCGImage(corrected, from: bounds) else { throw failure }
            return output
        }
        // Deblur native pixels in overlapping patches, discarding the 16px halo on every edge.
        guard let canvas = CGContext(data: nil, width: source.width, height: source.height, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { throw failure }
        let padded = original.clampedToExtent()
        for y in stride(from: 0, to: source.height, by: 224) {
            for x in stride(from: 0, to: source.width, by: 224) {
                try Task.checkCancellation()
                try autoreleasepool {
                    let rect = CGRect(x: x - 16, y: y - 16, width: 256, height: 256)
                    guard let patch = context.createCGImage(padded, from: rect),
                          let center = context.createCGImage(try predict(patch), from: square.insetBy(dx: 16, dy: 16))
                        else { throw failure }
                    canvas.draw(center, in: rect.insetBy(dx: 16, dy: 16))
                }
            }
        }
        guard let output = canvas.makeImage() else { throw failure }
        return output
    }
}
