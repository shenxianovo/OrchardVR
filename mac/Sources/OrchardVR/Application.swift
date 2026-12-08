import AppKit
import ServiceManagement

@main
@MainActor
enum OrchardVR {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}

@MainActor
private final class AppDelegate: NSObject, NSApplicationDelegate {
    private let screens = VirtualScreens()
    private let adb = ADB()
    private let menu = NSMenu()
    private let login = NSMenuItem()
    private var item: NSStatusItem!
    private var statusRows = [NSMenuItem]()
    private var server: Server?
    private var serverError: String?
    private var configError: String?
    private var loginError: String?
    private var usbStatus = "正在检测 Quest"
    private var rates = [String]()
    private var permitted = false
    private var tick: Task<Void, Never>?
    private var usb: Task<Void, Never>?

    func applicationDidFinishLaunching(_ notification: Notification) {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.title = "OrchardVR"
        item.menu = menu
        menu.autoenablesItems = false
        configureCount(screens.savedCount)
        permitted = CGPreflightScreenCaptureAccess()
        updateStatus()
        usb = Task {
            while !Task.isCancelled {
                let next = await adb.check()
                if next != usbStatus { log("adb_status \(next)"); usbStatus = next }
                do { try await Task.sleep(for: .seconds(3)) } catch { return }
            }
        }
        tick = Task { [self] in
            log("permissions screen_capture=\(permitted)")
            if !permitted {
                log("需要屏幕录制权限")
                CGRequestScreenCaptureAccess()
            }
            while !Task.isCancelled {
                permitted = CGPreflightScreenCaptureAccess()
                if permitted && server == nil && serverError == nil {
                    do {
                        let service = try Server(port: 47380, screens: screens)
                        server = service
                        try await service.start { [weak self] error in self?.serverFailed(error) }
                    } catch { serverFailed(error) }
                }
                for id in screens.refreshOnline() { server?.restartCapture(id) }
                rates = server?.sampleRates() ?? []
                updateStatus()
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
            }
        }
    }

    private func serverFailed(_ error: Error) {
        serverError = "发送端错误 · \(error)"
        log("server_error \(error)")
        if let service = server {
            server = nil
            Task { await service.stop() }
        }
    }

    private func configureCount(_ count: Int) {
        do { try screens.setCount(count); configError = nil }
        catch { configError = String(describing: error); log("display_error \(error)") }
        rebuildMenu()
    }

    private func rebuildMenu() {
        menu.removeAllItems()
        statusRows.removeAll()
        menu.addItem(.separator())
        let quantity = menu.addItem(withTitle: "虚拟显示器数量", action: nil, keyEquivalent: "")
        let counts = NSMenu()
        quantity.submenu = counts
        for count in 0...3 {
            let option = counts.addItem(withTitle: "\(count) 块", action: #selector(changeCount), keyEquivalent: "")
            option.target = self
            option.tag = count
            option.state = count == screens.active.count ? .on : .off
        }
        for index in screens.active.indices {
            let selected = screens.resolution(at: index)
            let screen = menu.addItem(withTitle: "显示器 \(index + 1) · \(selected.title)", action: nil, keyEquivalent: "")
            let modes = NSMenu()
            screen.submenu = modes
            for mode in Resolution.allCases {
                let option = modes.addItem(withTitle: mode.title, action: #selector(changeMode), keyEquivalent: "")
                option.target = self
                option.tag = index
                option.representedObject = mode
                option.state = mode == selected ? .on : .off
            }
        }
        menu.addItem(.separator())
        login.target = self
        login.action = #selector(toggleLogin)
        menu.addItem(login)
        let quit = menu.addItem(withTitle: "退出 OrchardVR", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quit.target = NSApp
        updateStatus()
    }

    private func updateStatus() {
        let status = SMAppService.mainApp.status
        login.title = status == .requiresApproval ? "登录时启动（需要系统批准）" : "登录时启动"
        login.state = status == .enabled ? .on : status == .requiresApproval ? .mixed : .off
        var lines = [server?.connected == true ? "Quest 已连接" : "Quest 未连接", usbStatus]
        if !permitted { lines.append("需要屏幕录制权限") }
        lines += rates
        if screens.identityChanged { lines.append("显示器身份已更换，macOS 不会记住上次的排列") }
        lines += [serverError, configError, loginError].compactMap { $0 }
        while statusRows.count > lines.count { menu.removeItem(statusRows.removeLast()) }
        while statusRows.count < lines.count {
            let row = NSMenuItem()
            row.isEnabled = false
            menu.insertItem(row, at: statusRows.count)
            statusRows.append(row)
        }
        for (row, title) in zip(statusRows, lines) { row.title = title }
    }

    @objc private func changeCount(_ sender: NSMenuItem) { configureCount(sender.tag) }

    @objc private func changeMode(_ sender: NSMenuItem) {
        guard let mode = sender.representedObject as? Resolution else { return }
        do { try screens.setResolution(mode, at: sender.tag); configError = nil }
        catch { configError = String(describing: error); log("display_error \(error)") }
        rebuildMenu()
    }

    @objc private func toggleLogin() {
        let service = SMAppService.mainApp
        do {
            if service.status == .enabled { try service.unregister() }
            else if service.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
            else { try service.register() }
            loginError = nil
        } catch { loginError = error.localizedDescription; log("login_item_error \(error)") }
        updateStatus()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        tick?.cancel()
        usb?.cancel()
        guard let service = server else { return .terminateNow }
        Task {
            await service.stop()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
