import AppKit
import PixelFocusCore

/// Where Notification Center's banners are on screen (see `NotificationBanners`).
///
/// Read through the Accessibility API only while its full-screen overlay is up, and kept until
/// Notification Center reports a change (`invalidate`, from its window events) or for
/// `maxAge`: a refresh can run 30–120 times a second, and each read is a dozen round trips.
///
/// The reading runs on a queue of its own and the refresh waits for it at most `wait` (it takes a
/// few ms): a hung Notification Center can't hold up the main thread (it did, up to 1.3 s with
/// it stopped: every Accessibility call waits out a timeout, and a call can overrun it). A read
/// that finishes late is kept, and `onLateAnswer` asks for a refresh.
enum NotificationBannerLocator {
    nonisolated private static let lock = NSLock()
    // Shared with `queue`, always under `lock`.
    nonisolated(unsafe) private static var cache: (pid: pid_t, time: TimeInterval, frames: [NotificationBanners.Area])?
    nonisolated(unsafe) private static var reading = false
    nonisolated(unsafe) private static var waitedOut = false
    nonisolated private static let queue = DispatchQueue(label: "PixelFocus.NotificationBanners", qos: .userInteractive)
    /// The longest a refresh waits for a read.
    static let wait: TimeInterval = 0.03
    /// Called (on the main thread) when a read the refresh stopped waiting for has finished.
    static var onLateAnswer: (@MainActor @Sendable () -> Void)?
    static let maxAge: TimeInterval = 0.5
    /// Notification Center's process, as last seen showing a banner.
    private(set) static var lastOverlayPID: pid_t?
    /// Not answering (hung, or stopped): each read waited out the 0.1 s timeout on the main thread,
    /// every 0.5 s, and a status request queued behind it took up to 0.7 s (measured). Until then,
    /// the banners stay where they were last seen (a frozen banner doesn't move), and the wait
    /// doubles each time: 0.5, 1, 2, then 4 s.
    nonisolated(unsafe) private static var stalled: (until: TimeInterval, tries: Int)?

    static func invalidate() {
        lock.lock(); cache = nil; stalled = nil; lock.unlock()   // it reported a change: answering again
    }

    /// The banners shown in `overlays` (lit like pop-ups), or none if no overlay is
    /// Notification Center's.
    static func areas(in overlays: [WindowInfo]) -> [(window: WindowInfo, cornerRadius: CGFloat?)] {
        guard let overlay = overlays.first(where: {
            SystemWindowSource.bundleID($0.pid) == NotificationBanners.bundleID
        }) else { return [] }
        lastOverlayPID = overlay.pid
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock()
        if let c = cache, c.pid == overlay.pid, now - c.time >= 0, now - c.time < maxAge {
            lock.unlock()
            return c.frames.map { (WindowInfo(id: overlay.id, pid: overlay.pid, frame: $0.rect), $0.cornerRadius) }
        }
        // Backing off from one that isn't answering, or a read already under way: what's known.
        if (stalled.map { now < $0.until } ?? false) || reading {
            let frames = cache?.pid == overlay.pid ? cache?.frames ?? [] : []
            lock.unlock()
            return frames.map { (WindowInfo(id: overlay.id, pid: overlay.pid, frame: $0.rect), $0.cornerRadius) }
        }
        reading = true
        waitedOut = false
        lock.unlock()
        let screens = NSScreen.screens.map(\.frame)
        let trusted = AXIsProcessTrusted()
        let done = DispatchSemaphore(value: 0)
        Self.queue.async {
            let located = locate(overlay, screens: screens, trusted: trusted)
            lock.lock()
            reading = false
            if let located {
                stalled = nil
                cache = (overlay.pid, now, located)
            } else {
                let tries = (stalled?.tries ?? 0) + 1
                Log.focus.error("Notification Center not answering (try \(tries)): banners kept where last seen")
                stalled = (ProcessInfo.processInfo.systemUptime + min(0.5 * pow(2, Double(tries - 1)), 4), tries)
                if cache?.pid != overlay.pid { cache = (overlay.pid, now, []) }
            }
            let late = waitedOut
            lock.unlock()
            done.signal()
            if late, located != nil { DispatchQueue.main.async { onLateAnswer?() } }
        }
        if done.wait(timeout: .now() + Self.wait) == .timedOut {
            lock.lock(); waitedOut = true; lock.unlock()
        }
        lock.lock()
        let frames = cache?.pid == overlay.pid ? cache?.frames ?? [] : []
        lock.unlock()
        return frames.map { (WindowInfo(id: overlay.id, pid: overlay.pid, frame: $0.rect), $0.cornerRadius) }
    }

    /// nil: Notification Center isn't answering. On `queue`.
    nonisolated private static func locate(_ overlay: WindowInfo, screens: [CGRect], trusted: Bool) -> [NotificationBanners.Area]? {
        guard trusted else {
            // Can't see inside: the corner where banners appear, on the overlay's display.
            let screen = screens.max { $0.intersection(overlay.frame).area < $1.intersection(overlay.frame).area }
            return screen.map { [NotificationBanners.Area(rect: NotificationBanners.fallback(on: $0))] } ?? []
        }
        let app = AXUIElementCreateApplication(overlay.pid)
        AXUIElementSetMessagingTimeout(app, 0.1)   // never stall the refresh on a busy Notification Center
        var list: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &list)
        if err == .cannotComplete { return nil }
        let windows = (err == .success ? list as? [AXUIElement] ?? [] : []).map { node($0, depth: 0) }
        let primaryHeight = screens.first?.height ?? 0
        return NotificationBanners.banners(in: windows).flatMap { b in
            let appKit = NotificationBanners.Banner(card: NotificationBanners.toAppKit(b.card, primaryHeight: primaryHeight),
                                                    closeButton: b.closeButton.map { NotificationBanners.toAppKit($0, primaryHeight: primaryHeight) })
            return NotificationBanners.areas(of: appKit, screens: screens)
        }
    }

    nonisolated private static func node(_ e: AXUIElement, depth: Int) -> NotificationBanners.Node {
        AXUIElementSetMessagingTimeout(e, 0.1)   // per element: the app's limit doesn't carry over
        var p = CGPoint.zero, s = CGSize.zero
        if let v = value(e, kAXPositionAttribute), CFGetTypeID(v) == AXValueGetTypeID() { AXValueGetValue(v as! AXValue, .cgPoint, &p) }
        if let v = value(e, kAXSizeAttribute), CFGetTypeID(v) == AXValueGetTypeID() { AXValueGetValue(v as! AXValue, .cgSize, &s) }
        let subrole = value(e, kAXSubroleAttribute) as? String
        var n = NotificationBanners.Node(subrole: subrole, frame: CGRect(origin: p, size: s))
        // Of a notification's own contents only its buttons (the close button, while hovered); nothing
        // deeper than banners sit.
        if subrole?.hasPrefix("AXNotificationCenter") == true {
            n.children = (value(e, kAXChildrenAttribute) as? [AXUIElement] ?? []).compactMap { c in
                AXUIElementSetMessagingTimeout(c, 0.1)
                guard (value(c, kAXRoleAttribute) as? String) == kAXButtonRole else { return nil }
                var p = CGPoint.zero, s = CGSize.zero
                if let v = value(c, kAXPositionAttribute), CFGetTypeID(v) == AXValueGetTypeID() { AXValueGetValue(v as! AXValue, .cgPoint, &p) }
                if let v = value(c, kAXSizeAttribute), CFGetTypeID(v) == AXValueGetTypeID() { AXValueGetValue(v as! AXValue, .cgSize, &s) }
                return NotificationBanners.Node(subrole: "AXButton", frame: CGRect(origin: p, size: s))
            }
            return n
        }
        if depth >= NotificationBanners.maxDepth { return n }
        n.children = (value(e, kAXChildrenAttribute) as? [AXUIElement] ?? []).map { node($0, depth: depth + 1) }
        return n
    }

    nonisolated private static func value(_ e: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var v: CFTypeRef?
        return AXUIElementCopyAttributeValue(e, attribute as CFString, &v) == .success ? v : nil
    }
}

private extension CGRect {
    nonisolated var area: CGFloat { isNull ? 0 : width * height }
}
