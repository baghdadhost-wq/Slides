import Foundation
import ZIPFoundation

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


import UIKit
import PDFKit
import ImageIO
import UniformTypeIdentifiers

enum PDFTone: String, CaseIterable {
    case color = "ملون", gray = "رمادي", mono = "أبيض وأسود"
}

struct PDFSettings {
    var dpi = 150
    var quality = 0.68
    var tone = PDFTone.color
    var threshold = 165.0
}

extension ScanStorage {
    static func inside(_ item: URL, _ folder: URL) -> Bool {
        let a = item.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        let b = folder.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        return a.starts(with: b)
    }

    static func list(_ folder: URL, directories: Bool = false, recursive: Bool = true, skipOutputs: Bool = false) throws -> [URL] {
        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .isRegularFileKey]
        let items = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles])
        var result = [URL]()
        for item in items.sorted(by: { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }) {
            let info = try item.resourceValues(forKeys: keys)
            if info.isSymbolicLink == true { continue }
            if info.isDirectory == true {
                if skipOutputs && fm.fileExists(atPath: item.appendingPathComponent(".compressed").path) { continue }
                if directories { result.append(item) }
                if recursive { result += try list(item, directories: directories, skipOutputs: skipOutputs) }
            } else if !directories && info.isRegularFile == true && item.pathExtension.lowercased() == "pdf" {
                result.append(item)
            }
        }
        return result
    }

    static func relocate(_ item: URL, to folder: URL, name: String? = nil, library: URL = root) throws {
        guard inside(folder, library), inside(item, library), !inside(library, item), !inside(folder, item)
        else { throw SlideError("لا يمكن نقل المجلد إلى نفسه أو إلى أحد مجلداته.") }
        let suffix = item.hasDirectoryPath ? "" : item.pathExtension
        let stem = suffix.isEmpty ? item.lastPathComponent : item.deletingPathExtension().lastPathComponent
        let target = try destination(in: folder, name: name ?? stem, suffix: suffix)
        try FileManager.default.moveItem(at: item, to: target)
    }

    static func remove(_ item: URL, library: URL = root) throws {
        guard inside(item, library), !inside(library, item) else { throw SlideError("لا يمكن حذف هذا المجلد.") }
        try FileManager.default.removeItem(at: item)
    }

    static func available(_ parent: URL, _ stem: String, suffix: String = "") throws -> URL {
        var index = 1
        while true {
            let base = index == 1 ? stem : stem + " (\(index))"
            let candidate = parent.appendingPathComponent(base + (suffix.isEmpty ? "" : "." + suffix))
            if !FileManager.default.fileExists(atPath: candidate.path) {
                return try destination(in: parent, name: base, suffix: suffix)
            }
            index += 1
        }
    }

    static func importPDF(_ url: URL, into parent: URL) throws -> URL {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let fm = FileManager.default
        let temp = parent.appendingPathComponent("." + UUID().uuidString + ".pdf")
        defer { try? fm.removeItem(at: temp) }
        try fm.copyItem(at: url, to: temp)
        guard let doc = PDFDocument(url: temp), doc.isLocked || doc.pageCount > 0 else { throw SlideError("ملف PDF غير صالح.") }
        let stem = url.deletingPathExtension().lastPathComponent.replacingOccurrences(of: ":", with: "-")
        let target = try available(parent, stem, suffix: "pdf")
        try fm.moveItem(at: temp, to: target)
        return target
    }

    static func openPDF(_ url: URL) throws -> PDFDocument {
        guard let doc = PDFDocument(url: url), !doc.isLocked, doc.pageCount > 0 else {
            throw SlideError("ملف تالف أو مقفل بكلمة مرور.")
        }
        return doc
    }

    static func verifyPDF(_ file: URL, count: Int) throws {
        let doc = try openPDF(file)
        guard doc.pageCount == count, (0..<count).allSatisfy({ doc.page(at: $0) != nil }) else {
            throw SlideError("تعذر التحقق من كل الصفحات.")
        }
    }

    static func mergePDF(_ files: [URL], to target: URL) throws {
        guard files.count >= 2 else { throw SlideError("حدد ملفين على الأقل.") }
        let fm = FileManager.default
        let temp = target.deletingLastPathComponent().appendingPathComponent("." + UUID().uuidString + ".pdf")
        defer { try? fm.removeItem(at: temp) }
        let output = PDFDocument()
        var sources = [PDFDocument]()
        for file in files {
            let doc = try openPDF(file)
            guard doc.allowsDocumentAssembly else { throw SlideError("لا يسمح الملف بالدمج " + file.lastPathComponent) }
            sources.append(doc)
            for i in 0..<doc.pageCount {
                try Task.checkCancellation()
                guard let page = doc.page(at: i)?.copy() as? PDFPage else { throw SlideError("تعذر نسخ الصفحة.") }
                output.insert(page, at: output.pageCount)
            }
        }
        guard withExtendedLifetime(sources, { output.write(to: temp) }) else { throw SlideError("تعذر حفظ الدمج.") }
        try applyExportProfile(temp, pages: output.pageCount)
        try fm.moveItem(at: temp, to: target)
    }

    static func compressPDF(_ file: URL, to target: URL, options: PDFSettings) throws {
        let doc = try openPDF(file)
        guard doc.allowsPrinting else { throw SlideError("الملف محمي من الطباعة.") }
        let temp = target.deletingLastPathComponent().appendingPathComponent("." + UUID().uuidString + ".pdf")
        defer { try? FileManager.default.removeItem(at: temp) }
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 595, height: 842))
        var failure: Error?
        try renderer.writePDF(to: temp) { writer in
            for index in 0..<doc.pageCount {
                do {
                    try Task.checkCancellation()
                    try autoreleasepool {
                        guard let page = doc.page(at: index) else { throw SlideError("صفحة غير قابلة للقراءة.") }
                        var size = page.bounds(for: .cropBox).size
                        if abs(page.rotation) % 180 == 90 { size = CGSize(width: size.height, height: size.width) }
                        guard size.width > 0, size.height > 0, size.width <= 14400, size.height <= 14400 else {
                            throw SlideError("مقاس الصفحة غير صالح.")
                        }
                        let scale = min(CGFloat(options.dpi)/72, 5600/max(size.width,size.height), sqrt(18_000_000/(size.width*size.height)))
                        let w = max(1, Int((size.width*scale).rounded()))
                        let h = max(1, Int((size.height*scale).rounded()))
                        let rgb = options.tone == .color
                        let space = rgb ? CGColorSpaceCreateDeviceRGB() : CGColorSpaceCreateDeviceGray()
                        let alpha: CGImageAlphaInfo = rgb ? .noneSkipLast : .none
                        let failed = SlideError("تعذر ضغط الصفحة \(index + 1).")
                        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                                  space: space, bitmapInfo: alpha.rawValue) else { throw failed }
                        let bounds = CGRect(origin: .zero, size: size)
                        ctx.scaleBy(x: CGFloat(w)/size.width, y: CGFloat(h)/size.height)
                        ctx.setFillColor(gray: 1, alpha: 1)
                        ctx.fill(bounds)
                        page.draw(with: .cropBox, to: ctx)
                        let image: CGImage
                        if options.tone == .mono {
                            guard let raw = ctx.data?.assumingMemoryBound(to: UInt8.self) else { throw failed }
                            let stride = (w + 7)/8
                            var bits = [UInt8](repeating: 0, count: stride*h)
                            let level = UInt8(options.threshold)
                            let row = ctx.bytesPerRow
                            for y in 0..<h {
                                for x in 0..<w where raw[y*row+x] >= level {
                                    bits[y*stride+x/8] |= 0x80 >> (x%8)
                                }
                            }
                            guard let provider = CGDataProvider(data: Data(bits) as CFData),
                                  let bw = CGImage(width: w, height: h, bitsPerComponent: 1, bitsPerPixel: 1,
                                    bytesPerRow: stride, space: space, bitmapInfo: CGBitmapInfo(rawValue: 0),
                                    provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else { throw failed }
                            image = bw
                        } else {
                            let bytes = NSMutableData()
                            guard let bitmap = ctx.makeImage(),
                                  let dest = CGImageDestinationCreateWithData(bytes, UTType.jpeg.identifier as CFString, 1, nil) else { throw failed }
                            CGImageDestinationAddImage(dest, bitmap, [kCGImageDestinationLossyCompressionQuality: options.quality] as CFDictionary)
                            guard CGImageDestinationFinalize(dest), let provider = CGDataProvider(data: bytes),
                                  let jpeg = CGImage(jpegDataProviderSource: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { throw failed }
                            image = jpeg
                        }
                        writer.beginPage(withBounds: bounds, pageInfo: [:])
                        let output = writer.cgContext
                        output.saveGState()
                        output.translateBy(x: 0, y: size.height)
                        output.scaleBy(x: 1, y: -1)
                        output.draw(image, in: bounds)
                        output.restoreGState()
                    }
                } catch { failure = error; break }
            }
        }
        if let failure { throw failure }
        try applyExportProfile(temp, pages: doc.pageCount)
        try FileManager.default.moveItem(at: temp, to: target)
    }
}

extension ScanStorage {
    static func compressGroup(_ files: [URL], under folder: URL, options: PDFSettings,
                              progress: (String) -> Void) throws -> String {
        guard !files.isEmpty else { throw SlideError("لا توجد ملفات PDF.") }
        let fm = FileManager.default
        let group = files.count > 1
        let out = group ? try available(folder, "نسخ مضغوطة") : folder
        if group {
            try fm.createDirectory(at: out, withIntermediateDirectories: false)
            try Data().write(to: out.appendingPathComponent(".compressed"))
        }
        var before: Int64 = 0, after: Int64 = 0
        var failed = [String]()
        var saved = 0
        var path = out.lastPathComponent
        defer { if group && saved == 0 { try? fm.removeItem(at: out) } }
        for (index, file) in files.enumerated() {
            try Task.checkCancellation()
            progress("ضغط \(index+1) من \(files.count) · " + file.lastPathComponent)
            do {
                try autoreleasepool {
                    guard inside(file, folder) else { throw SlideError("الملف خارج المجلد.") }
                    var parent = out
                    if group {
                        for component in file.deletingLastPathComponent().standardizedFileURL.pathComponents.dropFirst(folder.standardizedFileURL.pathComponents.count) {
                            parent.appendPathComponent(component, isDirectory: true)
                        }
                        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
                    }
                    let stem = file.deletingPathExtension().lastPathComponent + (group ? "" : " - مضغوط")
                    let target = try available(parent, stem, suffix: "pdf")
                    let input = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                    try compressPDF(file, to: target, options: options)
                    let output = try target.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                    before += Int64(input)
                    after += Int64(output)
                    saved += 1
                    if !group { path = target.lastPathComponent }
                }
            } catch is CancellationError { throw CancellationError() }
            catch { failed.append(file.lastPathComponent + " — " + error.localizedDescription) }
        }
        let old = ByteCountFormatter.string(fromByteCount: before, countStyle: .file)
        let new = ByteCountFormatter.string(fromByteCount: after, countStyle: .file)
        var report = saved == 0 ? "لم تحفظ أي نسخة." : "تم حفظ \(saved) في \(path)\nقبل الضغط \(old)\nبعد الضغط \(new)"
        if saved > 0 && after >= before { report += "\nلم يقل الحجم. جرب دقة أقل أو احتفظ بالأصل." }
        if !failed.isEmpty { report += "\nتعذر ضغط \(failed.count)\n" + failed.prefix(6).joined(separator: "\n") }
        return report
    }
}

// ZIPFoundation can stop iteration at an encrypted or damaged entry.
// Verify the declared count before publishing the staged tree.
extension ScanStorage {
    private static func zipCount(_ source: URL) throws -> UInt64 {
        let bad = SlideError("ملف ZIP غير مكتمل أو مقسم إلى أجزاء.")
        let handle = try FileHandle(forReadingFrom: source)
        defer { try? handle.close() }
        let length = try handle.seekToEnd()
        let n = Int(min(length, 65535 + 22 + 20))
        try handle.seek(toOffset: length - UInt64(n))
        guard n >= 22, let tail = try handle.read(upToCount: n), tail.count == n else { throw bad }
        func number(_ data: Data, _ i: Int, _ bytes: Int) -> UInt64 {
            var result: UInt64 = 0
            for j in 0..<bytes { result |= UInt64(data[i+j]) << (8*j) }
            return result
        }
        for i in stride(from: n-22, through: 0, by: -1) where tail[i] == 0x50 {
            guard number(tail,i,4) == 0x06054b50, number(tail,i+20,2) == UInt64(n-i-22) else { continue }
            guard number(tail,i+4,4) == 0 else { throw bad }
            if i >= 20 && number(tail,i-20,4) == 0x07064b50 {
                let offset = number(tail,i-12,8)
                guard offset < length else { throw bad }
                try handle.seek(toOffset: offset)
                guard let record = try handle.read(upToCount: 56), record.count == 56,
                      number(record,0,4) == 0x06064b50, number(record,16,8) == 0 else { throw bad }
                return number(record,32,8)
            }
            return number(tail,i+10,2)
        }
        throw bad
    }

    static func restoreZIP(_ source: URL, into parent: URL, progress: (Int, UInt64) -> Void = { _,_ in }) throws -> URL {
        let access = source.startAccessingSecurityScopedResource()
        defer { if access { source.stopAccessingSecurityScopedResource() } }
        let fm = FileManager.default
        let expected = try zipCount(source)
        guard expected > 0 else { throw SlideError("الأرشيف فارغ.") }
        let archive = try Archive(url: source, accessMode: .read)
        let stage = parent.appendingPathComponent(".restore-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: stage, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: stage) }
        var count = 0
        let capacity = try? parent.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity
        var remaining = UInt64(max(0, (capacity ?? Int.max) - 16*1024*1024))
        let damaged = SlideError("الأرشيف تالف أو مشفر أو يحتوي على عناصر غير مدعومة. لم يتم استيراد أي جزء منه.")
        for entry in archive {
            try Task.checkCancellation()
            count += 1
            if count == 1 || count % 25 == 0 || UInt64(count) == expected { progress(count, expected) }
            try autoreleasepool {
                let path = entry.path.replacingOccurrences(of: "\\", with: "/")
                let parts = path.split(separator: "/").filter { $0 != "." }
                guard !path.hasPrefix("/"), !path.utf8.contains(0), !parts.contains(".."),
                      parts.first?.hasSuffix(":") != true, entry.type != .symlink else {
                    throw SlideError("يحتوي الأرشيف على رابط أو مسار غير آمن.")
                }
                if parts.isEmpty && entry.type == .directory { return }
                guard !parts.isEmpty else { throw damaged }
                let output = stage.appendingPathComponent(parts.joined(separator: "/"), isDirectory: entry.type == .directory)
                guard inside(output, stage), !inside(stage, output) else { throw damaged }
                if entry.type == .directory {
                    try fm.createDirectory(at: output, withIntermediateDirectories: true)
                    return
                }
                guard entry.uncompressedSize <= remaining else { throw SlideError("مساحة الجهاز لا تكفي لفك الأرشيف.") }
                remaining -= entry.uncompressedSize
                try fm.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
                guard !fm.fileExists(atPath: output.path), fm.createFile(atPath: output.path, contents: nil) else {
                    throw SlideError("تعذر إنشاء ملف أو تكرر مساره داخل الأرشيف.")
                }
                let file = try FileHandle(forWritingTo: output)
                defer { try? file.close() }
                var written: UInt64 = 0
                let crc = try archive.extract(entry, bufferSize: 65536) { data in
                    try Task.checkCancellation()
                    guard UInt64(data.count) <= entry.uncompressedSize - written else { throw damaged }
                    try file.write(contentsOf: data)
                    written += UInt64(data.count)
                }
                guard written == entry.uncompressedSize, crc == entry.checksum else { throw damaged }
            }
        }
        guard UInt64(count) == expected else { throw damaged }
        try Task.checkCancellation()
        let roots = try fm.contentsOfDirectory(at: stage, includingPropertiesForKeys: [.isDirectoryKey])
        // A folder exported by Slides already has its own top-level directory.
        let single = roots.count == 1 && roots[0].hasDirectoryPath && !roots[0].lastPathComponent.hasPrefix(".")
        let payload = single ? roots[0] : stage
        var stem = single ? payload.lastPathComponent : source.deletingPathExtension().lastPathComponent
        if stem.isEmpty || stem.hasPrefix(".") || stem.contains(":") { stem = "أرشيف مستورد" }
        let target = try available(parent, stem)
        try fm.moveItem(at: payload, to: target)
        return target
    }
}

extension ScanStorage {
    // Selection and drag both operate on siblings. Validate the whole batch before changing any path.
    static func moveItems(_ items: [URL], to folder: URL, library: URL = root) throws -> String {
        let fm = FileManager.default
        guard let first = items.first, inside(folder, library),
              try folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else {
            throw SlideError("اختر مجلدا صالحا للنقل.")
        }
        let source = first.deletingLastPathComponent().standardizedFileURL
        let destination = folder.resolvingSymlinksInPath().standardizedFileURL
        guard source.resolvingSymlinksInPath().path != destination.path else {
            throw SlideError("العناصر موجودة في هذا المجلد بالفعل.")
        }
        var plan = [(URL, URL)]()
        var names = Set<String>()
        for item in items {
            guard item.deletingLastPathComponent().standardizedFileURL.path == source.path,
                  inside(item, library), !inside(library, item), !inside(destination, item),
                  fm.fileExists(atPath: item.path),
                  try item.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
                throw SlideError("تأكد من وجود العناصر ومن عدم نقل مجلد إلى نفسه أو أحد مجلداته الفرعية.")
            }
            let target = destination.appendingPathComponent(item.lastPathComponent, isDirectory: item.hasDirectoryPath)
            guard names.insert(item.lastPathComponent).inserted, !fm.fileExists(atPath: target.path) else {
                throw SlideError("الاسم «\(item.lastPathComponent)» موجود في الوجهة. لم ينقل أي عنصر.")
            }
            plan.append((item, target))
        }
        var completed = [(URL, URL)]()
        do {
            for (old, new) in plan {
                try fm.moveItem(at: old, to: new)
                completed.append((old, new))
            }
        } catch {
            var left = 0
            for (old, new) in completed.reversed() {
                do { try fm.moveItem(at: new, to: old) } catch { left += 1 }
            }
            if left > 0 { throw SlideError("توقف النقل. بقي \(left) من العناصر في المجلد الجديد. راجع المجلدين.") }
            throw error
        }
        return "تم نقل \(items.count) إلى «\(folder.lastPathComponent)»."
    }
}

import JavaScriptCore

// This is an export preset, not a provenance assertion or a digital signature.
// Only rewrite a newly rendered file or a temporary copy. Never mutate the imported original.
extension ScanStorage {
    private static let pdfLibrary: String? = {
        let location = ProcessInfo.processInfo.environment["SCAN_MODEL_DIR"].map { URL(fileURLWithPath: $0) }
            ?? Bundle.main.bundleURL
        return try? String(contentsOf: location.appendingPathComponent("pdf-lib.min.js"), encoding: .utf8)
    }()

    private static let profileScript = """
async function exportDocument(bytes) {
  const {PDFDocument, PDFName, PDFString, PDFDict, PDFRef, PDFStream} = PDFLib;
  const pdf = await PDFDocument.load(bytes, {updateMetadata:false, parseSpeed:Infinity, throwOnInvalidObject:true});
  const ctx = pdf.context;
  const key = name => PDFName.of(name);
  const objects = ctx.enumerateIndirectObjects();
  const metadata = new Set();
  for (const [ref, value] of objects) {
    const dict = value instanceof PDFStream ? value.dict : value;
    if (!(dict instanceof PDFDict)) continue;
    if (dict.has(key("ByteRange")) || String(dict.get(key("Type"))) === "/Sig")
      throw Error("SIGNED");
    const xmp = dict.get(key("Metadata"));
    if (xmp instanceof PDFRef && ctx.lookup(xmp) instanceof PDFStream) metadata.add(xmp);
    dict.delete(key("Metadata"));
    if (value instanceof PDFStream && String(dict.get(key("Type"))) === "/Metadata") metadata.add(ref);
  }
  metadata.forEach(ref => ctx.delete(ref));
  const original = ctx.trailerInfo.Info;
  const info = ctx.obj({
    Author: PDFString.of("Lenovo"),
    Creator: PDFString.of("Microsoft Word"),
    Producer: PDFString.of("Microsoft Word")
  });
  if (original instanceof PDFRef && ctx.lookup(original) instanceof PDFDict) ctx.assign(original, info);
  else ctx.trailerInfo.Info = ctx.register(info);
  return pdf.save({addDefaultPage:false, updateFieldAppearances:false, objectsPerTick:Infinity, useObjectStreams:false});
}
exportDocument(inputPDF).then(function(output) { globalThis.resultPDF = output; },
    function(error) { globalThis.exportFailure = String(error); });
"""

    static func applyExportProfile(_ file: URL, pages: Int) throws {
        let failed = SlideError("تعذر تجهيز نسخة PDF. يمكنك مشاركة الملف الأصلي من قائمة الملف.")
        guard let library = pdfLibrary, let js = JSContext(), let context = js.jsGlobalContextRef else { throw failed }
        let source = try Data(contentsOf: file, options: .mappedIfSafe)
        guard let array = JSObjectMakeTypedArray(context, kJSTypedArrayTypeUint8Array, source.count, nil),
              let buffer = JSObjectGetTypedArrayBytesPtr(context, array, nil) else { throw failed }
        source.copyBytes(to: buffer.assumingMemoryBound(to: UInt8.self), count: source.count)
        js.setObject(JSValue(jsValueRef: array, in: js), forKeyedSubscript: "inputPDF" as NSString)
        js.evaluateScript(library)
        guard js.exception == nil else { throw failed }
        js.evaluateScript(profileScript)
        let error = js.objectForKeyedSubscript("exportFailure")?.toString() ?? ""
        if error.contains("SIGNED") || error.lowercased().contains("encrypted") {
            throw SlideError("الملف موقع رقميا أو مشفر. شارك الأصل للحفاظ على التوقيع والحماية.")
        }
        guard js.exception == nil, let value = js.objectForKeyedSubscript("resultPDF"), value.isObject,
              let output = JSValueToObject(context, value.jsValueRef, nil) else { throw failed }
        let size = JSObjectGetTypedArrayByteLength(context, output, nil)
        let offset = JSObjectGetTypedArrayByteOffset(context, output, nil)
        guard size > 0, let memory = JSObjectGetTypedArrayBytesPtr(context, output, nil) else { throw failed }
        try withExtendedLifetime(js) {
            try Data(bytesNoCopy: memory.advanced(by: offset), count: size, deallocator: .none).write(to: file, options: .atomic)
        }
        try verifyPDF(file, count: pages)
        guard let attrs = PDFDocument(url: file)?.documentAttributes,
              attrs[PDFDocumentAttribute.authorAttribute] as? String == "Lenovo",
              attrs[PDFDocumentAttribute.creatorAttribute] as? String == "Microsoft Word",
              attrs[PDFDocumentAttribute.producerAttribute] as? String == "Microsoft Word"
        else { throw failed }
    }

    static func sharePDF(_ source: URL) throws -> URL {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let copy = folder.appendingPathComponent(source.lastPathComponent)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        do {
            try fm.copyItem(at: source, to: copy)
            let count = try openPDF(copy).pageCount
            try applyExportProfile(copy, pages: count)
            return copy
        } catch {
            try? fm.removeItem(at: folder)
            throw error
        }
    }
}
