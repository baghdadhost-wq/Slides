import Foundation

@main
enum DLNASmoke {
    static func main() async throws {
        let discovered = try await DLNARenderer.discover(host: "127.0.0.1", port: UInt16(CommandLine.arguments[2])!)
        precondition(discovered.count == 1 && discovered[0].location.absoluteString == CommandLine.arguments[1])
        let receiver = try await DLNARenderer.connect(CommandLine.arguments[1])
        precondition(receiver.name == "Test TV")
        for revision in 1...2 {
            try await receiver.display(URL(string: "http://127.0.0.1/slide.jpg?v=\(revision)&test=1")!, resolution: (1920, 1080))
        }
        try await receiver.display(URL(string: "http://127.0.0.1/live.ts")!, live: true)
        try await receiver.stop()
    }
}
