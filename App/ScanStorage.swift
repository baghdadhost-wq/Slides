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

