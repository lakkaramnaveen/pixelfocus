import AppKit
import PixelFocusCore

/// Where Notification Center's banners are on screen (see `NotificationBanners`).
///
/// Read through the Accessibility API only while its full-screen overlay is up, and kept until
/// Notification Center reports a change (`invalidate`, from its window events) or for
/// `maxAge`: a refresh can run 30–120 times a second, and each read is a dozen round trips.
enum NotificationBannerLocator {
    private static let lock = NSLock()
    private static var cache: (pid: pid_t, time: TimeInterval, frames: [CGRect])?
    static let maxAge: TimeInterval = 0.5
    /// Notification Center's process, as last seen showing a banner.
    private(set) static var lastOverlayPID: pid_t?

    static func invalidate() {
        lock.lock(); cache = nil; lock.unlock()
    }

    /// The banners shown in `overlays` (lit like pop-ups), or none if no overlay is
    /// Notification Center's.
    static func windows(in overlays: [WindowInfo]) -> [WindowInfo] {
        guard let overlay = overlays.first(where: {
            SystemWindowSource.bundleID($0.pid) == NotificationBanners.bundleID
        }) else { return [] }
        lastOverlayPID = overlay.pid
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock()
        if let c = cache, c.pid == overlay.pid, now - c.time >= 0, now - c.time < maxAge {
            lock.unlock()
            return c.frames.map { WindowInfo(id: overlay.id, pid: overlay.pid, frame: $0) }
        }
        lock.unlock()
        let frames = locate(overlay)
        lock.lock(); cache = (overlay.pid, now, frames); lock.unlock()
        return frames.map { WindowInfo(id: overlay.id, pid: overlay.pid, frame: $0) }
    }

    private static func locate(_ overlay: WindowInfo) -> [CGRect] {
        let screens = NSScreen.screens.map(\.frame)
        guard AXIsProcessTrusted() else {
            // Can't see inside: the corner where banners appear, on the overlay's display.
            let screen = screens.max { $0.intersection(overlay.frame).area < $1.intersection(overlay.frame).area }
            return screen.map { [NotificationBanners.fallback(on: $0)] } ?? []
        }
        let app = AXUIElementCreateApplication(overlay.pid)
        AXUIElementSetMessagingTimeout(app, 0.1)   // never stall the refresh on a busy Notification Center
        let windows = (value(app, kAXWindowsAttribute) as? [AXUIElement] ?? []).map { node($0, depth: 0) }
        let primaryHeight = screens.first?.height ?? 0
        return NotificationBanners.frames(in: windows).map {
            NotificationBanners.lane(of: NotificationBanners.toAppKit($0, primaryHeight: primaryHeight), screens: screens)
        }
    }

    private static func node(_ e: AXUIElement, depth: Int) -> NotificationBanners.Node {
        AXUIElementSetMessagingTimeout(e, 0.1)   // per element: the app's limit doesn't carry over
        var p = CGPoint.zero, s = CGSize.zero
        if let v = value(e, kAXPositionAttribute), CFGetTypeID(v) == AXValueGetTypeID() { AXValueGetValue(v as! AXValue, .cgPoint, &p) }
        if let v = value(e, kAXSizeAttribute), CFGetTypeID(v) == AXValueGetTypeID() { AXValueGetValue(v as! AXValue, .cgSize, &s) }
        let subrole = value(e, kAXSubroleAttribute) as? String
        var n = NotificationBanners.Node(subrole: subrole, frame: CGRect(origin: p, size: s))
        // A notification's own contents aren't needed; nor anything deeper than banners sit.
        if subrole?.hasPrefix("AXNotificationCenter") == true || depth >= NotificationBanners.maxDepth { return n }
        n.children = (value(e, kAXChildrenAttribute) as? [AXUIElement] ?? []).map { node($0, depth: depth + 1) }
        return n
    }

    private static func value(_ e: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var v: CFTypeRef?
        return AXUIElementCopyAttributeValue(e, attribute as CFString, &v) == .success ? v : nil
    }
}

private extension CGRect {
    var area: CGFloat { isNull ? 0 : width * height }
}
