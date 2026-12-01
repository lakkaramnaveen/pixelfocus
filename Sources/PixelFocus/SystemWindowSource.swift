import AppKit
import PixelFocusCore

/// `WindowSource` backed by the macOS window server.
///
/// `CGWindowListCopyWindowInfo` returns bounds, PID, layer and alpha without any privacy
/// permission (window *titles* would need Screen Recording, and we don't use them).
struct SystemWindowSource: WindowSource {
    var frontmostPID: Int32? { NSWorkspace.shared.frontmostApplication?.processIdentifier }

    func onScreenWindows() -> [WindowInfo] {
        let raw = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                   as? [[String: Any]]) ?? []
        // CG coordinates are relative to the top-left of the *primary* display (screens[0]).
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let windows = raw.compactMap { Self.parse($0, primaryHeight: primaryHeight) }
        return WindowSelector.visible(windows, screens: NSScreen.screens.map(\.frame))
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
        NSScreen.screens.map { ScreenInfo(frame: $0.frame, menuBarHeight: $0.frame.maxY - $0.visibleFrame.maxY) }
    }
}
