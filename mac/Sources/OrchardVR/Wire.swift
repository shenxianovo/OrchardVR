import Foundation
import OSLog

private let logger = Logger(subsystem: "dev.orchardvr.mac", category: "sender")

struct SenderError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

func log(_ message: String) {
    let line = message.components(separatedBy: .newlines).joined(separator: " ")
    logger.notice("\(line, privacy: .public)")
    FileHandle.standardError.write(Data((line + "\n").utf8))
}

extension Data {
    mutating func put<T: FixedWidthInteger>(_ value: T) {
        Swift.withUnsafeBytes(of: value.bigEndian) { append(contentsOf: $0) }
    }

    func uint32(at offset: Int) -> UInt32 {
        withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self).bigEndian }
    }
}

func packet(_ type: UInt8, _ payload: Data) -> Data {
    var data = Data(capacity: 5 + payload.count)
    data.put(UInt32(1 + payload.count))
    data.append(type)
    data.append(payload)
    return data
}
