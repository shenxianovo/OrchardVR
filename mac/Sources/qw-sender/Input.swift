import AppKit
import ApplicationServices

private func attribute(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success else { return nil }
    return value
}

private func axFrame(_ element: AXUIElement) -> CGRect? {
    var point = CGPoint.zero, size = CGSize.zero
    guard let pos = attribute(element, kAXPositionAttribute), CFGetTypeID(pos) == AXValueGetTypeID(),
          let dim = attribute(element, kAXSizeAttribute), CFGetTypeID(dim) == AXValueGetTypeID(),
          AXValueGetValue(pos as! AXValue, .cgPoint, &point),
          AXValueGetValue(dim as! AXValue, .cgSize, &size) else { return nil }
    return CGRect(origin: point, size: size)
}

@MainActor private func raise(_ window: Window) {
    guard let pid = window.source.owningApplication?.processID else { return }
    NSRunningApplication(processIdentifier: pid)?.activate()
    let app = AXUIElementCreateApplication(pid)
    guard let windows = attribute(app, kAXWindowsAttribute) as? [AXUIElement] else { return }
    var best: AXUIElement?
    var bestScore = 0
    for candidate in windows {
        let rect = window.source.frame
        var score = 0
        if let frame = axFrame(candidate),
           abs(frame.minX - rect.minX) < 2, abs(frame.minY - rect.minY) < 2,
           abs(frame.width - rect.width) < 2, abs(frame.height - rect.height) < 2 { score += 2 }
        if !window.info.title.isEmpty,
           attribute(candidate, kAXTitleAttribute) as? String == window.info.title { score += 1 }
        if score > bestScore { best = candidate; bestScore = score }
    }
    if let best { AXUIElementPerformAction(best, kAXRaiseAction as CFString) }
}

enum Input {
    case pointer(action: UInt8, button: UInt8)
    case scroll(dx: Float, dy: Float)

    @MainActor func post(window: Window, x: Float, y: Float, client: Int) throws {
        guard x.isFinite, y.isFinite, (0...1).contains(x), (0...1).contains(y) else {
            throw SenderError("Invalid window coordinates")
        }
        let frame = window.source.frame
        let point = CGPoint(x: frame.minX + CGFloat(x) * frame.width,
                            y: frame.minY + CGFloat(y) * frame.height)
        let location = "client=\(client) window=\(window.info.id) x=\(x) y=\(y) screen_x=\(point.x) screen_y=\(point.y)"
        switch self {
        case .pointer(let action, let button):
            guard action < 3, button < 2 else { throw SenderError("Invalid pointer action or button") }
            let types: [CGEventType] = button == 0
                ? [.leftMouseDown, .leftMouseDragged, .leftMouseUp]
                : [.rightMouseDown, .rightMouseDragged, .rightMouseUp]
            let name = ["down", "drag", "up"][Int(action)]
            log("pointer \(location) action=\(name) button=\(button == 0 ? "left" : "right")")
            if action == 0 { raise(window) }
            CGEvent(mouseEventSource: nil, mouseType: types[Int(action)], mouseCursorPosition: point,
                    mouseButton: button == 0 ? .left : .right)?.post(tap: .cghidEventTap)
        case .scroll(let dx, let dy):
            guard dx.isFinite, dy.isFinite else { throw SenderError("Invalid scroll delta") }
            log("scroll \(location) dx=\(dx) dy=\(dy)")
            CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: point,
                    mouseButton: .left)?.post(tap: .cghidEventTap)
            // Protocol +dy reveals content below. A positive Quartz wheel delta scrolls up.
            // Similarly, revealing content to the right moves the content left.
            func wheel(_ delta: Float) -> Int32 {
                Int32(min(Double(Int32.max), max(Double(Int32.min), -Double(delta).rounded())))
            }
            let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                                wheel1: wheel(dy), wheel2: wheel(dx), wheel3: 0)
            event?.location = point
            event?.post(tap: .cghidEventTap)
        }
    }
}
