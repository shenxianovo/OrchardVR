import Darwin
import Foundation

// replayd identifies an unbundled capture client by executable path. Two instances
// competing for that identity interrupt each other's streams. Query the live sender
// over v1 instead when a debug command is run against its port.
struct LiveQuery {
    let socket: FileHandle

    init?(port: UInt16) throws {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        socket = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let result = withUnsafePointer(to: &address) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if result != 0 {
            if errno == ECONNREFUSED { return nil }
            throw POSIXError(.init(rawValue: errno) ?? .EIO)
        }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout.size(ofValue: yes)))
        var timeout = timeval(tv_sec: 10, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout.size(ofValue: timeout)))
        let (type, hello) = try message()
        guard type == 0x01, try JSONDecoder().decode([String: Int].self, from: hello)["version"] == 1
        else { throw SenderError("Expected HELLO v1") }
    }

    private func read(_ count: Int) throws -> Data {
        var result = Data()
        while result.count < count {
            guard let chunk = try socket.read(upToCount: min(65536, count - result.count)),
                  !chunk.isEmpty else { throw SenderError("Unexpected end of sender response") }
            result.append(chunk)
        }
        return result
    }

    private func message() throws -> (UInt8, Data) {
        let length = Int(try read(4).uint32(at: 0))
        guard length >= 1 else { throw SenderError("Empty sender response") }
        let type = try read(1)[0]
        return (type, try read(length - 1))
    }

    func windows() throws -> [WindowInfo] {
        let (type, payload) = try message()
        guard type == 0x02 else { throw SenderError("Expected WINDOWS after HELLO") }
        return try JSONDecoder().decode([WindowInfo].self, from: payload)
    }

    func snapshot(_ id: UInt32, to path: String) throws {
        _ = try windows()
        var payload = Data()
        payload.put(id)
        try socket.write(contentsOf: packet(0x10, payload))
        while true {
            let (type, data) = try message()
            if type == 0x02 { continue }
            if type == 0x04 { throw SenderError("Unknown window \(id)") }
            guard type == 0x03, data.count > 12, data.uint32(at: 0) == id else {
                throw SenderError("Expected FRAME for window \(id)")
            }
            try data.dropFirst(12).write(to: URL(fileURLWithPath: path), options: .atomic)
            log("snapshot window=\(id) path=\(path) source=server")
            return
        }
    }
}
