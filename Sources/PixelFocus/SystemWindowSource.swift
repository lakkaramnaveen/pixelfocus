import AppKit
import PixelFocusCore

/// `WindowSource` backed by the macOS window server.
///
/// `CGWindowListCopyWindowInfo` returns bounds, PID, layer and alpha without any privacy
/// permission (window *titles* need Screen Recording; they're only a bonus hint for PiP).
struct SystemWindowSource: WindowSource {
    var frontmostPID: Int32? { FrontApp.currentPID }
    var activationClick: CGPoint? { FrontApp.clickPoint }

    /// One window-server query per refresh: the normal, picture-in-picture, pop-up and dialog
    /// lists all come from the same snapshot (sorted in one pass by `WindowSnapshot.classify`),
    /// reused for 20 ms so the four calls of a refresh cost one query.
    private static let lock = NSLock()
    private static var cached: (time: TimeInterval, snapshot: WindowSnapshot)?

    /// For a refresh right after a window event: the 20 ms reuse alone handed the quick re-checks
    /// (6 and 12 ms after the event) the list read at the event, in the old order, so the black
    /// only moved at the 25 ms look.
    static func invalidateSnapshot() {
        lock.lock(); cached = nil; lock.unlock()
    }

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
                                           maskLayer: Levels.mask.rawValue, bundleID: bundleID, isApp: isApp)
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
        if now - bundlesSince > 60 || bundles.count > 500 { bundles.removeAll(); apps.removeAll(); bundlesSince = now }
        if let b = bundles[pid] { return b }
        let b = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
        bundles[pid] = .some(b)
        return b
    }

    /// Whether `pid` is an app (has a running-application entry), bundle id or not. Cached like
    /// `bundleID`; asked only for windows above layer 0 without a bundle id.
    private static var apps: [pid_t: Bool] = [:]
    static func isApp(_ pid: pid_t) -> Bool {
        bundleLock.lock(); defer { bundleLock.unlock() }
        if apps.count > 200 { apps.removeAll() }
        if let a = apps[pid] { return a }
        let a = NSRunningApplication(processIdentifier: pid) != nil
        apps[pid] = a
        return a
    }

    func onScreenWindows() -> [WindowInfo] { Self.snapshot().normal }
    func pictureInPictureWindows() -> [WindowInfo] { Self.snapshot().pictureInPicture }
    func floatingWindows() -> [WindowInfo] { Self.snapshot().floating }
    func notificationBanners() -> [(window: WindowInfo, cornerRadius: CGFloat?)] {
        // Lit where they are, not their full-screen overlay.
        let s = Self.snapshot()
        return s.overlays.isEmpty ? [] : NotificationBannerLocator.areas(in: s.overlays)
    }
    func systemDialogWindows() -> [WindowInfo] { Self.snapshot().systemDialogs }
    var systemOverviewShown: Bool { Self.snapshot().systemOverview }

    /// Asked only after a click on the front app's picture-in-picture window, at up to 30 Hz, so the
    /// answer is kept for a quarter second (or until the next app switch). Needs Accessibility
    /// access; without it this is nil and the app's main window is lit as before.
    private static var focusCache: (pid: Int32, switches: Int, time: TimeInterval, frame: CGRect?)?

    func focusedWindowFrame(of pid: Int32) -> CGRect? {
        let now = ProcessInfo.processInfo.systemUptime
        if let c = Self.focusCache, c.pid == pid, c.switches == FrontApp.switches, now - c.time < 0.25 { return c.frame }
        let frame = Self.axFocusedWindowFrame(pid)
        Self.focusCache = (pid, FrontApp.switches, now, frame)
        return frame
    }

    /// Asked at refresh rate while a window is over a larger one of the same app. Focusing another
    /// window reorders the stack, and anything else that matters changes it too, so an answer is
    /// kept while the stack is the same (keeping it 0.25 s instead stuck: no event came to refresh
    /// after it expired). No answer (the app is frozen, busy, just launched), or one that matched no
    /// window (from a moment ago, mid-drag), is asked again after 0.25 s, then 0.5, 1, 2 s: never
    /// at once (each try can wait 0.1 s on a frozen app) and never given up on (it may thaw).
    private static var stackFocusCache: (pid: Int32, stack: Int, switches: Int, frame: CGRect?)?
    /// The app's last failed lookups, per app, not per stack: dragging a frozen app's window makes
    /// a new stack every step, and asking at each (0.1 s timeout) stalled PixelFocus to ~10 Hz.
    private static var focusFailure: (pid: Int32, time: TimeInterval, tries: Int)?
    /// The last window the app said was focused, by id: used while it can't answer (a frozen app's
    /// focus can't change, wherever that window has been dragged since).
    private static var lastFocused: (pid: Int32, id: UInt32)?
    /// Set when a lookup failed and should be tried again (nothing else may come to refresh: the
    /// window may just sit there). Read and cleared by `takeFocusRetry`.
    private static var focusRetry: TimeInterval?

    private static func backoff(_ tries: Int) -> TimeInterval { min(0.25 * pow(2, Double(max(tries, 1) - 1)), 2) }

    func focusedWindowFrame(of pid: Int32, stack: Int) -> CGRect? {
        let now = ProcessInfo.processInfo.systemUptime
        if let c = Self.stackFocusCache, c.pid == pid, c.stack == stack, c.switches == FrontApp.switches { return c.frame }
        let windows = Self.snapshot().normal
        let failure = Self.focusFailure.flatMap { $0.pid == pid ? $0 : nil }
        if let f = failure, now - f.time < Self.backoff(f.tries) {
            // Not asking yet: where the window it last named is now (not cached: the retry asks).
            return Self.lastFocused.flatMap { last in last.pid == pid ? windows.first { $0.id == last.id }?.frame : nil }
        }
        if let f = Self.axFocusedWindowFrame(pid) {
            Self.focusFailure = nil
            if let w = windows.first(where: { $0.pid == pid && Geometry.isSameFrame($0.frame, f) }) { Self.lastFocused = (pid, w.id) }
            Self.stackFocusCache = (pid, stack, FrontApp.switches, f)
            return f
        }
        let tries = (failure?.tries ?? 0) + 1
        Self.focusFailure = (pid, now, tries)
        Self.focusRetry = Self.backoff(tries) + 0.01
        return Self.lastFocused.flatMap { last in last.pid == pid ? windows.first { $0.id == last.id }?.frame : nil }
    }

    func focusedWindowFrameMismatched() {
        // The answer was from a moment ago: forget it, and ask again a little later (not at once).
        guard let c = Self.stackFocusCache else { return }
        Self.stackFocusCache = nil
        Self.focusFailure = (c.pid, ProcessInfo.processInfo.systemUptime, 1)
        Self.focusRetry = Self.backoff(1) + 0.01
    }

    /// When to try the focused-window lookup again, if the last refresh wants that (and clears it).
    static func takeFocusRetry() -> TimeInterval? {
        defer { focusRetry = nil }
        return focusRetry
    }

    /// How long an app may take to answer (per request). Apps answer in well under 5 ms; one
    /// that takes longer is busy (redrawing a window sliding back after Show Desktop: up to
    /// 0.3 s a request, measured), and its last-known window is used instead (`lastFocused`).
    static let axTimeout: Float = 0.05

    private static func axFocusedWindowFrame(_ pid: Int32) -> CGRect? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, axTimeout)   // a hung app must not stall the refresh
        var window: CFTypeRef?, pos: CFTypeRef?, size: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &window) == .success,
              let window, CFGetTypeID(window) == AXUIElementGetTypeID() else { return nil }
        let w = window as! AXUIElement
        AXUIElementSetMessagingTimeout(w, axTimeout)   // per element: the app's limit doesn't carry over
        // The frame in one request ("AXFrame", what window managers read), not two.
        var frame: CFTypeRef?, rect = CGRect.zero
        let fr = AXUIElementCopyAttributeValue(w, "AXFrame" as CFString, &frame)
        if fr == .success, let frame, CFGetTypeID(frame) == AXValueGetTypeID(), AXValueGetValue(frame as! AXValue, .cgRect, &rect) {
            return Geometry.cgToAppKit(rect, primaryHeight: NSScreen.screens.first?.frame.height ?? 0)
        }
        if fr == .cannotComplete { return nil }   // busy: asking again for the parts would wait again
        var p = CGPoint.zero, s = CGSize.zero
        guard AXUIElementCopyAttributeValue(w, kAXPositionAttribute as CFString, &pos) == .success,
              AXUIElementCopyAttributeValue(w, kAXSizeAttribute as CFString, &size) == .success,
              let pos, let size, CFGetTypeID(pos) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID(),
              AXValueGetValue(pos as! AXValue, .cgPoint, &p), AXValueGetValue(size as! AXValue, .cgSize, &s) else { return nil }
        // Accessibility uses the window server's top-left coordinates.
        return Geometry.cgToAppKit(CGRect(origin: p, size: s), primaryHeight: NSScreen.screens.first?.frame.height ?? 0)
    }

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
    /// at the top, so the top inset is purely the menu bar, and 0 when it auto-hides: then its
    /// usual height, the notch's on a MacBook with one).
    static var current: [ScreenInfo] {
        let separate = NSScreen.screensHaveSeparateSpaces
        // Only for the "Automatically hide and show the menu bar" setting (the global
        // `_HIHideMenuBar`): a full-screen Space reports 0 too, and hides it on purpose.
        let autoHides = UserDefaults.standard.bool(forKey: "_HIHideMenuBar")
        return NSScreen.screens.enumerated().map { i, s in
            // 24 pt since macOS 11 (`NSStatusBar.system.thickness` says 22: its items'); with a
            // notch the notch's height, which macOS keeps as the menu bar's even when it hides.
            let usual = autoHides ? max(24, NSStatusBar.system.thickness, s.safeAreaInsets.top) : 0
            let bar = ScreenInfo.menuBarHeight(reported: s.frame.maxY - s.visibleFrame.maxY, whenHidden: usual,
                                               hasMenuBar: separate || i == 0)   // [0] holds the menu bar
            return ScreenInfo(frame: s.frame, menuBarHeight: bar, isBuiltIn: s.isBuiltIn,
                              id: s.displayUUID ?? "", name: s.localizedName)
        }
    }
}
