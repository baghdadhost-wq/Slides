import CoreGraphics
import Foundation

@main
enum LiveVideoSmoke {
    static func main() {
        let server = AudienceHTTP()
        let video = AudienceVideo()
        let context = CGContext(data: nil, width: 16, height: 9, bitsPerComponent: 8, bytesPerRow: 64, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 16, height: 9))
        let slide = context.makeImage()!
        video.output = { server.publishVideo($0, pts: $1, key: $2) }
        video.failed = { exit(1) }
        server.ready = { result in
            guard let url = try? result.get() else { exit(2) }
            try! url.absoluteString.write(toFile: CommandLine.arguments[1], atomically: true, encoding: .utf8)
            video.update(slide); video.start()
        }
        server.start(loopback: true)
        var blank = false
        Timer.scheduledTimer(withTimeInterval: 0.75, repeats: true) { _ in
            blank.toggle(); video.update(blank ? nil : slide)
        }
        RunLoop.main.run()
    }
}
