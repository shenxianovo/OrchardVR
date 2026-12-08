import Foundation

struct SenderError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

func log(_ message: String) {
    let line = message.components(separatedBy: .newlines).joined(separator: " ")
    FileHandle.standardError.write(Data((line + "\n").utf8))
}

extension Data {
    mutating func put<T: FixedWidthInteger>(_ value: T) {
        Swift.withUnsafeBytes(of: value.bigEndian) { append(contentsOf: $0) }
    }

    func uint32(at offset: Int) -> UInt32 {
        withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self).bigEndian }
    }

    func float(at offset: Int) -> Float { Float(bitPattern: uint32(at: offset)) }
}

func packet(_ type: UInt8, _ payload: Data) -> Data {
    var data = Data(capacity: 5 + payload.count)
    data.put(UInt32(1 + payload.count))
    data.append(type)
    data.append(payload)
    return data
}

struct EncodedFrame: Sendable {
    let width: UInt16
    let height: UInt16
    let png: Data
    let milliseconds: Double

    func packet(window: UInt32, seq: UInt32) -> Data {
        var data = Data(capacity: 17 + png.count)
        data.put(UInt32(13 + png.count))
        data.append(0x03)
        data.put(window)
        data.put(seq)
        data.put(width)
        data.put(height)
        data.append(png)
        return data
    }
}
