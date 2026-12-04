import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

enum PhotoFit: String, CaseIterable {
    case original, fit, fill
    var title: String {
        switch self {
        case .original: return "الحجم الأصلي"
        case .fit: return "ملاءمة الشاشة"
        case .fill: return "ملء الشاشة (قص الحواف)"
        }
    }
}

struct PhotoSettings: Equatable {
    var mode: PhotoFit = .fit
    var height: Int = 1080
    static let `default` = PhotoSettings()
    var canvasHeight: Int { [720, 1080, 1440, 2160].contains(height) ? height : 1080 }
    var canvasWidth: Int { canvasHeight * 16 / 9 }

    func render(_ source: CGImage?) -> DLNAPhoto? {
        let width = mode == .original ? (source?.width ?? canvasWidth) : canvasWidth
        let height = mode == .original ? (source?.height ?? canvasHeight) : canvasHeight
        guard width > 0, height > 0,
              let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        let w = CGFloat(width), h = CGFloat(height)
        ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.interpolationQuality = .high
        if let source {
            let sw = CGFloat(source.width), sh = CGFloat(source.height)
            let scale = mode == .fill ? max(w/sw, h/sh) : min(w/sw, h/sh)
            let dw = sw * scale, dh = sh * scale
            ctx.draw(source, in: CGRect(x: (w-dw)/2, y: (h-dh)/2, width: dw, height: dh))
        }
        guard let image = ctx.makeImage() else { return nil }
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.90] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return DLNAPhoto(bytes: data as Data, width: width, height: height)
    }
}

struct DLNAPhoto {
    let bytes: Data
    let width: Int
    let height: Int
}
