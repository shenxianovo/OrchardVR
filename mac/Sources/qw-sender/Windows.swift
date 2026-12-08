import AppKit
@preconcurrency import ScreenCaptureKit

struct WindowInfo: Codable, Equatable {
    let id: CGWindowID
    let app: String
    let bundleId: String
    let title: String
    let width: CGFloat
    let height: CGFloat
    let scale: CGFloat

    var pixels: CGSize {
        CGSize(width: (width * scale).rounded(), height: (height * scale).rounded())
    }
}

struct Window {
    let source: SCWindow
    let info: WindowInfo
    var listed: Bool { source.isOnScreen && info.width >= 200 && info.height >= 200 }

    @MainActor static func read() async throws -> [CGWindowID: Window] {
        // Retain off-screen geometry for existing subscriptions. A minimized window is still open.
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
        let screens = NSScreen.screens.map { screen in
            let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as! UInt32
            return (CGDisplayBounds(id), screen.backingScaleFactor)
        }
        var windows = [CGWindowID: Window]()
        for window in content.windows {
            guard window.windowLayer == 0, let owner = window.owningApplication,
                  owner.processID != getpid() else { continue }
            let frame = window.frame
            // CGDisplayBounds and SCWindow both use Quartz's global top-left origin.
            let scale = screens.max { a, b in
                let lhs = frame.intersection(a.0), rhs = frame.intersection(b.0)
                return lhs.width * lhs.height < rhs.width * rhs.height
            }?.1 ?? 1
            let info = WindowInfo(id: window.windowID, app: owner.applicationName,
                                  bundleId: owner.bundleIdentifier, title: window.title ?? "",
                                  width: frame.width, height: frame.height, scale: scale)
            windows[info.id] = Window(source: window, info: info)
        }
        return windows
    }
}

func listedWindows(_ windows: [CGWindowID: Window]) -> [WindowInfo] {
    windows.values.filter(\.listed).map(\.info).sorted { $0.id < $1.id }
}
