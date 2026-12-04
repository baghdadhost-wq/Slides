import Foundation
import CoreGraphics
import ImageIO

@main
enum PhotoSmoke {
    static func main() {
        let ctx = CGContext(data: nil, width: 400, height: 300, bitsPerComponent: 8,
                            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 400, height: 300))
        let source = ctx.makeImage()!
        func decode(_ photo: DLNAPhoto) -> CGImage {
            let src = CGImageSourceCreateWithData(photo.bytes as CFData, nil)!
            return CGImageSourceCreateImageAtIndex(src, 0, nil)!
        }
        func brightness(_ image: CGImage, x: Int, y: Int) -> UInt8 {
            let crop = image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1))!
            let c = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8,
                              bytesPerRow: 1, space: CGColorSpaceCreateDeviceGray(),
                              bitmapInfo: CGImageAlphaInfo.none.rawValue)!
            c.draw(crop, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return c.data!.assumingMemoryBound(to: UInt8.self).pointee
        }
        for height in [720, 1080, 1440, 2160] {
            let width = height * 16 / 9
            for mode in [PhotoFit.fit, .fill] {
                let photo = PhotoSettings(mode: mode, height: height).render(source)!
                let image = decode(photo)
                precondition(photo.width == width && photo.height == height)
                precondition(image.width == width && image.height == height)
                precondition(brightness(image, x: width/2, y: height/2) > 240)
                let edge = brightness(image, x: 8, y: height/2)
                precondition(mode == .fit ? edge < 15 : edge > 240)
            }
        }
        let original = decode(PhotoSettings(mode: .original, height: 2160).render(source)!)
        precondition(original.width == 400 && original.height == 300)
        let blank = decode(PhotoSettings.default.render(nil)!)
        precondition(blank.width == 1920 && blank.height == 1080)
        precondition(brightness(blank, x: 960, y: 540) < 15)
        print("DLNA photo geometry verified")
    }
}
