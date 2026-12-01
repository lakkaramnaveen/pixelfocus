import CoreGraphics

/// A normal (layer-0) application window, in AppKit global coordinates
/// (origin at the bottom-left of the primary display, y pointing up).
public struct WindowInfo: Equatable {
    public let id: UInt32
    public let pid: Int32
    public let frame: CGRect

    public init(id: UInt32, pid: Int32, frame: CGRect) {
        self.id = id; self.pid = pid; self.frame = frame
    }
}

/// Abstraction over the window server so the focus logic can be unit-tested.
public protocol WindowSource {
    /// Visible normal windows, ordered front to back.
    func onScreenWindows() -> [WindowInfo]
    /// Whether a window still exists anywhere (it may be minimized or on another Space).
    func windowExists(_ id: UInt32) -> Bool
    /// PID of the app that currently has keyboard focus.
    var frontmostPID: Int32? { get }
}

/// Heuristics for picking "the window the user is looking at".
public enum WindowSelector {
    /// Below this size a window is treated as a popup, toolbar strip, or tooltip rather than a main window.
    public static let minMainSize = CGSize(width: 200, height: 150)

    public static func isMainSized(_ r: CGRect) -> Bool {
        r.width >= minMainSize.width && r.height >= minMainSize.height
    }

    /// Drops windows that don't meaningfully overlap any display. Chrome, for example, keeps
    /// invisible helper strips parked just above the top of the screen.
    public static func visible(_ windows: [WindowInfo], screens: [CGRect], minOverlap: CGFloat = 20) -> [WindowInfo] {
        windows.filter { w in
            screens.contains { s in
                let i = s.intersection(w.frame)
                return !i.isNull && i.width >= minOverlap && i.height >= minOverlap
            }
        }
    }

    /// `window`'s frame extended by same-app popups stacked above it that overlap it
    /// (extension popups, autocomplete lists, sheets). Overlapping main-sized windows are
    /// separate windows and are deliberately *not* merged.
    public static func attachedFrame(of window: WindowInfo, in windows: [WindowInfo]) -> CGRect {
        guard let idx = windows.firstIndex(where: { $0.id == window.id }) else { return window.frame }
        var frame = window.frame
        for w in windows[..<idx]
        where w.pid == window.pid && !isMainSized(w.frame) && w.frame.intersects(window.frame) {
            frame = frame.union(w.frame)
        }
        return frame
    }

    /// The app's main window: the topmost main-sized window plus its attached popups.
    /// Falls back to the topmost window when the app only shows small ones.
    public static func mainWindow(of pid: Int32, in windows: [WindowInfo]) -> WindowInfo? {
        let own = windows.filter { $0.pid == pid }
        guard let main = own.first(where: { isMainSized($0.frame) }) else { return own.first }
        return WindowInfo(id: main.id, pid: pid, frame: attachedFrame(of: main, in: windows))
    }

    /// Topmost window under a point, preferring main-sized windows, ignoring one PID (our own).
    public static func window(at p: CGPoint, in windows: [WindowInfo], excluding pid: Int32) -> WindowInfo? {
        let hits = windows.filter { $0.pid != pid && $0.frame.contains(p) }
        return hits.first(where: { isMainSized($0.frame) }) ?? hits.first
    }
}
