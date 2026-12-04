import Foundation
import CoreGraphics
import VideoToolbox

// Manual live-stream tuning. Defaults match the previous fixed behaviour.
struct VideoSettings: Equatable {
    var height = 1080          // 360, 720 or 1080 (16:9)
    var fps = 30
    var megabits = 4
    var paddingKBps = 180      // null-packet padding for TVs that prebuffer by byte count
    var width: Int { height * 16 / 9 }
    var bitrate: Int { megabits * 1_000_000 }
    var paddingPackets: Int {
        guard paddingKBps > 0 else { return 0 }
        let perFrame = Double(paddingKBps) * 1000 / Double(max(fps, 1)) / 188
        return min(1024, max(1, Int(perFrame.rounded(.up))))
    }
    static let `default` = VideoSettings()
}

// Capture only the rendered audience image. Reuse its pixel buffer between changes.
final class AudienceVideo {
    let queue = DispatchQueue(label: "Slides.AudienceVideo")
    private var timer: DispatchSourceTimer?
    private var session: VTCompressionSession?
    private var pixel: CVPixelBuffer?
    private var firstTick: Double?
    private var changed = false
    private var lastKey: Int64 = -1
    private let settings: VideoSettings
    private var width: Int { settings.width }
    private var height: Int { settings.height }
    init(_ settings: VideoSettings = .default) { self.settings = settings }
    var output: ((Data, Int64, Bool) -> Void)?
    var failed: (() -> Void)?

    func update(_ image: CGImage?) {
        queue.async {
            var buffer: CVPixelBuffer?
            let attrs = [kCVPixelBufferCGImageCompatibilityKey: true, kCVPixelBufferCGBitmapContextCompatibilityKey: true] as CFDictionary
            guard CVPixelBufferCreate(nil, self.width, self.height, kCVPixelFormatType_32BGRA, attrs, &buffer) == 0, let buffer else { self.fail(); return }
            CVPixelBufferLockBaseAddress(buffer, [])
            defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
            guard let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: self.width, height: self.height, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue) else { self.fail(); return }
            let w = CGFloat(self.width), h = CGFloat(self.height)
            context.setFillColor(gray: 0, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: w, height: h))
            if let image {
                let scale = min(w / CGFloat(image.width), h / CGFloat(image.height))
                let size = CGSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
                context.draw(image, in: CGRect(origin: CGPoint(x: (w-size.width)/2, y: (h-size.height)/2), size: size))
            }
            self.pixel = buffer
            self.changed = true
        }
    }

    func start() {
        queue.async {
            guard self.session == nil else { return }
            let status = VTCompressionSessionCreate(allocator: nil, width: Int32(self.width), height: Int32(self.height), codecType: kCMVideoCodecType_H264, encoderSpecification: nil, imageBufferAttributes: nil, compressedDataAllocator: nil, outputCallback: { ref, _, status, _, sample in
                guard let ref else { return }
                let owner = Unmanaged<AudienceVideo>.fromOpaque(ref).takeUnretainedValue()
                if status != noErr { owner.queue.async { owner.fail() }; return }
                if let sample { owner.consume(sample) }
            }, refcon: Unmanaged.passUnretained(self).toOpaque(), compressionSessionOut: &self.session)
            guard status == noErr, let session = self.session else { self.fail(); return }
            let properties: [CFString: Any] = [kVTCompressionPropertyKey_RealTime: true,
                kVTCompressionPropertyKey_AllowFrameReordering: false,
                kVTCompressionPropertyKey_ProfileLevel: kVTProfileLevel_H264_Main_AutoLevel,
                kVTCompressionPropertyKey_ExpectedFrameRate: self.settings.fps,
                kVTCompressionPropertyKey_AverageBitRate: self.settings.bitrate,
                kVTCompressionPropertyKey_MaxKeyFrameInterval: self.settings.fps * 2]
            guard VTSessionSetProperties(session, propertyDictionary: properties as CFDictionary) == noErr,
                  VTCompressionSessionPrepareToEncodeFrames(session) == noErr else { self.fail(); return }
            let timer = DispatchSource.makeTimerSource(queue: self.queue)
            timer.schedule(deadline: .now(), repeating: .nanoseconds(1_000_000_000 / max(self.settings.fps, 1)))
            timer.setEventHandler { [weak self] in self?.tick() }
            self.timer = timer; timer.resume()
        }
    }
    private func tick() {
        guard let session, let pixel else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if firstTick == nil { firstTick = now }
        let pts = Int64((now - (firstTick ?? now)) * 90_000)
        let second = pts / 90_000
        let props = (changed || second != lastKey) ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary : nil
        changed = false
        lastKey = second
        let result = VTCompressionSessionEncodeFrame(session, imageBuffer: pixel, presentationTimeStamp: CMTime(value: pts, timescale: 90000), duration: CMTime(value: 1, timescale: Int32(max(settings.fps, 1))), frameProperties: props, sourceFrameRefcon: nil, infoFlagsOut: nil)
        if result != noErr { fail() }
    }
    private func consume(_ sample: CMSampleBuffer) {
        guard let format = CMSampleBufferGetFormatDescription(sample), let block = CMSampleBufferGetDataBuffer(sample) else { return }
        let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[String:Any]]
        let key = attachments?.first?[kCMSampleAttachmentKey_NotSync as String] as? Bool != true
        var data = Data([0,0,0,1,9,0xf0])
        if key {
            for i in 0..<2 {
                var pointer: UnsafePointer<UInt8>?, size = 0
                guard CMVideoFormatDescriptionGetH264ParameterSetAtIndex(format, parameterSetIndex: i, parameterSetPointerOut: &pointer, parameterSetSizeOut: &size, parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil) == noErr, let pointer else { return }
                data.append(contentsOf: [0,0,0,1]); data.append(pointer, count: size)
            }
        }
        let length = CMBlockBufferGetDataLength(block)
        var bytes = [UInt8](repeating: 0, count: length)
        guard length > 0, CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: &bytes) == noErr else { return }
        var index = 0
        while index + 4 <= length {
            let size = bytes[index..<index+4].reduce(0) { ($0 << 8) | Int($1) }
            index += 4
            guard size > 0, size <= length - index else { return }
            data.append(contentsOf: [0,0,0,1]); data.append(contentsOf: bytes[index..<index+size]); index += size
        }
        let pts = CMTimeConvertScale(CMSampleBufferGetPresentationTimeStamp(sample), timescale: 90000, method: .default).value
        output?(data, pts, key)
    }
    private func fail() { close(); failed?() }
    private func close() {
        timer?.cancel(); timer = nil
        if let session { VTCompressionSessionInvalidate(session) }
        session = nil
    }
    func stop() { queue.async { self.close(); self.pixel = nil } }
}

// ISO/IEC 13818-1 single-program MPEG-TS: H.264 PID 256, PMT PID 4096.
struct AudienceTransport {
    private var counters: [Int: UInt8] = [:]
    private func byte(_ n: Int64) -> UInt8 { UInt8(truncatingIfNeeded: n) }
    private mutating func header(_ pid: Int, start: Bool, adaptation: Bool) -> [UInt8] {
        let cc = counters[pid, default: 0]
        counters[pid] = (cc + 1) & 15
        return [0x47, UInt8(pid >> 8) | (start ? 0x40 : 0), UInt8(truncatingIfNeeded: pid), (adaptation ? 0x30 : 0x10) | cc]
    }
    private mutating func table(_ pid: Int, section: [UInt8]) -> Data {
        var crc = UInt32.max
        for b in section {
            crc ^= UInt32(b) << 24
            for _ in 0..<8 { crc = (crc << 1) ^ (crc & 0x80000000 == 0 ? 0 : 0x04c11db7) }
        }
        var p = header(pid, start: true, adaptation: false) + [0] + section
        for shift in [24,16,8,0] { p.append(UInt8(truncatingIfNeeded: crc >> shift)) }
        return Data(p + Array(repeating: 255, count: 188-p.count))
    }
    mutating func packetize(_ frame: Data, pts: Int64, key: Bool) -> Data {
        var out = Data()
        if key {
            out.append(table(0, section: [0,0xb0,13,0,1,0xc1,0,0,0,1,0xf0,0]))
            out.append(table(4096, section: [2,0xb0,18,0,1,0xc1,0,0,0xe1,0,0xf0,0,0x1b,0xe1,0,0xf0,0]))
        }
        let t = pts + 9000
        var pes = Data([0,0,1,0xe0,0,0,0x80,0x80,5,0x21 | byte((t >> 29) & 14),byte(t >> 22),byte(t >> 14) | 1,byte(t >> 7),byte(t << 1) | 1])
        pes.append(frame)
        var offset = 0
        while offset < pes.count {
            let first = offset == 0
            let count = min(first ? 176 : 184, pes.count-offset)
            let padding = 184-count
            out.append(contentsOf: header(256, start: first, adaptation: padding > 0))
            if padding > 0 {
                out.append(UInt8(padding-1))
                if padding >= 2 {
                    out.append(first ? (key ? 0x50 : 0x10) : 0)
                    if first { out.append(contentsOf: [byte(pts >> 25),byte(pts >> 17),byte(pts >> 9),byte(pts >> 1),byte(pts << 7) | 0x7e,0]) }
                    out.append(contentsOf: repeatElement(UInt8.max, count: padding-(first ? 8 : 2)))
                }
            }
            out.append(pes.subdata(in: offset..<(offset+count))); offset += count
        }
        return out
    }
}
