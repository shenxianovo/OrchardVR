import Foundation
import Network
@preconcurrency import ScreenCaptureKit

@MainActor
final class Server {
    private let listener: NWListener
    private var clients = [Int: Client]()
    private var nextClient = 0
    private var displays = [UInt32: Display]()
    private var list = [DisplayInfo]()
    private var displaysPacket = packet(0x02, Data("[]".utf8))
    private var captures = [UInt32: Capture]()
    private var stale = Set<UInt32>()
    private var generations = [UInt32: UUID]()
    private var sequences = [UInt32: UInt32]()
    private var workers = [UInt32: Task<Void, Never>]()
    private var polling: Task<Void, Never>?
    private let screens: VirtualScreens
    private var frameCounts = [UInt32: Int]()
    private var sampleTime = ProcessInfo.processInfo.systemUptime

    var connected: Bool { !clients.isEmpty }

    func sampleRates() -> [String] {
        let now = ProcessInfo.processInfo.systemUptime
        let elapsed = now - sampleTime
        defer { sampleTime = now; frameCounts.removeAll(keepingCapacity: true) }
        let subscribed = Set(clients.values.compactMap(\.subscription))
        return list.filter { subscribed.contains($0.id) }.map { info in
            let fps = Double(frameCounts[info.id, default: 0]) / elapsed
            return String(format: "%@ (%u) · %.1f fps", info.name, info.id, fps)
        }
    }

    private var onFailure: (@MainActor (Error) -> Void)?
    private var stopping = false

    init(port: UInt16, screens: VirtualScreens) throws {
        self.screens = screens
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: port)!)
        listener = try NWListener(using: params)
    }

    func start(onFailure: @escaping @MainActor (Error) -> Void) async throws {
        self.onFailure = onFailure
        try await refresh()
        guard !stopping else { return }
        listener.newConnectionHandler = { [weak self] conn in
            MainActor.assumeIsolated { [weak self] in
                guard let self, !stopping else { conn.cancel(); return }
                nextClient += 1
                let client = Client(id: nextClient, connection: conn, server: self)
                clients[client.id] = client
                log("connect client=\(client.id) peer=\(conn.endpoint)")
                client.start(displays: displaysPacket)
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
                // Enumeration can fail while macOS reconfigures displays; the next poll retries.
                do { try await refresh() } catch { log("display_refresh_error error=\(error)") }
            }
        }
    }

    private func refresh() async throws {
        let current = try await Display.read(virtualIDs: Set(screens.active.map(\.id)))
        guard !stopping else { return }
        displays = Dictionary(uniqueKeysWithValues: current.map { ($0.info.id, $0) })
        let updated = current.map(\.info)
        guard list != updated else { return }
        list = updated
        displaysPacket = try packet(0x02, JSONEncoder().encode(updated))
        for client in clients.values {
            client.control(displaysPacket)
            guard let id = client.subscription else { continue }
            if displays[id] == nil { displayGone(id, client) }
            else if let capture = captures[id], !matchesSize(capture) {
                client.resetVideo()
                reconcile(id)
            }
        }
        sequences = sequences.filter { displays[$0.key] != nil }
    }

    /// 虚拟屏被挤下线再回来后，原采集流要么停在下线时采到的画面（头显里看到的是主屏内容）、
    /// 桌面静止时不再出新帧，要么已因采集源消失而停止；都换一条新流，第一帧强制为关键帧。
    func restartCapture(_ id: UInt32) {
        log("capture_restart display=\(id)")
        if captures[id] != nil { stale.insert(id) }
        reconcile(id)
    }

    private func ownScreen(_ id: UInt32) -> Bool { screens.active.contains { $0.id == id } }

    /// 被挤下线的自家虚拟屏：保留订阅，不建采集流，回来时由 restartCapture 建。
    private func parked(_ id: UInt32) -> Bool { CGDisplayIsOnline(id) == 0 && ownScreen(id) }

    private func matchesSize(_ capture: Capture) -> Bool {
        let current = displays[capture.info.id]?.info
        return current?.pixelWidth == capture.info.pixelWidth && current?.pixelHeight == capture.info.pixelHeight
    }

    func receive(_ data: Data, from client: Client) throws {
        let id = data.uint32(at: 1)
        switch data[0] {
        case 0x10:
            log("subscribe client=\(client.id) display=\(id)")
            let old = client.subscription
            client.subscription = nil
            client.resetVideo()
            if let old, old != id { reconcile(old) }
            guard displays[id] != nil else { displayGone(id, client); return }
            client.subscription = id
            requestIDR(id)
            reconcile(id)
        case 0x11:
            if client.subscription == id { requestIDR(id) }
        default: throw SenderError("Unknown message type")
        }
    }

    func requestIDR(_ id: UInt32) {
        if let capture = captures[id], matchesSize(capture) { capture.output.requestIDR() }
    }

    private func displayGone(_ id: UInt32, _ client: Client) {
        log("display_gone display=\(id) client=\(client.id)")
        var payload = Data()
        payload.put(id)
        client.resetVideo()
        client.subscription = nil
        client.control(packet(0x05, payload))
        reconcile(id)
    }

    func disconnected(_ client: Client, reason: String) {
        clients.removeValue(forKey: client.id)
        log("disconnect client=\(client.id) reason=\(reason)")
        if let id = client.subscription { reconcile(id) }
    }

    // Exactly one lifecycle worker per display. Re-evaluate demand after every async SCStream operation.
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
            if let old = captures[id] {
                if wanted && matchesSize(old) && !stale.contains(id) { return }
                captures.removeValue(forKey: id)
                stale.remove(id)
                generations.removeValue(forKey: id)
                await old.stop()
                continue
            }
            guard wanted, let display = displays[id], !parked(id) else { return }
            let generation = UUID()
            do {
                let capture = try Capture(display: display) { [weak self] result in
                    DispatchQueue.main.async { [weak self] in
                        guard let self, generations[id] == generation, let capture = captures[id],
                              matchesSize(capture) else { return }
                        switch result {
                        case .success(let frame): publish(frame, capture: capture)
                        case .failure(let error): captureFailed(id, error)
                        }
                    }
                }
                captures[id] = capture
                generations[id] = generation
                try await capture.stream.startCapture()
                capture.beginStats()
            } catch { captureFailed(id, error); return }
        }
    }

    private func captureFailed(_ id: UInt32, _ error: Error) {
        let ns = error as NSError
        let lost = ns.domain == SCStreamErrorDomain && ns.code == SCStreamError.Code.noCaptureSource.rawValue
        if lost && ownScreen(id) {
            log("capture_source_lost display=\(id) online=\(CGDisplayIsOnline(id) != 0)")
            if captures[id] != nil { stale.insert(id) }
            Task { self.reconcile(id) }
            return
        }
        // A capture or encoder failure ends only this display's video. Its panels reconnect and resubscribe.
        if !lost { log("capture_error display=\(id) error=\(error)") }
        for client in clients.values where client.subscription == id { displayGone(id, client) }
        // Failure may be reported inside the lifecycle worker itself.
        Task { self.reconcile(id) }
    }

    private func publish(_ frame: EncodedFrame, capture: Capture) {
        let info = capture.info
        let seq = (sequences[info.id] ?? 0) &+ 1
        frameCounts[info.id, default: 0] += 1
        sequences[info.id] = seq
        let video = frame.packet(id: info.id, seq: seq)
        let format = frame.parameterSets.map { sets in
            var payload = Data()
            payload.put(info.id)
            payload.put(UInt16(info.pixelWidth))
            payload.put(UInt16(info.pixelHeight))
            payload.append(sets)
            return packet(0x03, payload)
        }
        var dropped = 0
        for client in clients.values where client.subscription == info.id {
            dropped += client.frame(video, format: format)
        }
        capture.record(frame, dropped: dropped)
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
