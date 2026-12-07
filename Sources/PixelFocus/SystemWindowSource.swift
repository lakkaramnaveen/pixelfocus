import AppKit
import PixelFocusCore

/// `WindowSource` backed by the macOS window server.
///
/// `CGWindowListCopyWindowInfo` returns bounds, PID, layer and alpha without any privacy
/// permission (window *titles* need Screen Recording; they're only a bonus hint for PiP).
struct SystemWindowSource: WindowSource {
    var frontmostPID: Int32? { NSWorkspace.shared.frontmostApplication?.processIdentifier }

    /// One window-server query per refresh: the normal, picture-in-picture, pop-up and dialog
    /// lists all come from the same snapshot (sorted in one pass by `WindowSnapshot.classify`),
    /// reused for 20 ms so the four calls of a refresh cost one query.
    private static let lock = NSLock()
    private static var cached: (time: TimeInterval, snapshot: WindowSnapshot)?

    static func snapshot() -> WindowSnapshot {
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock()
        if let c = cached, now - c.time >= 0, now - c.time < 0.02 { lock.unlock(); return c.snapshot }
        lock.unlock()
        let list = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                    as? [[String: Any]]) ?? []
        let screens = NSScreen.screens.map(\.frame)
        // CG coordinates are relative to the top-left of the *primary* display (screens[0]).
        let primaryHeight = screens.first?.height ?? 0
        let raw = list.compactMap { Self.raw($0, primaryHeight: primaryHeight) }
        let snap = WindowSnapshot.classify(raw, screens: screens, selfPID: getpid(),
                                           maskLayer: Levels.mask.rawValue, bundleID: bundleID)
        lock.lock(); cached = (now, snap); lock.unlock()
        return snap
    }

    /// Bundle id per PID. Looking it up (LaunchServices, ~25 µs) for every window on every
    /// refresh, at up to 30 Hz while dragging, would cost more than the rest of the refresh; a
    /// PID's bundle never changes. Cleared every minute so reused PIDs can't keep a stale answer.
    private static let bundleLock = NSLock()
    private static var bundles: [pid_t: String?] = [:]
    private static var bundlesSince: TimeInterval = 0

    static func bundleID(_ pid: pid_t) -> String? {
        let now = ProcessInfo.processInfo.systemUptime
        bundleLock.lock(); defer { bundleLock.unlock() }
        if now - bundlesSince > 60 || bundles.count > 500 { bundles.removeAll(); bundlesSince = now }
        if let b = bundles[pid] { return b }
        let b = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
        bundles[pid] = .some(b)
        return b
    }

    func onScreenWindows() -> [WindowInfo] { Self.snapshot().normal }
    func pictureInPictureWindows() -> [WindowInfo] { Self.snapshot().pictureInPicture }
    func floatingWindows() -> [WindowInfo] { Self.snapshot().floating }
    func systemDialogWindows() -> [WindowInfo] { Self.snapshot().systemDialogs }

    func windowExists(_ id: UInt32) -> Bool {
        let info = CGWindowListCopyWindowInfo(.optionIncludingWindow, CGWindowID(id)) as? [[String: Any]]
        return !(info ?? []).isEmpty
    }

    private static func raw(_ info: [String: Any], primaryHeight: CGFloat) -> RawWindow? {
        guard let layer = info[kCGWindowLayer as String] as? Int,
              let id = info[kCGWindowNumber as String] as? CGWindowID,
              let pid = info[kCGWindowOwnerPID as String] as? pid_t,
              let bounds = info[kCGWindowBounds as String] as? NSDictionary,
              let rect = CGRect(dictionaryRepresentation: bounds) else { return nil }
        return RawWindow(id: id, pid: pid, layer: layer, alpha: info[kCGWindowAlpha as String] as? Double ?? 1,
                         frame: Geometry.cgToAppKit(rect, primaryHeight: primaryHeight),
                         title: info[kCGWindowName as String] as? String)
    }
}

extension ScreenInfo {
    /// Current displays. The menu bar height is derived from `visibleFrame` (the Dock is never
    /// at the top, so the top inset is purely the menu bar, and 0 when it auto-hides).
    static var current: [ScreenInfo] {
        NSScreen.screens.map {
            ScreenInfo(frame: $0.frame, menuBarHeight: $0.frame.maxY - $0.visibleFrame.maxY, isBuiltIn: $0.isBuiltIn,
                       notchHeight: $0.safeAreaInsets.top)
        }
    }
}
