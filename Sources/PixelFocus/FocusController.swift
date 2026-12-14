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
    /// The front app's window events (focus, move, resize…), for an instant refresh.
    private let windowEvents = WindowEventWatcher()
    /// Notification Center's: a banner appearing, changing or leaving is lit (or not) at once,
    /// instead of at the next poll, up to seconds later, hidden under the black until then.
    private let notificationEvents = WindowEventWatcher(extraNotifications: [
        kAXUIElementDestroyedNotification, kAXLayoutChangedNotification])
    /// The Dock's: it announces Mission Control, App Exposé and Show Desktop opening and closing
    /// (measured: a selection change on its list), so the black steps aside with them, not at the
    /// next poll.
    private let dockEvents = WindowEventWatcher(extraNotifications: [kAXSelectedChildrenChangedNotification])
    /// Set by the app: whether the black steps aside for Mission Control and the like (not in Deep
    /// Focus, which keeps you on its apps).
    var stepsAsideForOverview: () -> Bool = { true }
    /// The black is hidden for a system overview (see `refresh`).
    private var overviewHidden = false
    /// Looks after an app comes forward (see the activation handler), and which switch they're for.
    /// Every 25 ms for half a second: an alert zooming in counts once it's 40 pt across, ~160 ms
    /// after its app comes forward (measured), and is followed frame by frame from then on.
    /// (Each look is a window-list query and a resolve: well under 1 ms.)
    static let activationSettleDelays: [TimeInterval] = stride(from: 0.025, through: 0.5, by: 0.025).map { $0 }
    private var activationGeneration = 0
    /// After the Dock announces an overview opening or closing: looks until its window shows (or
    /// is gone), up to ~1.4 s (measured: Show Desktop ended by bringing an app forward).
    static let overviewSettleDelays: [TimeInterval] = [0.05, 0.12, 0.25, 0.4, 0.6, 0.8, 1.05, 1.5]
    static let overviewGoneAfter: TimeInterval = 0.03
    static let overviewCheckInterval: TimeInterval = 0.1
    private var overviewTimer: Timer?
    /// While the black is aside for an overview, PixelFocus has no window on screen, and App Nap
    /// slowed its timers: the 0.1 s checks stopped for over a second, and the black came back up
    /// to 1.7 s after Show Desktop closed (measured, two displays). Held only meanwhile.
    private var overviewActivity: NSObjectProtocol?
    private func setOverviewAwake(_ awake: Bool) {
        if awake, overviewActivity == nil {
            overviewActivity = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical],
                reason: "Bringing the black back as soon as Mission Control or Show Desktop closes")
        } else if !awake, let a = overviewActivity {
            ProcessInfo.processInfo.endActivity(a)
            overviewActivity = nil
        }
    }
    private var returningFromOverview = false
    /// After an overview closes, your windows slide back into place (from off screen, for Show
    /// Desktop), moved by the window server: no event comes when they land. Fixed looks (up to
    /// 1.5 s) missed landings in between; on two displays the slide is longer (measured: the
    /// light on the right window 1.3 s after the black came back). Followed at 30 Hz instead,
    /// until the lit area has kept still for `overviewStillFor` (or `overviewFollowLimit`).
    private var overviewReturnTimer: Timer?
    static let overviewFollowInterval: TimeInterval = 1.0 / 30
    static let overviewStillFor: TimeInterval = 0.25
    static let overviewFollowMin: TimeInterval = 1.5
    static let overviewFollowLimit: TimeInterval = 2.5

    private func followOverviewReturn() {
        overviewReturnTimer?.invalidate()
        let start = now
        var lastHoles = holes, stillSince = now
        let t = Timer(timeInterval: Self.overviewFollowInterval, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self, self.isActive, !self.overviewHidden else { timer.invalidate(); return }
                SystemWindowSource.invalidateSnapshot()
                self.refresh()
                if self.holes != lastHoles { lastHoles = self.holes; stillSince = self.now }
                // At least as long as the fixed looks went (`overviewFollowMin`): the slide can start
                // a while after the overview is gone (Show Desktop: when an app comes forward).
                if (self.now - start >= Self.overviewFollowMin && self.now - stillSince >= Self.overviewStillFor)
                    || self.now - start >= Self.overviewFollowLimit {
                    timer.invalidate()
                    if self.overviewReturnTimer === timer { self.overviewReturnTimer = nil }
                }
            }
        }
        t.tolerance = 0.005
        RunLoop.main.add(t, forMode: .common)
        overviewReturnTimer = t
    }
    private var dockEventGeneration = 0
    private var overviewGoneSince: TimeInterval?
    /// The Dock's area while the pointer is on it (lit on top of the mode's own areas).
    private var dockArea: CGRect?
    /// Last mouse drag (moving or resizing a window): the hole must stick to it, not slide.
    private var lastDrag: TimeInterval?

    /// Focus time, idle detection and break reminders.
    let tracker = FocusTracker()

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
    private var modifierMonitor: Any?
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
        windowEvents.onChange = { [weak self] moved in
            guard let self, self.isActive else { return }
            self.lastChange = self.now   // keeps polling brisk for a while, like any change
            // A window moving or resizing (zoom, a window-manager shortcut): the black sticks to
            // it like during a drag, instead of sliding after it.
            if moved { self.lastDrag = self.now }
            // The pointer is dragging it: the mouse monitor already follows at the pointer's pace,
            // and these reports come later, from the app (measured: 71 extra refreshes on top of
            // 203 in a 2 s drag). The refreshes after the burst settles still run.
            if moved, self.now - self.lastDragRefresh < Self.dragFollowsMouse { return }
            // The app just announced a change: read the window list anew rather than the one from
            // a few ms ago (still in the old order). Only here: forcing a fresh read on every
            // refresh (drags, timer ticks) cost ~35 % more CPU while dragging, for nothing visible.
            self.refreshForEvent()
            self.pullNextTick()
        }
        dockEvents.onChange = { [weak self] _ in
            guard let self, self.isActive else { return }
            // The Dock announces an overview before its window is up (up to ~0.3 s later), and as
            // it closes: look again until it shows (or is gone). It also announces each step
            // through the ⌘Tab switcher: a newer announcement replaces the pending looks, so four
            // Tabs make one series, not four.
            self.dockEventGeneration &+= 1
            let generation = self.dockEventGeneration
            for d in [0] + Self.overviewSettleDelays {
                DispatchQueue.main.asyncAfter(deadline: .now() + d) { [weak self] in
                    guard let self, self.isActive, d == 0 || generation == self.dockEventGeneration else { return }
                    SystemWindowSource.invalidateSnapshot()
                    self.refresh()
                }
            }
            self.lastChange = self.now
            self.pullNextTick()
        }
        NotificationBannerLocator.onLateAnswer = { [weak self] in
            guard let self, self.isActive else { return }
            SystemWindowSource.invalidateSnapshot()
            self.refresh()
        }
        notificationEvents.onChange = { [weak self] _ in
            NotificationBannerLocator.invalidate()
            guard let self, self.isActive else { return }
            SystemWindowSource.invalidateSnapshot()
            self.lastChange = self.now
            self.refresh()
            self.pullNextTick()
        }
        let ws = NSWorkspace.shared.notificationCenter
        let nc = NotificationCenter.default
        func on(_ c: NotificationCenter, _ n: Notification.Name, _ f: @escaping @MainActor @Sendable () -> Void) {
            tokens.append(c.addObserver(forName: n, object: nil, queue: .main) { _ in MainActor.assumeIsolated { f() } })
        }
        on(ws, NSWorkspace.didActivateApplicationNotification) { [weak self] in
            guard let self else { return }
            self.invalidate()        // light the new app first: watching it talks to the app
            self.watchFrontApp()
            // An app often shows its window a moment after it comes forward (a script's dialog,
            // measured: 100–300 ms), before its window events are being watched: look again
            // instead of waiting for the next poll (up to 250 ms). A newer switch replaces these.
            self.activationGeneration &+= 1
            let generation = self.activationGeneration
            for d in Self.activationSettleDelays {
                DispatchQueue.main.asyncAfter(deadline: .now() + d) { [weak self] in
                    guard let self, self.isActive, generation == self.activationGeneration else { return }
                    SystemWindowSource.invalidateSnapshot()
                    self.refresh()
                }
            }
        }
        on(ws, NSWorkspace.activeSpaceDidChangeNotification) { [weak self] in self?.invalidate() }
        // Invert Colours: the black is drawn white while it's on (see `MaskInk`).
        on(ws, NSWorkspace.accessibilityDisplayOptionsDidChangeNotification) { [weak self] in
            Log.focus.notice("display options changed: smart invert \(NSWorkspace.shared.accessibilityDisplayShouldInvertColors), classic invert \(MaskInk.classicInvert)")
            self?.mask.inkChanged()
            // Classic Invert is read from the settings, which may be saved a moment after this.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.mask.inkChanged() }
        }
        on(ws, NSWorkspace.screensDidSleepNotification) { [weak self] in self?.setDisplaysAsleep(true) }
        on(ws, NSWorkspace.screensDidWakeNotification) { [weak self] in self?.setDisplaysAsleep(false) }
        on(ws, NSWorkspace.sessionDidResignActiveNotification) { [weak self] in self?.setSessionAway(true) }
        on(ws, NSWorkspace.sessionDidBecomeActiveNotification) { [weak self] in self?.setSessionAway(false) }
        on(nc, NSApplication.didChangeScreenParametersNotification) { [weak self] in
            Log.displays.notice("displays changed: \(NSScreen.screens.count) now")
            self?.mask.reset()
            self?.dock.remove()   // strips sit on screen edges; reinstalled for the new layout
            self?.dropOffscreenCrops()
            self?.invalidate()
        }
    }

    deinit { MainActor.assumeIsolated { tokens.forEach { NotificationCenter.default.removeObserver($0); NSWorkspace.shared.notificationCenter.removeObserver($0) } } }

    var statusDescription: String { isEnabled ? "on (\(mode.name))" : "off" }

    // MARK: - Public API

    func setEnabled(_ on: Bool) {
        guard on != isEnabled else { return }
        isEnabled = on
        // A fresh on/off always starts unsuspended, so an interrupted crop or power
        // measurement can never leave the mask stuck hidden.
        suspended = false
        tracker.focusChanged(on: on)
        if on {
            installMouseMonitor()
            // The black first: the window watchers only matter for what changes next, and setting
            // them up talks to other apps (measured: 15–20 ms each the first time, ~1 ms after),
            // which held back the first frame.
            invalidate()
            CATransaction.flush()
            DispatchQueue.main.async { [weak self] in
                self?.watchFrontApp()
                self?.watchNotificationCenter()
                self?.watchDock()
            }
        } else {
            timer?.invalidate(); timer = nil
            removeMouseMonitor()
            windowEvents.stop()
            notificationEvents.stop()
            dockEvents.stop()
            overviewHidden = false
            setOverviewAwake(false)
            overviewGoneSince = nil
            overviewTimer?.invalidate(); overviewTimer = nil
            overviewReturnTimer?.invalidate(); overviewReturnTimer = nil
            dock.remove()
            if animates { mask.fadeOut() } else { mask.hide() }
            mode = .follow
            holes = []
            modeHole = nil
            appliedRects = []
        }
        onStateChange?()
    }

    /// Done once shortly after launch, so the first "on" of the day isn't the slow one: the black
    /// panes are created (each is a window-server window: ~35–45 ms for a typical layout, cold)
    /// and the window list and app bundle ids are read once.
    func prewarm() {
        guard !isEnabled else { return }
        mask.prewarm()
        _ = source.onScreenWindows()
        _ = source.floatingWindows()
        _ = source.notificationBanners()
    }

    /// Follows the app in front (FrontApp has already taken it from the switch notification).
    private func watchFrontApp() {
        guard isEnabled else { return }
        windowEvents.watch(FrontApp.currentPID)
    }

    /// Notification Center runs as long as you're logged in; if it's restarted, the first banner
    /// from the new one is found by polling, and `refresh` follows it from then on.
    private func watchNotificationCenter(seen pid: pid_t? = nil) {
        guard isEnabled else { return }
        let pid = pid ?? NSRunningApplication.runningApplications(withBundleIdentifier: NotificationBanners.bundleID)
            .first?.processIdentifier
        notificationEvents.watch(pid)
    }

    /// The Dock is restarted now and then (`killall Dock`, changing some of its settings): then
    /// watched again from the next refresh (see `refresh`).
    private func watchDock() {
        guard isEnabled else { return }
        dockEvents.watch(NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first?.processIdentifier)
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
        WindowSelector.mainWindow(of: pid, in: source.onScreenWindows(), focused: { [source] in source.focusedWindowFrame(of: pid, stack: $0) }, mismatched: source.focusedWindowFrameMismatched)
    }

    /// The system picture-in-picture agent's processes (usually one; none until a PiP opens).
    static func systemPiPPIDs() -> Set<Int32> {
        Set(NSRunningApplication.runningApplications(withBundleIdentifier: PictureInPicture.systemAgent).map(\.processIdentifier))
    }

    /// Whether the video `pid` is playing is shown in picture-in-picture right now.
    func isPlayingInPiP(_ pid: Int32) -> Bool {
        PictureInPicture.isPlayingInPiP(videoPID: pid, pipWindows: source.pictureInPictureWindows(), agentPIDs: Self.systemPiPPIDs())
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
        return WindowSelector.mainWindow(of: pid, in: source.onScreenWindows(), focused: { [source] in source.focusedWindowFrame(of: pid, stack: $0) }, mismatched: source.focusedWindowFrameMismatched)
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

    private var isVideoMode: Bool { if case .video = mode { return true } else { return false } }

    /// When the last refresh ran.
    private var lastRefreshAt: TimeInterval = 0
    private var deferredRefresh: DispatchWorkItem?
    /// Refreshes for window events and pop-ups following come at most once a display frame.
    static let eventRefreshInterval: TimeInterval = 1.0 / 60

    /// A refresh on a fresh window list, for a change an app reported: now, or if one ran less
    /// than a frame ago, at the next frame (one, however many reports come meanwhile). An app
    /// moving its own window (window managers, animations, scripts) reports each step, and each
    /// report brought ~3 refreshes (its settle reads, plus pop-up following): measured, 140 a
    /// second for 43 moves, ~40 % CPU. Mouse drags have their own pace (`dragRefreshInterval`).
    private func refreshForEvent() {
        let wait = lastRefreshAt + Self.eventRefreshInterval - now
        guard wait > 0 else {
            SystemWindowSource.invalidateSnapshot()
            refresh()
            return
        }
        guard deferredRefresh == nil else { return }
        let w = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.deferredRefresh = nil
            SystemWindowSource.invalidateSnapshot()
            self.refresh()
        }
        deferredRefresh = w
        DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: w)
    }

    private func refresh() {
        guard isActive else { return }
        lastRefreshAt = now
        // Aside for an overview that's still up: nothing to light, so nothing to work out. Deciding
        // asks the front app over Accessibility, and at the end of Show Desktop it's busy (measured:
        // 604 ms), which held up noticing the overview had closed.
        if overviewHidden, source.systemOverviewShown, stepsAsideForOverview() {
            overviewGoneSince = nil
            needsApply = true
            return
        }
        defer {
            // The front app couldn't say which window is focused (busy, just relaunched): ask again
            // shortly, as no event may come.
            if let delay = SystemWindowSource.takeFocusRetry() {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                    self?.refresh()
                }
            }
        }
        var resolver = HoleResolver(selfPID: getpid(), padding: CGFloat(settings.padding),
                                    systemPiPPIDs: isVideoMode ? Self.systemPiPPIDs() : [],   // only video mode asks
                                    allowsPictureInPicture: allowsPictureInPicture)
        if settings.padding > 0 { resolver.displays = NSScreen.screens.map(\.frame) }
        // `previous` is the mode's own area: a picture-in-picture window must never become it.
        let resolveStart = now
        let result = resolver.resolve(mode: mode, source: source, previous: modeHole)
        if now - resolveStart > 0.05 {   // talks to the front app: one that's busy shows here
            Log.focus.notice("slow refresh: \(Int((self.now - resolveStart) * 1000)) ms deciding what to light (\(FrontApp.current?.localizedName ?? "?", privacy: .public) in front)")
        }
        modeHole = result.hole
        // Notification Center was restarted: its first banner was found by polling; watch the new one.
        if let p = NotificationBannerLocator.lastOverlayPID, p != notificationEvents.pid {
            watchNotificationCenter(seen: p)
        }

        let modeChanged = result.mode != mode
        mode = result.mode
        if let e = result.event { onEvent?(e) }

        syncDock()

        if let p = dockEvents.pid, kill(p, 0) != 0 { watchDock() }   // the Dock was restarted

        // Mission Control, App Exposé, Show Desktop: you're choosing a window (or looking at the
        // desktop), which the black would cover, all but the front window's thumbnail. Step aside,
        // keeping the mode; back as soon as it closes.
        var overview = source.systemOverviewShown && stepsAsideForOverview()
        // Gone only once it stays gone: one snapshot mid-animation can miss it (seen: the black
        // flashed back over Mission Control). Looked at again 30 ms on.
        if overviewHidden, !overview, isActive, stepsAsideForOverview() {
            if let since = overviewGoneSince {
                if now - since < Self.overviewGoneAfter - 0.005 { overview = true }   // timers may fire a hair early
            } else {
                overviewGoneSince = now
                overview = true
                DispatchQueue.main.asyncAfter(deadline: .now() + Self.overviewGoneAfter) { [weak self] in
                    guard let self, self.isActive, self.overviewHidden else { return }
                    SystemWindowSource.invalidateSnapshot()
                    self.refresh()
                }
            }
        } else {
            overviewGoneSince = nil
        }
        if overview != overviewHidden {
            Log.focus.debug("overview \(overview ? "up: black aside" : "gone: black back", privacy: .public)")
            overviewHidden = overview
            setOverviewAwake(overview)
            if overview {
                mask.hide()   // at once: the overview animates in itself, over where the black was
                appliedRects = []
                needsApply = true
                // Nothing announces Show Desktop ending (it ends when you bring an app forward, and
                // that refresh can still see it): look every 0.1 s while one is up.
                overviewTimer?.invalidate()
                let t = Timer(timeInterval: Self.overviewCheckInterval, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self, self.isActive, self.overviewHidden else { return }
                        SystemWindowSource.invalidateSnapshot()
                        self.refresh()
                    }
                }
                t.tolerance = 0.02
                RunLoop.main.add(t, forMode: .common)
                overviewTimer = t
            } else {
                overviewTimer?.invalidate(); overviewTimer = nil
                returningFromOverview = true   // no fade back in: the overview's own closing animation is the transition
                followOverviewReturn()
            }
            syncDock()
        }

        if blackoutPaused || overviewHidden {
            holes = result.holes
            needsApply = true      // re-apply once the pause ends
            if modeChanged { onStateChange?() }
            return
        }

        if result.holes != holes || needsApply {
            // Pop-ups, banners and dialogs (after the mode's own areas). One that's new or changing
            // is usually animating in (an alert zooms from a few points to full size over ~400 ms):
            // follow it frame by frame, without the slide, until it settles.
            let extras = Array(result.holes.suffix(result.extraCount))
            // The mode's own areas changing in place (a sheet sliding out and growing) are followed
            // the same way: instantly, frame by frame, until they settle.
            let oldMode = Array(holes.dropLast(lastExtras.count)), newMode = Array(result.modeHoles)
            let reshaping = PopupMotion.isReshaping(oldMode, newMode)
            // Lit a step ahead too, like pop-ups: a sliding sheet's leading edge was black for a frame.
            let modeLead = reshaping ? PopupMotion.leading(newMode, previous: oldMode) : newMode
            let popupMoving = extras != lastExtras && !extras.isEmpty
            // Lit with a margin of its last step, so the next frame's growth isn't black until seen.
            let lead = popupMoving ? PopupMotion.leading(extras, previous: lastExtras) : extras
            popupLeading = lead != extras || modeLead != newMode
            lastExtras = extras
            if popupMoving || reshaping { schedulePopupFollow() }
            holes = result.holes
            needsApply = false
            lastChange = now
            let screens = ScreenInfo.toCover(ScreenInfo.current, builtInOnly: settings.builtInOnly, uncovered: settings.uncoveredDisplays)
            let keepMenuBar = settings.keepMenuBar || forceMenuBar
            let drawn = modeLead + lead
            let lit = drawn.map(\.rect) + (dockArea.map { [$0] } ?? [])
            let rects = MaskLayout.rects(screens: screens, holes: lit, keepMenuBar: keepMenuBar)
            // Round corners only for areas that are whole windows (not crops or video players).
            let corners = settings.roundCorners
                ? MaskLayout.cornerPatches(screens: screens, holes: drawn,
                                           radius: Self.windowCornerRadius + CGFloat(settings.padding),
                                           keepMenuBar: keepMenuBar)
                    .filter { c in dockArea.map { !$0.intersects(c.rect) } ?? true }
                : []
            // Slide on window switches and scrolls; never while a window is being dragged or
            // resized (the hole must stick to it), nor while the Dock comes and goes.
            let dragging = lastDrag.map { now - $0 < policy.interactionWindow } ?? false
            let transition: MaskController.Transition = animates && !dragging && !dockChanged && !returningFromOverview && !popupMoving && !reshaping && !droppingMargin ? .animated : .instant
            dockChanged = false
            droppingMargin = false
            returningFromOverview = false
            let underDock = dockArea.map { DockReveal.underDock(area: $0, holes: drawn.map(\.rect)) } ?? []
            mask.apply(rects: rects, corners: corners, underDock: underDock, opacity: CGFloat(opacity),
                       blockClicks: settings.blockClicks, transition: transition)
            appliedRects = rects
        }
        if modeChanged { onStateChange?() }
    }

    private var dockChanged = false
    private var lastExtras: [Hole] = []
    /// The pop-ups are drawn with a leading margin (see `PopupMotion.leading`).
    private var popupLeading = false
    /// The next apply only takes the margin away: at once, not as a slide (a slide of the window's
    /// own panes, overtaken by the next frame of a window moving, could finish on the old place).
    private var droppingMargin = false
    private var popupFollow: DispatchWorkItem?
    /// About one display frame: a pop-up animating in is followed at this pace.
    static let popupFollowInterval: TimeInterval = 1.0 / 60

    private func schedulePopupFollow() {
        guard popupFollow == nil else { return }
        let w = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.popupFollow = nil
            if self.popupLeading { self.needsApply = true; self.droppingMargin = true }   // settled: drop the margin
            self.refreshForEvent()
        }
        popupFollow = w
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.popupFollowInterval, execute: w)
    }

    /// The displays the Dock's hot strips were put on.
    private var dockScreens: [CGRect] = []

    /// Hot strips at the Dock's edge while the blackout is showing and the setting is on.
    private func syncDock() {
        let want = settings.revealDock && isActive && !blackoutPaused && !overviewHidden
        let covered = want ? ScreenInfo.toCover(ScreenInfo.current, builtInOnly: settings.builtInOnly, uncovered: settings.uncoveredDisplays).map(\.frame) : []
        // Also when the displays being blacked out change (one switched off or on).
        if want && (!dock.isInstalled || dock.dockMoved || covered != dockScreens) {
            dockScreens = covered
            dock.install(screens: NSScreen.screens.filter { covered.contains($0.frame) })
        } else if !want && dock.isInstalled {
            dock.remove()
        }
    }

    /// How long until the next poll at the current rate (nil: none needed).
    private var nextInterval: TimeInterval? {
        policy.interval(now: now, lastInteraction: lastInteraction, lastChange: lastChange, mode: mode,
                        windowEvents: windowEvents.pid != nil)
    }

    /// One-shot timers rescheduled after every tick, so the rate can change between ticks.
    private func scheduleNext() {
        timer?.invalidate(); timer = nil
        guard isActive, let interval = nextInterval else { return }
        let t = Timer(timeInterval: interval, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refresh()
                self?.scheduleNext()
            }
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
            let now = self.now
            self.lastInteraction = now
            if e.type == .leftMouseDragged {
                self.lastDrag = now
                // Follow a dragged or resized window at the pointer's pace (trackpads send drag
                // events at ~120 Hz), not a 30 Hz timer: the lit area stays on the window.
                if now - self.lastDragRefresh >= Self.dragRefreshInterval {
                    self.lastDragRefresh = now
                    self.refresh()
                }
            } else {
                self.refresh()   // click = maybe a focus change; up = drop
            }
            self.pullNextTick()
        }
        // Shortcuts that open another app's pop-up without switching apps (the emoji picker,
        // a launcher, a password manager's panel) send no window event to follow: at the idle
        // rate it stayed black for up to 1.5 s. A modifier key going down or up starts the fast
        // rate too. `flagsChanged` carries only which modifiers are held, never typed text;
        // without Accessibility permission macOS just doesn't deliver it. Shift and Caps Lock
        // alone are typing (see `PollingPolicy.mayOpenPanel`).
        modifierMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.flagsChanged]) { [weak self] e in
            guard let self else { return }
            let flags = CGEventFlags(rawValue: UInt64(e.modifierFlags.intersection(.deviceIndependentFlagsMask).rawValue))
            defer { self.heldModifiers = flags }
            guard self.isActive, PollingPolicy.mayOpenPanel(modifiers: flags, previous: self.heldModifiers) else { return }
            self.lastInteraction = self.now
            self.pullNextTick()
        }
    }

    /// After a change or interaction: reschedule so the faster rate starts now, not after a
    /// pending idle tick (up to 3 s). Only ever *earlier*: rescheduling on every event of a burst
    /// (~120 Hz while dragging) would keep pushing the timer out so it never fires.
    private func pullNextTick() {
        if let t = timer, let next = nextInterval, t.fireDate.timeIntervalSinceNow <= next { return }
        scheduleNext()
    }

    /// The modifier keys held at the last `flagsChanged`, to tell which one was released.
    private var heldModifiers: CGEventFlags = []
    private var lastDragRefresh: TimeInterval = 0
    /// At most 120 refreshes a second while dragging (one window-server query each, ~0.3 ms).
    private static let dragRefreshInterval: TimeInterval = 1.0 / 120
    /// A move reported this soon after a mouse-drag refresh is that drag's.
    private static let dragFollowsMouse: TimeInterval = 0.05

    private func removeMouseMonitor() {
        if let m = mouseMonitor { NSEvent.removeMonitor(m) }
        mouseMonitor = nil
        if let m = modifierMonitor { NSEvent.removeMonitor(m) }
        modifierMonitor = nil
    }

    /// No polling while displays are off; panes are rebuilt on wake because the display
    /// configuration may have changed in between (lid closed, monitor unplugged).
    private var displaysSleeping = false
    /// Fast User Switching: another account is in front; this session keeps running unseen.
    private var sessionAway = false
    private func setDisplaysAsleep(_ asleep: Bool) { displaysSleeping = asleep; updateAway() }
    private func setSessionAway(_ away: Bool) {
        Log.focus.notice("session \(away ? "switched away (another user)" : "back")")
        sessionAway = away; updateAway()
    }

    /// Nothing to show while the displays sleep or another user is in front: no polling, no
    /// focus time counted. Either can start or end while the other holds.
    private func updateAway() {
        let asleep = displaysSleeping || sessionAway
        guard asleep != displaysAsleep else { return }
        displaysAsleep = asleep
        tracker.displaysSleep(asleep)
        if asleep {
            timer?.invalidate(); timer = nil
        } else {
            mask.reset()
            invalidate()
        }
    }
}
