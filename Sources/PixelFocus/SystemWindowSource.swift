import AppKit
import PixelFocusCore

/// `WindowSource` backed by the macOS window server.
///
/// `CGWindowListCopyWindowInfo` returns bounds, PID, layer and alpha without any privacy
/// permission (window *titles* need Screen Recording; they're only a bonus hint for PiP).
struct SystemWindowSource: WindowSource {
    var frontmostPID: Int32? { NSWorkspace.shared.frontmostApplication?.processIdentifier }

    /// One window-server query serves both the normal and the picture-in-picture lists of a
    /// refresh (at 30 Hz while dragging, a second query would double the cost).
    private static let lock = NSLock()
    private static var cached: (time: TimeInterval, list: [[String: Any]])?

    private static func snapshot() -> [[String: Any]] {
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock(); defer { lock.unlock() }
        if let c = cached, now - c.time >= 0, now - c.time < 0.02 { return c.list }
        let list = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                    as? [[String: Any]]) ?? []
        cached = (now, list)
        return list
    }

    func onScreenWindows() -> [WindowInfo] {
        let raw = Self.snapshot()
        // CG coordinates are relative to the top-left of the *primary* display (screens[0]).
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let windows = raw.compactMap { Self.parse($0, primaryHeight: primaryHeight) }
        return WindowSelector.visible(windows, screens: NSScreen.screens.map(\.frame))
    }

    func pictureInPictureWindows() -> [WindowInfo] {
        let raw = Self.snapshot()
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        var bundles: [pid_t: String?] = [:]
        return raw.compactMap { info -> WindowInfo? in
            guard let layer = info[kCGWindowLayer as String] as? Int, PictureInPicture.layers.contains(layer),
                  let id = info[kCGWindowNumber as String] as? CGWindowID,
                  let pid = info[kCGWindowOwnerPID as String] as? pid_t,
                  let bounds = info[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bounds) else { return nil }
            if bundles[pid] == nil { bundles[pid] = .some(NSRunningApplication(processIdentifier: pid)?.bundleIdentifier) }
            guard PictureInPicture.isPiP(layer: layer, bundleID: bundles[pid] ?? nil,
                                         title: info[kCGWindowName as String] as? String, frame: rect,
                                         alpha: info[kCGWindowAlpha as String] as? Double ?? 1) else { return nil }
            return WindowInfo(id: id, pid: pid, frame: Geometry.cgToAppKit(rect, primaryHeight: primaryHeight))
        }
    }

    func floatingWindows() -> [WindowInfo] {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        var bundles: [pid_t: String?] = [:]
        let own = getpid()
        let list = Self.snapshot().compactMap { info -> WindowInfo? in
            // Above normal windows, below the mask (statusBar + 1 = 26). The menu bar's own
            // backdrop (Window Server, level 24) and status items are filtered by owner and size.
            guard let layer = info[kCGWindowLayer as String] as? Int, (1..<Int(Levels.mask.rawValue)).contains(layer),
                  let w = Self.window(info, primaryHeight: primaryHeight, minSize: SystemDialogs.minSize),
                  w.pid != own else { return nil }
            if bundles[w.pid] == nil { bundles[w.pid] = .some(NSRunningApplication(processIdentifier: w.pid)?.bundleIdentifier) }
            guard let bundle = bundles[w.pid] ?? nil, !SystemDialogs.floatingExcluded.contains(bundle) else { return nil }
            return w
        }
        return WindowSelector.visible(list, screens: NSScreen.screens.map(\.frame))
    }

    func systemDialogWindows() -> [WindowInfo] {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        var bundles: [pid_t: String?] = [:]
        let list = Self.snapshot().compactMap { info -> WindowInfo? in
            guard let layer = info[kCGWindowLayer as String] as? Int, (0..<Int(Levels.mask.rawValue)).contains(layer),
                  let w = Self.window(info, primaryHeight: primaryHeight, minSize: SystemDialogs.minSize) else { return nil }
            if bundles[w.pid] == nil { bundles[w.pid] = .some(NSRunningApplication(processIdentifier: w.pid)?.bundleIdentifier) }
            guard let bundle = bundles[w.pid] ?? nil, SystemDialogs.bundleIDs.contains(bundle) else { return nil }
            return w
        }
        return WindowSelector.visible(list, screens: NSScreen.screens.map(\.frame))
    }

    /// Any on-screen, non-transparent window of at least `minSize`, in AppKit coordinates.
    private static func window(_ info: [String: Any], primaryHeight: CGFloat, minSize: CGSize) -> WindowInfo? {
        guard let id = info[kCGWindowNumber as String] as? CGWindowID,
              let pid = info[kCGWindowOwnerPID as String] as? pid_t,
              let bounds = info[kCGWindowBounds as String] as? NSDictionary,
              let rect = CGRect(dictionaryRepresentation: bounds),
              rect.width >= minSize.width, rect.height >= minSize.height else { return nil }
        if let alpha = info[kCGWindowAlpha as String] as? Double, alpha < 0.05 { return nil }
        return WindowInfo(id: id, pid: pid, frame: Geometry.cgToAppKit(rect, primaryHeight: primaryHeight))
    }

    func windowExists(_ id: UInt32) -> Bool {
        let info = CGWindowListCopyWindowInfo(.optionIncludingWindow, CGWindowID(id)) as? [[String: Any]]
        return !(info ?? []).isEmpty
    }

    /// Normal, non-transparent, non-trivial windows only (layer 0 = regular app windows;
    /// menus, the Dock, overlays and our own mask live on other layers).
    private static func parse(_ info: [String: Any], primaryHeight: CGFloat) -> WindowInfo? {
        guard (info[kCGWindowLayer as String] as? Int) == 0,
              let id = info[kCGWindowNumber as String] as? CGWindowID,
              let pid = info[kCGWindowOwnerPID as String] as? pid_t,
              let bounds = info[kCGWindowBounds as String] as? NSDictionary,
              let rect = CGRect(dictionaryRepresentation: bounds),
              rect.width > 40, rect.height > 40 else { return nil }
        if let alpha = info[kCGWindowAlpha as String] as? Double, alpha < 0.05 { return nil }
        return WindowInfo(id: id, pid: pid, frame: Geometry.cgToAppKit(rect, primaryHeight: primaryHeight))
    }
}

extension ScreenInfo {
    /// Current displays. The menu bar height is derived from `visibleFrame` (the Dock is never
    /// at the top, so the top inset is purely the menu bar, and 0 when it auto-hides).
    static var current: [ScreenInfo] {
        NSScreen.screens.map {
            ScreenInfo(frame: $0.frame, menuBarHeight: $0.frame.maxY - $0.visibleFrame.maxY, isBuiltIn: $0.isBuiltIn)
        }
    }
}
