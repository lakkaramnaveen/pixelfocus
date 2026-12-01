import AppKit
import CoreGraphics

struct TrackedWindow {
    let id: CGWindowID
    let frame: NSRect   // global AppKit coordinates
}

enum WindowTracker {
    /// Convert CoreGraphics (top-left origin, primary display) rect to AppKit global rect.
    static func toAppKit(_ r: CGRect) -> NSRect {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        return NSRect(x: r.minX, y: primaryHeight - r.maxY, width: r.width, height: r.height)
    }

    private static func windows() -> [[String: Any]] {
        let opts: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        return (CGWindowListCopyWindowInfo(opts, kCGNullWindowID) as? [[String: Any]]) ?? []
    }

    private static func parse(_ info: [String: Any]) -> TrackedWindow? {
        guard let layer = info[kCGWindowLayer as String] as? Int, layer == 0,
              let num = info[kCGWindowNumber as String] as? CGWindowID,
              let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
              let rect = CGRect(dictionaryRepresentation: boundsDict),
              rect.width > 50, rect.height > 50 else { return nil }
        if let alpha = info[kCGWindowAlpha as String] as? Double, alpha < 0.05 { return nil }
        return TrackedWindow(id: num, frame: toAppKit(rect))
    }

    /// Topmost normal window of the frontmost app (list is ordered front-to-back).
    static func focusedWindow() -> TrackedWindow? {
        guard let front = NSWorkspace.shared.frontmostApplication else { return nil }
        let pid = front.processIdentifier
        if pid == getpid() { return nil }
        for info in windows() {
            guard let owner = info[kCGWindowOwnerPID as String] as? pid_t, owner == pid else { continue }
            if let w = parse(info) { return w }
        }
        return nil
    }

    /// Current frame of a specific window, if it's still on screen.
    static func window(id: CGWindowID) -> TrackedWindow? {
        for info in windows() {
            if let num = info[kCGWindowNumber as String] as? CGWindowID, num == id {
                return parse(info)
            }
        }
        return nil
    }
}
