import AppKit
@preconcurrency import ScreenCaptureKit

struct DisplayInfo: Codable, Equatable {
    let id: UInt32
    let name: String
    let x, y, width, height: Int
    let scale: CGFloat
    let pixelWidth, pixelHeight: Int
    let virtual, main: Bool
}

struct Display {
    let source: SCDisplay
    let info: DisplayInfo

    @MainActor static func read(virtualIDs: Set<UInt32>) async throws -> [Display] {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        let screens = Dictionary(uniqueKeysWithValues: NSScreen.screens.map {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as! UInt32, $0)
        })
        return content.displays.map { source in
            let id = source.displayID
            let bounds = CGDisplayBounds(id)
            let filter = SCContentFilter(display: source, excludingWindows: [])
            let scale = CGFloat(filter.pointPixelScale)
            return Display(source: source, info: DisplayInfo(
                id: id, name: screens[id]?.localizedName ?? "Display \(id)",
                x: Int(bounds.minX), y: Int(bounds.minY), width: Int(bounds.width), height: Int(bounds.height),
                scale: scale, pixelWidth: Int((bounds.width * scale).rounded()),
                pixelHeight: Int((bounds.height * scale).rounded()), virtual: virtualIDs.contains(id),
                main: id == CGMainDisplayID()))
        }.sorted { ($0.info.x, $0.info.id) < ($1.info.x, $1.info.id) }
    }
}
