import Foundation
import Network
@preconcurrency import ScreenCaptureKit

@MainActor
final class Server {
    private let listener: NWListener
    private var clients = [Int: Client]()
    private var nextClient = 0
    private var windows = [UInt32: Window]()
    private var list = [WindowInfo]()
    private var windowsPacket = packet(0x02, Data("[]".utf8))
    private var captures = [UInt32: Capture]()
    private var generations = [UInt32: UUID]()
    private var sequences = [UInt32: UInt32]()
    private var workers = [UInt32: Task<Void, Never>]()
    private var polling: Task<Void, Never>?
    private var stopping = false

    init(port: UInt16) throws {
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: port)!)
        listener = try NWListener(using: params)
    }

    func start(onFailure: @escaping @MainActor (Error) -> Void) async throws {
        try await refresh()
        listener.newConnectionHandler = { [weak self] conn in
            MainActor.assumeIsolated { [weak self] in
                guard let self, !stopping else { conn.cancel(); return }
                nextClient += 1
                let client = Client(id: nextClient, connection: conn, server: self)
                clients[client.id] = client
                log("connect client=\(client.id) peer=\(conn.endpoint)")
                client.start(windows: windowsPacket)
            }
        }
        listener.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated { [weak self] in
                switch state {
                case .ready: log("listen host=127.0.0.1 port=\(self?.listener.port?.rawValue ?? 0)")
                case .failed(let error): onFailure(error)
                default: break
                }
            }
        }
        listener.start(queue: .main)
        polling = Task {
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                do { try await refresh() } catch { log("windows_error error=\(error.localizedDescription)") }
            }
        }
    }

    private func refresh() async throws {
        let current = try await Window.read()
        guard !stopping else { return }
        windows = current
        let updated = listedWindows(current)
        if list != updated {
            windowsPacket = try packet(0x02, JSONEncoder().encode(updated))
            list = updated
            for client in clients.values { client.control(windowsPacket) }
        }
        for client in clients.values {
            if let id = client.subscription, current[id] == nil { windowClosed(id, client) }
        }
        for id in captures.keys where current[id]?.info.pixels != captures[id]?.size { reconcile(id) }
        sequences = sequences.filter { current[$0.key] != nil }
    }

    func receive(_ data: Data, from client: Client) throws {
        let id = data.uint32(at: 1)
        switch (data[0], data.count) {
        case (0x10, 5):
            log("subscribe client=\(client.id) window=\(id)")
            if let old = client.subscription, old != id {
                client.subscription = nil
                client.clearFrame()
                reconcile(old)
            }
            guard let window = windows[id], window.listed || client.subscription == id
            else { windowClosed(id, client); return }
            if client.subscription == id { return }
            client.subscription = id
            if let capture = captures[id], let cached = capture.lastPacket,
               capture.size == window.info.pixels { client.frame(cached) }
            reconcile(id)
        case (0x11, 15), (0x12, 21):
            let pointer = data[0] == 0x11
            guard let target = windows[id], target.listed else {
                log("\(pointer ? "pointer" : "scroll") client=\(client.id) window=\(id) ignored=unavailable")
                return
            }
            let input: Input = pointer ? .pointer(action: data[5], button: data[6])
                                       : .scroll(dx: data.float(at: 13), dy: data.float(at: 17))
            let offset = pointer ? 7 : 5
            try input.post(window: target, x: data.float(at: offset), y: data.float(at: offset + 4), client: client.id)
        default: throw SenderError("Unknown message type or incorrect payload length")
        }
    }

    private func windowClosed(_ id: UInt32, _ client: Client) {
        var payload = Data()
        payload.put(id)
        client.clearFrame()
        client.subscription = nil
        client.control(packet(0x04, payload))
        reconcile(id)
    }

    func disconnected(_ client: Client, reason: String) {
        clients.removeValue(forKey: client.id)
        log("disconnect client=\(client.id) reason=\(reason)")
        if let id = client.subscription { reconcile(id) }
    }

    // Exactly one lifecycle worker per window. Re-evaluate demand after every async SCStream operation.
    private func reconcile(_ id: UInt32) {
        guard workers[id] == nil else { return }
        workers[id] = Task {
            await syncCapture(id)
            workers.removeValue(forKey: id)
        }
    }

    private func syncCapture(_ id: UInt32) async {
        while true {
            let wanted = !stopping && clients.values.contains { $0.subscription == id }
            if !wanted || windows[id] == nil {
                guard let old = captures.removeValue(forKey: id) else { return }
                generations.removeValue(forKey: id)
                await old.stop()
                log("capture_stop window=\(id)")
                continue
            }
            guard let window = windows[id] else { return }
            do {
                if let capture = captures[id] {
                    let size = window.info.pixels
                    guard capture.size != size else { return }
                    capture.lastPacket = nil
                    try await capture.stream.updateConfiguration(configuration(size))
                    capture.size = size
                    log("capture_resize window=\(id) width=\(Int(size.width)) height=\(Int(size.height))")
                } else {
                    let generation = UUID()
                    let capture = try Capture(window: window) { [weak self] frame in
                        guard let self, generations[id] == generation else { return }
                        publish(frame, id: id)
                    } failed: { [weak self] error in
                        Task { @MainActor [weak self] in
                            guard let self, generations[id] == generation else { return }
                            failed(id, error)
                        }
                    }
                    captures[id] = capture
                    generations[id] = generation
                    try await capture.stream.startCapture()
                    capture.beginStats(id: id)
                    log("capture_start window=\(id) width=\(Int(capture.size.width)) height=\(Int(capture.size.height))")
                }
            } catch { failed(id, error) }
        }
    }

    private func failed(_ id: UInt32, _ error: Error) {
        let nsError = error as NSError
        if nsError.domain == SCStreamErrorDomain, nsError.code == SCStreamError.Code.noCaptureSource.rawValue {
            for client in clients.values where client.subscription == id { windowClosed(id, client) }
            return
        }
        log("capture_error window=\(id) error=\(error.localizedDescription)")
        for client in clients.values where client.subscription == id { client.close("capture failed") }
    }

    private func publish(_ frame: EncodedFrame, id: UInt32) {
        guard let capture = captures[id], let size = windows[id]?.info.pixels,
              CGFloat(frame.width) == size.width, CGFloat(frame.height) == size.height else { return }
        capture.frames += 1
        capture.bytes += frame.png.count
        capture.milliseconds += frame.milliseconds
        let seq = (sequences[id] ?? 0) &+ 1
        sequences[id] = seq
        let data = frame.packet(window: id, seq: seq)
        capture.lastPacket = data
        for client in clients.values where client.subscription == id {
            if client.frame(data) { capture.sendDrops += 1 }
        }
    }

    func stop() async {
        stopping = true
        listener.cancel()
        polling?.cancel()
        for client in clients.values { client.close("shutdown") }
        for id in captures.keys { reconcile(id) }
        for task in workers.values { await task.value }
        log("shutdown captures=\(captures.count)")
    }
}
