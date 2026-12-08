import AppKit
import VirtualDisplay

enum Resolution: Int, CaseIterable {
    case small = 1280, medium = 1440, large = 1680, largest = 1920

    var width: UInt32 { UInt32(rawValue) }
    var height: UInt32 { width * 5 / 8 }
    var title: String { "\(width)×\(height) 点" }
}

@MainActor
final class VirtualScreen {
    private let display: CGVirtualDisplay
    let serial: UInt32
    var id: CGDirectDisplayID { display.displayID }

    init?(number: Int, serial: UInt32) {
        let descriptor = CGVirtualDisplayDescriptor()
        descriptor.queue = .main
        descriptor.name = "OrchardVR \(number)"
        descriptor.maxPixelsWide = Resolution.largest.width * 2
        descriptor.maxPixelsHigh = Resolution.largest.height * 2
        descriptor.sizeInMillimeters = CGSize(width: 1920 * 25.4 / 110, height: 1200 * 25.4 / 110)
        descriptor.vendorID = 0x5157
        descriptor.productID = 1
        descriptor.serialNum = serial
        descriptor.terminationHandler = { _, _ in log("virtual_display_terminated serial=\(serial)") }
        guard let display = CGVirtualDisplay(descriptor: descriptor) else { return nil }
        self.display = display
        self.serial = serial
    }

    func apply(_ resolution: Resolution) throws {
        let settings = CGVirtualDisplaySettings()
        settings.hiDPI = 1
        settings.modes = [CGVirtualDisplayMode(width: resolution.width, height: resolution.height, refreshRate: 60)]
        guard display.apply(settings) else { throw SenderError("无法设置虚拟屏 \(id) 的分辨率") }
        log("virtual_display id=\(id) serial=\(serial) points=\(resolution.width)x\(resolution.height)")
    }
}

@MainActor
final class VirtualScreens {
    private let defaults = UserDefaults.standard
    private(set) var active = [VirtualScreen]()
    private(set) var identityChanged = false
    private var lastOnline = [UInt32: Bool]()
    private var generation: Int { defaults.integer(forKey: "generation") }
    var savedCount: Int { min(3, max(0, defaults.integer(forKey: "displayCount"))) }

    init() {
        defaults.register(defaults: ["generation": 1, "displayCount": 2])
    }

    func resolution(at index: Int) -> Resolution {
        Resolution(rawValue: defaults.integer(forKey: "displayWidth\(index + 1)")) ?? .largest
    }

    func setResolution(_ resolution: Resolution, at index: Int) throws {
        try active[index].apply(resolution)
        defaults.set(resolution.rawValue, forKey: "displayWidth\(index + 1)")
    }

    func setCount(_ count: Int) throws {
        while active.count > count { active.removeLast() }
        while active.count < count {
            let index = active.count
            let screen = try create(number: index + 1)
            try screen.apply(resolution(at: index))
            active.append(screen)
        }
        defaults.set(count, forKey: "displayCount")
        refreshOnline()
    }

    private func create(number: Int) throws -> VirtualScreen {
        for attempt in 0...5 {
            let serial = UInt32(generation * 16 + number)
            if let screen = VirtualScreen(number: number, serial: serial) {
                log("virtual_display_created number=\(number) generation=\(generation) serial=\(serial) id=\(screen.id)")
                return screen
            }
            log("virtual_display_unavailable generation=\(generation) serial=\(serial)")
            if attempt < 5 {
                defaults.set(generation + 1, forKey: "generation")
                identityChanged = true
            }
        }
        throw SenderError("无法创建第 \(number) 块虚拟屏（已重试 5 次）")
    }

    /// 屏幕共享高性能会话连上时，macOS 把所有虚拟屏挤下线，会话期间只容得下一块。
    /// 全部下线时重新设置第一块让它回来；会话断开后 macOS 自己恢复其余的屏。
    /// 返回从下线变回在线的屏。
    @discardableResult
    func refreshOnline() -> [CGDirectDisplayID] {
        if let first = active.first, active.allSatisfy({ CGDisplayIsOnline($0.id) == 0 }) {
            do {
                try first.apply(resolution(at: 0))
                log("virtual_display_recovered id=\(first.id)")
            } catch { log("virtual_display_recover_failed id=\(first.id) \(error)") }
        }
        var online = [UInt32: Bool]()
        var returned = [CGDirectDisplayID]()
        for screen in active {
            let value = CGDisplayIsOnline(screen.id) != 0
            online[screen.id] = value
            if lastOnline[screen.id] != value {
                log("virtual_display_status id=\(screen.id) serial=\(screen.serial) online=\(value)")
            }
            if lastOnline[screen.id] == false && value { returned.append(screen.id) }
        }
        lastOnline = online
        return returned
    }
}
