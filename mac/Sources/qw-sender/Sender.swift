import AppKit
import ApplicationServices
@preconcurrency import ScreenCaptureKit

enum Mode {
    case server, list, snapshot(UInt32, String)
}

@main struct Sender {
    @MainActor static func main() async {
        do { try await run() }
        catch {
            log("error \(error)")
            exit(EXIT_FAILURE)
        }
    }

    @MainActor private static func run() async throws {
        var port: UInt16 = 47380
        var mode = Mode.server
        var args = Array(CommandLine.arguments.dropFirst())[...]
        let usage = "qw-sender [--port 1..65535] [--list | --snapshot <windowId> <path.png>]"
        while let arg = args.popFirst() {
            switch arg {
            case "--port":
                guard let value = args.popFirst(), let n = UInt16(value), n > 0 else { throw SenderError(usage) }
                port = n
            case "--list":
                guard case .server = mode else { throw SenderError(usage) }
                mode = .list
            case "--snapshot":
                guard case .server = mode, let raw = args.popFirst(), let id = UInt32(raw),
                      let path = args.popFirst() else { throw SenderError(usage) }
                mode = .snapshot(id, path)
            case "-h", "--help": print(usage); return
            default: throw SenderError(usage)
            }
        }

        log("permissions screen_capture=\(CGPreflightScreenCaptureAccess()) accessibility=\(AXIsProcessTrusted()) post_event=\(CGPreflightPostEventAccess())")
        switch mode {
        case .list:
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            let windows: [WindowInfo]
            if let query = try LiveQuery(port: port) { windows = try query.windows() }
            else { windows = listedWindows(try await Window.read()) }
            print(String(decoding: try encoder.encode(windows), as: UTF8.self))
        case .snapshot(let id, let path):
            if let query = try LiveQuery(port: port) {
                try query.snapshot(id, to: path)
                return
            }
            guard let window = try await Window.read()[id], window.listed else { throw SenderError("Unknown window \(id)") }
            let image = try await SCScreenshotManager.captureImage(
                contentFilter: SCContentFilter(desktopIndependentWindow: window.source),
                configuration: configuration(window.info.pixels))
            try pngData(image).write(to: URL(fileURLWithPath: path), options: .atomic)
            log("snapshot window=\(id) width=\(image.width) height=\(image.height) path=\(path)")
        case .server:
            let server = try Server(port: port)
            let (reasons, finish) = AsyncStream<(any Error)?>.makeStream()
            let signals = [SIGINT, SIGTERM].map { number in
                signal(number, SIG_IGN)
                let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
                source.setEventHandler { finish.yield(nil) }
                source.resume()
                return source
            }
            defer { signals.forEach { $0.cancel() }; finish.finish() }
            try await server.start { error in finish.yield(error) }
            for await reason in reasons {
                await server.stop()
                if let reason { throw reason }
                break
            }
        }
    }
}
