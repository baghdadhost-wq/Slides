import Foundation

@main
enum DLNASmoke {
    static func main() async throws {
        let receiver = try await DLNARenderer.connect(CommandLine.arguments[1])
        precondition(receiver.name == "Test TV")
        for revision in 1...2 {
            try await receiver.display(URL(string: "http://127.0.0.1/slide.jpg?v=\(revision)&test=1")!)
        }
        try await receiver.stop()
    }
}
