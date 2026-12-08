import Foundation
import Network

@MainActor
final class Client {
    let id: Int
    var subscription: UInt32?
    private let connection: NWConnection
    private weak var server: Server?
    private var closed = false
    private var sending = false
    private var controls = [Data]()
    private var pendingFrame: Data?

    init(id: Int, connection: NWConnection, server: Server) {
        self.id = id
        self.connection = connection
        self.server = server
    }

    func start(windows: Data) {
        connection.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated { [weak self] in
                if case .failed(let error) = state { self?.close(error.localizedDescription) }
            }
        }
        connection.start(queue: .main)
        control(packet(0x01, Data(#"{"version":1}"#.utf8)))
        control(windows)
        read(4, header: true)
    }

    // Each NWConnection callback runs on the main queue passed to start(queue:).
    private func read(_ length: Int, header: Bool) {
        connection.receive(minimumIncompleteLength: length, maximumLength: length) {
            [weak self] data, _, complete, error in
            MainActor.assumeIsolated { [weak self] in
                guard let self, !closed else { return }
                guard let data, data.count == length else { close(error?.localizedDescription ?? "eof"); return }
                do {
                    if header {
                        let count = Int(data.uint32(at: 0))
                        guard [5, 15, 21].contains(count) else { throw SenderError("Invalid message length \(count)") }
                        read(count, header: false)
                    } else {
                        try server?.receive(data, from: self)
                        if complete || error != nil { close(error?.localizedDescription ?? "eof") }
                        else { read(4, header: true) }
                    }
                } catch { close(String(describing: error)) }
            }
        }
    }

    func control(_ data: Data) {
        // Only the latest list is needed between two ordered subscription/close events.
        if data[4] == 0x02, controls.last?[4] == 0x02 {
            controls[controls.count - 1] = data
        } else { controls.append(data) }
        flush()
    }

    @discardableResult func frame(_ data: Data) -> Bool {
        let replaced = pendingFrame != nil
        pendingFrame = data
        flush()
        return replaced
    }

    func clearFrame() { pendingFrame = nil }

    private func flush() {
        guard !sending, !closed else { return }
        let next: Data
        if !controls.isEmpty { next = controls.removeFirst() }
        else if let frame = pendingFrame { next = frame; pendingFrame = nil }
        else { return }
        sending = true
        connection.send(content: next, completion: .contentProcessed { [weak self] error in
            MainActor.assumeIsolated { [weak self] in
                guard let self, !closed else { return }
                if let error { close(error.localizedDescription); return }
                sending = false
                flush()
            }
        })
    }

    func close(_ reason: String) {
        guard !closed else { return }
        closed = true
        pendingFrame = nil
        controls.removeAll()
        connection.cancel()
        server?.disconnected(self, reason: reason)
    }
}
