import Foundation

actor ADB {
    private let port = "tcp:47380"

    func check() -> String {
        let paths = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":")
        let candidates = ["/opt/homebrew/bin/adb"] + paths.map { "\($0)/adb" }
        guard let executable = candidates.first(where: FileManager.default.isExecutableFile(atPath:)) else {
            return "未检测到 Quest"
        }
        do {
            let devices = try run(executable, ["devices", "-l"]).split(separator: "\n").map {
                $0.split(whereSeparator: \.isWhitespace)
            }.filter { $0.count >= 2 && $0[1] == "device" }
            let quest = devices.first { $0.contains { $0.lowercased().contains("quest") } }
            // Only a Quest gets the reverse mapping: any app on another device could read the desktop through it.
            guard let device = quest?.first else { return "未检测到 Quest" }
            let target = ["-s", String(device), "reverse"]
            let mappings = try run(executable, target + ["--list"])
            if !mappings.split(separator: "\n").contains(where: {
                $0.split(whereSeparator: \.isWhitespace).suffix(2).elementsEqual([Substring(port), Substring(port)])
            }) {
                _ = try run(executable, target + [port, port])
                log("adb_reverse_created device=\(device) port=\(port)")
            }
            return "USB 转发已就绪"
        } catch {
            return "adb 检查失败 · \(error)"
        }
    }

    private func run(_ path: String, _ arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let output = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard process.terminationStatus == 0 else { throw SenderError(output) }
        return output
    }
}
