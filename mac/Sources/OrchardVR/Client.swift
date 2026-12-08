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
    private var video = [Data]()
    private var sendingVideo = false
    private var needsFormat = true
    private var waitingIDR = true
    private var draining = false
    private var recovering = false

    init(id: Int, connection: NWConnection, server: Server) {
        self.id = id
        self.connection = connection
        self.server = server
    }

    func start(displays: Data) {
        connection.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated { [weak self] in
                if case .failed(let error) = state { self?.close(error.localizedDescription) }
            }
        }
        connection.start(queue: .main)
        control(packet(0x01, Data(#"{"version":2}"#.utf8)))
        control(displays)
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
                        guard count == 5 else { throw SenderError("Invalid message length \(count)") }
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
        controls.append(data)
        flush()
    }

    func resetVideo() {
        video.removeAll()
        needsFormat = true
        waitingIDR = true
        draining = false
        recovering = false
    }

    // A missing reference invalidates the entire queued GOP for this peer.
    func frame(_ data: Data, format: Data?) -> Int {
        if draining { return 1 }
        if video.count + (sendingVideo ? 1 : 0) >= 3 {
            let dropped = video.count + 1
            video.removeAll()
            draining = true
            recovering = true
            waitingIDR = true
            return dropped
        }
        if waitingIDR {
            guard let format else { return recovering ? 1 : 0 }
            if needsFormat { controls.append(format); needsFormat = false }
            waitingIDR = false
            recovering = false
        }
        video.append(data)
        flush()
        return 0
    }

    private func flush() {
        guard !sending, !closed else { return }
        let next: Data
        if !controls.isEmpty { next = controls.removeFirst() }
        else if !video.isEmpty { next = video.removeFirst(); sendingVideo = true }
        else if draining {
            draining = false
            if let subscription { server?.requestIDR(subscription) }
            return
        }
        else { return }
        sending = true
        connection.send(content: next, completion: .contentProcessed { [weak self] error in
            MainActor.assumeIsolated { [weak self] in
                guard let self, !closed else { return }
                if let error { close(error.localizedDescription); return }
                sendingVideo = false
                sending = false
                flush()
            }
        })
    }

    func close(_ reason: String) {
        guard !closed else { return }
        closed = true
        video.removeAll()
        controls.removeAll()
        connection.cancel()
        server?.disconnected(self, reason: reason)
    }
}
