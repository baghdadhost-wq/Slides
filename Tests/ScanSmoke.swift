import UIKit
import PDFKit
import ZIPFoundation

struct SlideError: Error {
    let message: String
    init(_ message: String) { self.message = message }
}

@main
enum ScanSmoke {
    static func main() async throws {
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: temp) }
        let root = temp.appendingPathComponent("وثائق")
        let sub = root.appendingPathComponent("مجلد داخلي")
        try fm.createDirectory(at: sub.appendingPathComponent("فارغ"), withIntermediateDirectories: true)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: 600, height: 800), format: format).image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 600, height: 800))
            UIColor.black.setFill()
            for y in stride(from: 120, to: 650, by: 48) { ctx.fill(CGRect(x: 80, y: y, width: 440, height: 6)) }
        }
        let engine = ScanEngine.shared
        var page = try await engine.add(image.pngData()!, in: temp)
        page.corners = [CGPoint(x:0.1,y:0.1), CGPoint(x:0.9,y:0.1), CGPoint(x:0.9,y:0.9), CGPoint(x:0.1,y:0.9)]
        var grid: [Float] = []
        for channel in 0...1 {
            for y in 0...44 {
                for x in 0...30 { grid.append(channel == 0 ? Float(x)/15-1 : Float(y)/22-1) }
            }
        }
        let flat = try PaperModel.flatten(image.cgImage!, grid: grid)
        precondition(flat.width == 600 && flat.height == 800)
        let baseline = try await engine.render(page)
        for step in PaperStep.allCases where step != .flatten {
            let single = try await engine.manual(page, steps: [step], compute: .cpu)
            precondition(single.steps == [step] && single.filter == .original)
            let preview = try await engine.render(single)
            if step == .fsenet || step == .docres {
                precondition(single.restoredURL != nil && preview.size == baseline.size)
                print("Passed", step.rawValue, preview.size)
            }
        }
        if ProcessInfo.processInfo.environment["VERIFY_AADD"] == "1" {
            try await PaperModel.prepare()
            let combined = try await engine.manual(page, steps: Set(PaperStep.allCases), compute: .cpu)
            precondition(combined.grid.count == 2790)
            _ = try await engine.render(combined)
            print("AADD Core ML and all processing stages passed")
        }
        let adjusted = try await engine.smartAdjust(page)
        let repeated = try await engine.smartAdjust(adjusted)
        precondition(adjusted == repeated && adjusted.corners == page.corners)
        for color in [UIColor.blue, UIColor(white: 0.55, alpha: 1)] {
            let test = UIGraphicsImageRenderer(size: image.size, format: format).image { ctx in
                image.draw(at: .zero)
                color.setFill()
                ctx.fill(CGRect(x: 0, y: 0, width: color == .blue ? 70 : 230, height: 800))
            }
            let input = try await engine.add(test.pngData()!, in: temp, scanned: true)
            let output = try await engine.smartAdjust(input)
            precondition(output.filter == (color == .blue ? .stamps : .light))
            _ = try await engine.render(output)
        }
        for filter in ScanFilter.allCases {
            page.filter = filter
            let result = try await engine.render(page)
            precondition(result.size.width < 600 && result.size.height > result.size.width)
        }
        let pdf = try ScanStorage.destination(in: sub, name: "مستند", suffix: "pdf")
        let jpg = try ScanStorage.destination(in: sub, name: "صورة", suffix: "jpg")
        var rotated = page
        rotated.turns = 1
        try await engine.save([page, rotated], destination: pdf)
        try await engine.save([rotated], destination: jpg)
        precondition(PDFDocument(url: pdf)?.pageCount == 2)
        let saved = UIImage(contentsOfFile: jpg.path)!
        precondition(saved.size.width > saved.size.height)
        let duplicate = try? ScanStorage.destination(in: sub, name: "مستند", suffix: "pdf")
        precondition(duplicate == nil)


        // Use distinct page sizes and an asymmetric ink mark to catch ordering, blank and flipped output.
        let fixture = temp.appendingPathComponent("fixture.pdf")
        let box = CGRect(x: 0, y: 0, width: 360, height: 540)
        try UIGraphicsPDFRenderer(bounds: box).writePDF(to: fixture) { writer in
            writer.beginPage()
            UIColor.white.setFill()
            writer.cgContext.fill(box)
            UIColor.black.setFill()
            writer.cgContext.fill(CGRect(x: 20, y: 20, width: 100, height: 100))
            ("مرحبا بالعالم" as NSString).draw(at: CGPoint(x: 140, y: 180), withAttributes: [.font: UIFont.systemFont(ofSize: 21)])
        }
        let ordered = temp.appendingPathComponent("ordered.pdf")
        try ScanStorage.mergePDF([fixture, pdf], to: ordered)
        let book = try ScanStorage.openPDF(ordered)
        precondition(book.pageCount == 3 && book.page(at: 0)!.bounds(for: .mediaBox) == box)
        precondition(book.page(at: 0)!.string?.isEmpty == false)
        func samples(_ url: URL) throws -> [UInt8] {
            let input = try ScanStorage.openPDF(url)
            let canvas = CGContext(data: nil, width: 360, height: 540, bitsPerComponent: 8, bytesPerRow: 360,
                                   space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)!
            canvas.setFillColor(gray: 1, alpha: 1)
            canvas.fill(box)
            input.page(at: 0)!.draw(with: .mediaBox, to: canvas)
            let pixels = canvas.data!.assumingMemoryBound(to: UInt8.self)
            return [pixels[60*360+60], pixels[480*360+60], pixels[60*360+300]]
        }
        let ink = try samples(fixture)
        precondition(ink.min()! < 32 && ink.max()! > 220)
        for tone in PDFTone.allCases {
            let path = temp.appendingPathComponent("mark-" + tone.rawValue + ".pdf")
            try ScanStorage.compressPDF(fixture, to: path, options: PDFSettings(dpi: 96, tone: tone))
            let dots = try samples(path)
            precondition(Swift.zip(ink, dots).allSatisfy { abs(Int($0.0) - Int($0.1)) < 24 })
        }

        let prior = try Data(contentsOf: fixture)
        let shared = try ScanStorage.sharePDF(fixture)
        defer { try? fm.removeItem(at: shared.deletingLastPathComponent()) }
        let unchanged = try Data(contentsOf: fixture)
        precondition(prior == unchanged)
        let sharedInk = try samples(shared)
        precondition(sharedInk == ink)
        for file in [pdf, ordered, shared, temp.appendingPathComponent("mark-" + PDFTone.mono.rawValue + ".pdf")] {
            let bytes = try Data(contentsOf: file)
            for word in ["Quartz PDFContext","iPhone OS","Mac OS X","iPadOS","pdf-lib","OpenAI"] {
                precondition(bytes.range(of: Data(word.utf8)) == nil, "Unexpected PDF metadata: " + word)
            }
        }
        print("PDF export profile passed with unchanged originals and matching rendered marks")
        let original = try Data(contentsOf: pdf)
        let imported = try ScanStorage.importPDF(pdf, into: root)
        let second = try ScanStorage.importPDF(pdf, into: root)
        precondition(imported != second)
        try ScanStorage.remove(second, library: root)
        let merged = root.appendingPathComponent("دمج.pdf")
        try ScanStorage.mergePDF([imported,pdf], to: merged)
        try ScanStorage.verifyPDF(merged, count: 4)
        let inputs = try ScanStorage.list(root)
        precondition(inputs.count == 3)
        let top = try ScanStorage.list(root, recursive: false)
        precondition(top.count == 2)
        for tone in PDFTone.allCases {
            let config = PDFSettings(dpi: 96, quality: 0.45, tone: tone)
            let copy = temp.appendingPathComponent(tone.rawValue + ".pdf")
            try ScanStorage.compressPDF(pdf, to: copy, options: config)
            let result = try ScanStorage.openPDF(copy)
            precondition(result.pageCount == 2)
            let bounds = result.page(at: 0)!.bounds(for: .mediaBox)
            precondition(bounds.height > bounds.width)
            let preview = result.page(at: 0)!.thumbnail(of: CGSize(width: 200,height: 300), for: .mediaBox)
            precondition(preview.cgImage != nil)
        }
        let report = try ScanStorage.compressGroup(inputs, under: root, options: PDFSettings(dpi: 72, tone: .mono)) { _ in }
        print(report)
        try ScanStorage.verifyPDF(root.appendingPathComponent("نسخ مضغوطة/مجلد داخلي/مستند.pdf"), count: 2)
        let untouched = try Data(contentsOf: pdf)
        precondition(untouched == original)
        let remaining = try ScanStorage.list(root, skipOutputs: true)
        precondition(remaining.count == 3)
        try ScanStorage.relocate(imported, to: sub, name: "منقول", library: root)
        try ScanStorage.remove(sub.appendingPathComponent("منقول.pdf"), library: root)
        let dir = root.appendingPathComponent("جديد", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: false)
        try ScanStorage.relocate(dir, to: sub, name: "تغيير", library: root)
        let moved = sub.appendingPathComponent("تغيير", isDirectory: true)
        do {
            try ScanStorage.relocate(sub, to: moved, library: root)
            preconditionFailure("recursive move allowed")
        } catch is SlideError {}
        try ScanStorage.remove(moved, library: root)
        print("PDF import, ordered merge, three compression modes, nested batch, moves and deletion passed")


        let boxMoves = temp.appendingPathComponent("نقل جماعي", isDirectory: true)
        let a = boxMoves.appendingPathComponent("أ", isDirectory: true)
        let nested = a.appendingPathComponent("فرع", isDirectory: true)
        let b = boxMoves.appendingPathComponent("ب", isDirectory: true)
        try fm.createDirectory(at: nested, withIntermediateDirectories: true)
        try fm.createDirectory(at: b, withIntermediateDirectories: true)
        let note = boxMoves.appendingPathComponent("نص.txt")
        let conflict = b.appendingPathComponent("نص.txt")
        try Data("أصل".utf8).write(to: note)
        try Data("قديم".utf8).write(to: conflict)
        try fm.copyItem(at: pdf, to: nested.appendingPathComponent("صفحات.pdf"))
        for invalid in [b, a, nested, temp, boxMoves] {
            do {
                _ = try ScanStorage.moveItems([a, note], to: invalid, library: boxMoves)
                preconditionFailure("invalid destination allowed")
            } catch is SlideError {}
            precondition(fm.fileExists(atPath: nested.path) && fm.fileExists(atPath: note.path))
        }
        let oldNote = try Data(contentsOf: conflict)
        precondition(oldNote == Data("قديم".utf8))
        try fm.removeItem(at: conflict)
        _ = try ScanStorage.moveItems([a, note], to: b, library: boxMoves)
        precondition(!fm.fileExists(atPath: a.path) && !fm.fileExists(atPath: note.path))
        precondition(fm.contentsEqual(atPath: pdf.path, andPath: b.appendingPathComponent("أ/فرع/صفحات.pdf").path))
        _ = try ScanStorage.moveItems([conflict], to: boxMoves, library: boxMoves)
        let noteData = try Data(contentsOf: note)
        precondition(noteData == Data("أصل".utf8))
        print("Mixed batch move, parent move, nested contents, conflict and invalid targets passed")

        let zip = try ScanStorage.archive(root)
        defer { try? fm.removeItem(at: zip.deletingLastPathComponent()) }

        let restoreParent = temp.appendingPathComponent("الاستعادة", isDirectory: true)
        try fm.createDirectory(at: restoreParent, withIntermediateDirectories: true)
        let restored = try ScanStorage.restoreZIP(zip, into: restoreParent)
        precondition(restored.lastPathComponent == "وثائق")
        let again = try ScanStorage.restoreZIP(zip, into: restoreParent)
        precondition(again.lastPathComponent == "وثائق (2)")
        for path in try fm.subpathsOfDirectory(atPath: root.path) {
            let src = root.appendingPathComponent(path)
            var directory: ObjCBool = false
            precondition(fm.fileExists(atPath: src.path, isDirectory: &directory))
            for tree in [restored, again] {
                let copy = tree.appendingPathComponent(path)
                var flag: ObjCBool = false
                precondition(fm.fileExists(atPath: copy.path, isDirectory: &flag))
                precondition(flag.boolValue == directory.boolValue)
                if !flag.boolValue { precondition(fm.contentsEqual(atPath: src.path, andPath: copy.path)) }
            }
        }
        let loose = temp.appendingPathComponent("متنوع.zip")
        try fm.zipItem(at: root, to: loose, shouldKeepParent: false)
        let unpacked = try ScanStorage.restoreZIP(loose, into: restoreParent)
        precondition(unpacked.lastPathComponent == "متنوع")
        precondition(fm.fileExists(atPath: unpacked.appendingPathComponent("مجلد داخلي/فارغ").path))
        let badZip = temp.appendingPathComponent("bad.zip")
        var corrupt = try Data(contentsOf: zip)
        corrupt.removeLast(10)
        try corrupt.write(to: badZip)
        do {
            _ = try ScanStorage.restoreZIP(badZip, into: restoreParent)
            preconditionFailure("incomplete archive was accepted")
        } catch {}
        let finished = try fm.contentsOfDirectory(atPath: restoreParent.path)
        precondition(finished.count == 3)
        print("ZIP restore passed: Arabic paths, nested and empty directories, byte equality, collisions, multiple roots and incomplete archive")

        let folder = temp.appendingPathComponent("expanded")
        try fm.unzipItem(at: zip, to: folder)
        for name in ["فارغ","صورة.jpg","مستند.pdf"] {
            let path = folder.appendingPathComponent("وثائق/مجلد داخلي/" + name)
            precondition(fm.fileExists(atPath: path.path))
        }
        print("Scan filters, perspective crop, rotation, PDF, JPEG and nested ZIP passed")
    }
}
