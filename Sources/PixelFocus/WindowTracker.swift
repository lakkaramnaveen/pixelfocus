import AppKit
import CoreGraphics
import PixelFocusCore

struct TrackedWindow {
    let id: CGWindowID
    let pid: pid_t
    let frame: NSRect   // global AppKit coordinates
}

enum WindowState {
    case visible(TrackedWindow)
    case hidden        // exists but minimized / on another Space
    case gone          // closed
}

/// Reads window geometry from the window server. Bounds/PID need no special permission.
enum WindowTracker {
    private static var primaryHeight: CGFloat { NSScreen.screens.first?.frame.height ?? 0 }

    private static func list(_ opts: CGWindowListOption, _ rel: CGWindowID = kCGNullWindowID) -> [[String: Any]] {
        (CGWindowListCopyWindowInfo(opts, rel) as? [[String: Any]]) ?? []
    }

    private static func parse(_ info: [String: Any]) -> TrackedWindow? {
        guard let layer = info[kCGWindowLayer as String] as? Int, layer == 0,
              let num = info[kCGWindowNumber as String] as? CGWindowID,
              let pid = info[kCGWindowOwnerPID as String] as? pid_t,
              let bd = info[kCGWindowBounds as String] as? NSDictionary,
              let rect = CGRect(dictionaryRepresentation: bd),
              rect.width > 40, rect.height > 40 else { return nil }
        if let alpha = info[kCGWindowAlpha as String] as? Double, alpha < 0.05 { return nil }
        return TrackedWindow(id: num, pid: pid, frame: Geometry.cgToAppKit(rect, primaryHeight: primaryHeight))
    }

    /// On-screen normal windows, front to back, that actually overlap a display
    /// (apps like Chrome keep invisible helper strips just above the screen).
    private static func onScreen() -> [TrackedWindow] {
        let screens = NSScreen.screens.map(\.frame)
        return list([.optionOnScreenOnly, .excludeDesktopElements]).compactMap(parse).filter { w in
            screens.contains { s in
                let i = s.intersection(w.frame)
                return !i.isNull && i.width >= 20 && i.height >= 20
            }
        }
    }

    private static func isMainSized(_ r: NSRect) -> Bool { r.width >= 200 && r.height >= 150 }

    /// The frontmost app's main window: the topmost reasonably-sized window, extended to
    /// include popups/dialogs stacked above it that overlap it (e.g. extension popups, sheets).
    static func focusedWindow() -> TrackedWindow? {
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return nil }
        let wins = onScreen().filter { $0.pid == pid }
        guard let idx = wins.firstIndex(where: { isMainSized($0.frame) }) else { return wins.first }
        let main = wins[idx]
        var frame = main.frame
        for w in wins[..<idx] where w.frame.intersects(main.frame) { frame = frame.union(w.frame) }
        return TrackedWindow(id: main.id, pid: pid, frame: frame)
    }

    /// Topmost window (not ours) under a global AppKit point.
    static func window(at p: NSPoint) -> TrackedWindow? {
        let hits = onScreen().filter { $0.pid != getpid() && $0.frame.contains(p) }
        return hits.first(where: { isMainSized($0.frame) }) ?? hits.first
    }

    static func state(of id: CGWindowID) -> WindowState {
        if let w = onScreen().first(where: { $0.id == id }) { return .visible(w) }
        return list(.optionIncludingWindow, id).isEmpty ? .gone : .hidden
    }
}
