import AppKit
import PixelFocusCore

/// Owns focus-mode state and keeps the mask in sync with the target window.
///
/// Everything decision-like is delegated to pure, unit-tested types in `PixelFocusCore`:
/// `HoleResolver` (what to show), `MaskLayout` (how to tile the black) and `PollingPolicy`
/// (how often to look). This class only wires them to timers, notifications and AppKit.
final class FocusController {
    var onStateChange: (() -> Void)?
    var onEvent: ((ResolutionEvent) -> Void)?
    var onDoubleClickBlack: (() -> Void)? {
        get { mask.onDoubleClick }
        set { mask.onDoubleClick = newValue }
    }

    private(set) var isEnabled = false
    private(set) var mode: FocusMode = .follow
    /// Keep the menu bar lit regardless of the setting (Deep Focus: the way out must stay reachable).
    var forceMenuBar = false {
        didSet { if forceMenuBar != oldValue { invalidate() } }
    }
    /// Per-app darkness (an app rule); nil = the global setting.
    var opacityOverride: Double? {
        didSet { if opacityOverride != oldValue { invalidate() } }
    }
    /// An app rule says "don't black out" for the app in front: hide the mask, keep the mode.
    var blackoutPaused = false {
        didSet {
            guard blackoutPaused != oldValue else { return }
            if blackoutPaused { mask.hide(); appliedRects = [] }
            invalidate()
        }
    }

    private var opacity: Double { opacityOverride ?? settings.opacity }

    private let settings: Settings
    private let source = SystemWindowSource()
    private let mask = MaskController()
    private let policy = PollingPolicy()
    private let dock = DockRevealer()
    /// The Dock's area while the pointer is on it (lit on top of the mode's own areas).
    private var dockArea: CGRect?
    /// Last mouse drag (moving or resizing a window): the hole must stick to it, not slide.
    private var lastDrag: TimeInterval?

    /// Focus time per day; the session in progress is added when focus turns off.
    private(set) var stats: FocusStats = {
        UserDefaults.standard.data(forKey: "focusStats").flatMap { try? JSONDecoder().decode(FocusStats.self, from: $0) }
            ?? FocusStats()
    }()
    private var enabledSince: Date?
    /// Stats including the session still running (for the menu).
    var liveStats: FocusStats { stats.including(sessionFrom: enabledSince, now: Date()) }

    /// What's lit right now (one area, or several in multi mode).
    private var holes: [Hole] = []
    /// The mode's own lit area from the last refresh (holes minus picture-in-picture windows).
    private var modeHole: CGRect?
    /// Set by the app: during Deep Focus only the allowed apps' picture-in-picture stays lit.
    var allowsPictureInPicture: (WindowInfo) -> Bool = { _ in true }
    private var appliedRects: [CGRect] = []
    private var needsApply = true
    private var timer: Timer?
    private var mouseMonitor: Any?
    private var lastInteraction: TimeInterval?
    private var lastChange: TimeInterval?
    private var displaysAsleep = false
    private var suspended = false          // e.g. while the crop picker is open
    private var tokens: [NSObjectProtocol] = []

    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    init(settings: Settings) {
        self.settings = settings
        dock.onChange = { [weak self] area in
            self?.dockArea = area
            self?.dockChanged = true
            self?.invalidate()
        }
        let ws = NSWorkspace.shared.notificationCenter
        let nc = NotificationCenter.default
        func on(_ c: NotificationCenter, _ n: Notification.Name, _ f: @escaping () -> Void) {
            tokens.append(c.addObserver(forName: n, object: nil, queue: .main) { _ in f() })
        }
        on(ws, NSWorkspace.didActivateApplicationNotification) { [weak self] in self?.invalidate() }
        on(ws, NSWorkspace.activeSpaceDidChangeNotification) { [weak self] in self?.invalidate() }
        on(ws, NSWorkspace.screensDidSleepNotification) { [weak self] in self?.setDisplaysAsleep(true) }
        on(ws, NSWorkspace.screensDidWakeNotification) { [weak self] in self?.setDisplaysAsleep(false) }
        on(nc, NSApplication.didChangeScreenParametersNotification) { [weak self] in
            self?.mask.reset()
            self?.dock.remove()   // strips sit on screen edges; reinstalled for the new layout
            self?.dropOffscreenCrops()
            self?.invalidate()
        }
    }

    deinit { tokens.forEach { NotificationCenter.default.removeObserver($0); NSWorkspace.shared.notificationCenter.removeObserver($0) } }

    var statusDescription: String { isEnabled ? "on (\(mode.name))" : "off" }

    // MARK: - Public API

    func setEnabled(_ on: Bool) {
        guard on != isEnabled else { return }
        isEnabled = on
        // A fresh on/off always starts unsuspended, so an interrupted crop or power
        // measurement can never leave the mask stuck hidden.
        suspended = false
        if on {
            enabledSince = Date()
            installMouseMonitor()
            invalidate()
        } else {
            recordSession()
            timer?.invalidate(); timer = nil
            removeMouseMonitor()
            dock.remove()
            if animates { mask.fadeOut() } else { mask.hide() }
            mode = .follow
            holes = []
            modeHole = nil
            appliedRects = []
        }
        onStateChange?()
    }

    /// Adds the session since `enabledSince` to the stats and saves them.
    private func recordSession() {
        guard let start = enabledSince else { return }
        enabledSince = nil
        stats.record(from: start, to: Date())
        UserDefaults.standard.set(try? JSONEncoder().encode(stats), forKey: "focusStats")
    }

    /// Whether changes may be animated: the setting is on and Reduce Motion is off.
    private var animates: Bool {
        settings.animations && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    /// Switches mode and turns focus mode on if needed.
    func setMode(_ m: FocusMode) {
        mode = m.droppingOffscreenCrops(screens: NSScreen.screens.map(\.frame)) ?? m
        if isEnabled { invalidate() } else { setEnabled(true) }
        onStateChange?()
    }

    /// A display was removed: fixed crops on it would leave nothing lit anywhere.
    private func dropOffscreenCrops() {
        guard isEnabled, let next = mode.droppingOffscreenCrops(screens: NSScreen.screens.map(\.frame)) else { return }
        mode = next
        onEvent?(.areaOffscreen)
        onStateChange?()
    }

    /// Re-resolve and re-apply now (settings changed, focus changed, displays changed…).
    func invalidate() {
        needsApply = true
        lastChange = now
        refresh()
        scheduleNext()
    }

    /// Hide the mask and stop tracking until `resume()`.
    func suspend() {
        suspended = true
        timer?.invalidate(); timer = nil
        dock.remove()
        mask.hide()
    }

    func resume() {
        suspended = false
        invalidate()
    }

    /// Fraction of the built-in display that is currently black, weighted by darkness (0…1).
    var builtInCoverage: Double {
        guard isActive, let screen = NSScreen.builtIn else { return 0 }
        return MaskLayout.coverage(of: appliedRects, on: screen.frame) * opacity
    }

    /// The main window of a given app (used to pin a video player).
    func mainWindow(ofPID pid: Int32) -> WindowInfo? {
        WindowSelector.mainWindow(of: pid, in: source.onScreenWindows())
    }

    /// Whether the video `pid` is playing is shown in picture-in-picture right now.
    func isPlayingInPiP(_ pid: Int32) -> Bool {
        let agents = Set(NSRunningApplication.runningApplications(withBundleIdentifier: PictureInPicture.systemAgent)
            .map(\.processIdentifier))
        return PictureInPicture.isPlayingInPiP(videoPID: pid, pipWindows: source.pictureInPictureWindows(), agentPIDs: agents)
    }

    func windowInfo(id: UInt32) -> WindowInfo? {
        source.onScreenWindows().first { $0.id == id }
    }

    /// An app's on-screen, main-sized windows, front to back.
    func windows(ofPID pid: Int32) -> [WindowInfo] {
        source.onScreenWindows().filter { $0.pid == pid && WindowSelector.isMainSized($0.frame) }
    }

    /// The window the user is focused on (never ours), used to pin.
    func focusedWindow() -> WindowInfo? {
        guard let pid = source.frontmostPID, pid != getpid() else { return nil }
        return WindowSelector.mainWindow(of: pid, in: source.onScreenWindows())
    }

    func window(at point: CGPoint) -> WindowInfo? {
        WindowSelector.window(at: point, in: source.onScreenWindows(), excluding: getpid())
    }

    // MARK: - Tracking

    private var isActive: Bool { isEnabled && !suspended && !displaysAsleep }

    /// The system's window corner radius (16 pt on macOS 26+, 10 pt before), read from AppKit
    /// once. The `_cornerRadius` key is private, so it's checked before use and has a fallback.
    static let windowCornerRadius: CGFloat = {
        let fallback: CGFloat = ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 26 ? 16 : 10
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 200), styleMask: [.titled],
                         backing: .buffered, defer: true)
        guard w.responds(to: NSSelectorFromString("_cornerRadius")),
              let v = w.value(forKey: "_cornerRadius") as? CGFloat, (4...40).contains(v) else { return fallback }
        return v
    }()

    private func refresh() {
        guard isActive else { return }
        let resolver = HoleResolver(selfPID: getpid(), padding: CGFloat(settings.padding),
                                    allowsPictureInPicture: allowsPictureInPicture)
        // `previous` is the mode's own area: a picture-in-picture window must never become it.
        let result = resolver.resolve(mode: mode, source: source, previous: modeHole)
        modeHole = result.hole

        let modeChanged = result.mode != mode
        mode = result.mode
        if let e = result.event { onEvent?(e) }

        syncDock()

        if blackoutPaused {
            holes = result.holes
            needsApply = true      // re-apply once the pause ends
            if modeChanged { onStateChange?() }
            return
        }

        if result.holes != holes || needsApply {
            holes = result.holes
            needsApply = false
            lastChange = now
            let screens = ScreenInfo.toCover(ScreenInfo.current, builtInOnly: settings.builtInOnly)
            let keepMenuBar = settings.keepMenuBar || forceMenuBar
            let lit = holes.map(\.rect) + (dockArea.map { [$0] } ?? [])
            let rects = MaskLayout.rects(screens: screens, holes: lit, keepMenuBar: keepMenuBar)
            // Round corners only for areas that are whole windows (not crops or video players).
            let corners = settings.roundCorners
                ? MaskLayout.cornerPatches(screens: screens, holes: holes,
                                           radius: Self.windowCornerRadius + CGFloat(settings.padding),
                                           keepMenuBar: keepMenuBar)
                    .filter { c in dockArea.map { !$0.intersects(c.rect) } ?? true }
                : []
            // Slide on window switches and scrolls; never while a window is being dragged or
            // resized (the hole must stick to it), nor while the Dock comes and goes.
            let dragging = lastDrag.map { now - $0 < policy.interactionWindow } ?? false
            let transition: MaskController.Transition = animates && !dragging && !dockChanged ? .animated : .instant
            dockChanged = false
            mask.apply(rects: rects, corners: corners, opacity: CGFloat(opacity), blockClicks: settings.blockClicks,
                       transition: transition)
            appliedRects = rects
        }
        if modeChanged { onStateChange?() }
    }

    private var dockChanged = false

    /// Hot strips at the Dock's edge while the blackout is showing and the setting is on.
    private func syncDock() {
        let want = settings.revealDock && isActive && !blackoutPaused
        if want && !dock.isInstalled {
            let covered = ScreenInfo.toCover(ScreenInfo.current, builtInOnly: settings.builtInOnly).map(\.frame)
            dock.install(screens: NSScreen.screens.filter { covered.contains($0.frame) })
        } else if !want && dock.isInstalled {
            dock.remove()
        }
    }

    /// One-shot timers rescheduled after every tick, so the rate can change between ticks.
    private func scheduleNext() {
        timer?.invalidate(); timer = nil
        guard isActive,
              let interval = policy.interval(now: now, lastInteraction: lastInteraction,
                                             lastChange: lastChange, mode: mode) else { return }
        let t = Timer(timeInterval: interval, repeats: false) { [weak self] _ in
            self?.refresh()
            self?.scheduleNext()
        }
        t.tolerance = interval * 0.25   // lets macOS coalesce wakeups
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// Mouse activity in other apps (moving/resizing/clicking windows) switches to the fast rate.
    /// Global *mouse* monitors need no Accessibility permission (only key monitors do).
    private func installMouseMonitor() {
        guard mouseMonitor == nil else { return }
        mouseMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]) { [weak self] e in
            guard let self, self.isActive else { return }
            self.lastInteraction = self.now
            if e.type == .leftMouseDragged { self.lastDrag = self.now }
            if e.type != .leftMouseDragged { self.refresh() }   // click = maybe a focus change; up = drop
            // Only pull the next tick *earlier*. Rescheduling on every drag event (~120 Hz) would
            // keep pushing the timer out so it never fires.
            if let t = self.timer, t.fireDate.timeIntervalSinceNow <= self.policy.interactive { return }
            self.scheduleNext()
        }
    }

    private func removeMouseMonitor() {
        if let m = mouseMonitor { NSEvent.removeMonitor(m) }
        mouseMonitor = nil
    }

    /// No polling while displays are off; panes are rebuilt on wake because the display
    /// configuration may have changed in between (lid closed, monitor unplugged).
    private func setDisplaysAsleep(_ asleep: Bool) {
        displaysAsleep = asleep
        if asleep {
            timer?.invalidate(); timer = nil
            recordSession()   // a sleeping display isn't focus time; this also saves it so far
        } else {
            if isEnabled, enabledSince == nil { enabledSince = Date() }
            mask.reset()
            invalidate()
        }
    }
}
