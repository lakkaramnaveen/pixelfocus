@preconcurrency import ApplicationServices
import AppKit

/// Tells the controller the moment the front app's windows change: another window of the app
/// takes focus (⌘`, a click), or one appears, closes, moves, resizes, minimizes or comes back.
///
/// Without it these changes only show at the next poll (up to 0.25–1.5 s; ⌘` between two
/// windows measured 160–420 ms), because nothing else announces them: no app switch, and with
/// the keyboard no mouse event either. Uses the Accessibility API, so it only runs once
/// PixelFocus has that access (as Focus on Video needs); polling still covers everything else
/// (other apps' windows, sheets, which don't report moves).
///
/// One observer, for the front app only, replaced on every app switch. It never sets
/// `AXEnhancedUserInterface`, which makes Chromium and Electron apps build their whole
/// accessibility tree and slows them down.
final class WindowEventWatcher {
    /// Called on the main thread, at most `minInterval` apart, plus a few times after the last
    /// event of a burst (a window being dragged reports every move).
    /// `moved`: a window moved or resized (the black must stick to it, not slide), rather than
    /// another window taking focus or appearing.
    var onChange: ((_ moved: Bool) -> Void)?
    var minInterval: TimeInterval = 1.0 / 120

    private var observer: AXObserver?
    private var appElement: AXUIElement?
    private(set) var pid: pid_t?
    private var lastFired: TimeInterval = 0
    private var trailing: Timer?

    /// Also watched at the app level, beyond `notifications` (Notification Center reports a
    /// banner's changes and departure this way, not as window moves).
    private let extraNotifications: [String]

    init(extraNotifications: [String] = []) {
        self.extraNotifications = extraNotifications
    }

    private var watched: [String] { Self.notifications + extraNotifications }

    private static let notifications = [
        kAXFocusedWindowChangedNotification, kAXMainWindowChangedNotification, kAXWindowCreatedNotification,
        kAXWindowMovedNotification, kAXWindowResizedNotification,
        kAXWindowMiniaturizedNotification, kAXWindowDeminiaturizedNotification,
        // A sheet (Save, Print) is a window of its own, but announced only as a sheet; a Print
        // sheet is wider than a small document, so what sticks out stayed black until a poll.
        kAXSheetCreatedNotification, kAXDrawerCreatedNotification,
    ]

    /// The app we were asked to watch, even if it couldn't be watched yet (still launching, or
    /// not responding): retried a couple of times while it's still the one asked for.
    private var wanted: pid_t?
    private var retry: Timer?
    static let retryDelays: [TimeInterval] = [0.5, 1.5]

    /// Watches `pid`'s windows (nil, our own app or no Accessibility access: watches nothing).
    func watch(_ pid: pid_t?) {
        // Already watching it, registering it, or still retrying it. (Asked again after the
        // retries ran out, e.g. switching back to an app that was busy: one more round.)
        if pid == wanted, self.pid != nil || retry != nil || registering { return }
        stop()
        wanted = pid
        attempts = 0
        attach()
    }

    private var attempts = 0
    /// Registering talks to the app (one round trip per notification and per window, each up to
    /// 0.1 s if it's slow): off the main thread, or an app slow to come forward (Finder at the end
    /// of Show Desktop, measured: ~0.3 s) froze the black meanwhile. One queue, in order.
    nonisolated private static let queue = DispatchQueue(label: "PixelFocus.WindowEventWatcher", qos: .userInitiated)
    /// Bumped by every `attach` and `stop`: a registration that finishes for an older one is undone.
    private var generation = 0
    private var registering = false

    private func attach() {
        retry?.invalidate(); retry = nil
        guard let pid = wanted, pid != getpid(), AXIsProcessTrusted() else { return }
        attempts += 1
        generation += 1
        let gen = generation, names = watched
        // Only passed back to the callback, which runs on the main thread.
        nonisolated(unsafe) let refcon = Unmanaged.passUnretained(self).toOpaque()
        registering = true
        Self.queue.async { [weak self] in
            // CF objects, safe to hand over: only used on the main thread from here on.
            nonisolated(unsafe) let result = Self.register(pid, names: names, refcon: refcon)
            DispatchQueue.main.async { [weak self] in
                guard let self, gen == self.generation, self.wanted == pid else {
                    if let r = result { Self.queue.async { Self.unregister(r.observer, r.app, names: names) } }
                    return
                }
                self.registering = false
                guard let (obs, app) = result else {
                    if self.attempts <= Self.retryDelays.count {
                        let t = Timer(timeInterval: Self.retryDelays[self.attempts - 1], repeats: false) { [weak self] _ in
                            MainActor.assumeIsolated {
                                guard let self, self.wanted == pid, self.pid == nil else { return }
                                self.attach()
                            }
                        }
                        t.tolerance = 0.1
                        RunLoop.main.add(t, forMode: .common)
                        self.retry = t
                    }
                    return
                }
                CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obs), .commonModes)
                self.observer = obs
                self.appElement = app
                self.pid = pid
                // Each window, for its closing (asking for the windows waits on the app too).
                Self.queue.async {
                    var windows: CFTypeRef?
                    guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &windows) == .success else { return }
                    for w in windows as? [AXUIElement] ?? [] where !Self.watchClosing(w, observer: obs, refcon: refcon) { break }
                }
            }
        }
    }

    /// Sets up an observer (on `queue`); nil if the app isn't ready or isn't answering.
    nonisolated private static func register(_ pid: pid_t, names: [String], refcon: UnsafeMutableRawPointer) -> (observer: AXObserver, app: AXUIElement)? {
        var obs: AXObserver?
        // Called on the main thread: the observer's source is on the main run loop.
        let callback: AXObserverCallback = { observer, element, name, refcon in
            guard let refcon else { return }
            nonisolated(unsafe) let ref = refcon
            if name as String == kAXWindowCreatedNotification {
                WindowEventWatcher.queue.async { WindowEventWatcher.watchClosing(element, observer: observer, refcon: ref) }
            }
            let moved = [kAXWindowMovedNotification, kAXWindowResizedNotification].contains(name as String)
            MainActor.assumeIsolated {
                Unmanaged<WindowEventWatcher>.fromOpaque(ref).takeUnretainedValue().fire(moved: moved)
            }
        }
        guard AXObserverCreate(pid, callback, &obs) == .success, let obs else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.1)   // a hung app must not stall us
        var added = 0
        for n in names {
            let r = AXObserverAddNotification(obs, app, n as CFString, refcon)
            if r == .success { added += 1 }
            // Not answering: every further call would wait out the timeout too (measured: 7 ×
            // 0.1 s on each switch to a paused app). Give up; a retry may find it back.
            if r == .cannotComplete { unregister(obs, app, names: names); return nil }
        }
        guard added > 0 else { return nil }   // not accessible (or not ready yet): polling it is
        return (obs, app)
    }

    nonisolated private static func unregister(_ obs: AXObserver, _ app: AXUIElement, names: [String]) {
        for n in names { AXObserverRemoveNotification(obs, app, n as CFString) }
    }

    /// Closing a window is only reported per window (and closing the app's last one changes no
    /// focus), so each window is registered: when it opens, or when watching starts. A closed
    /// window's registration goes with it. On `queue`.
    /// False if the app stopped answering (no use trying its other windows).
    @discardableResult
    nonisolated private static func watchClosing(_ window: AXUIElement, observer: AXObserver, refcon: UnsafeMutableRawPointer) -> Bool {
        // The timeout is per element: a window would otherwise wait the process-wide 0.5 s
        // (VideoLocator) on an app that hangs just after opening it.
        AXUIElementSetMessagingTimeout(window, 0.1)
        return AXObserverAddNotification(observer, window, kAXUIElementDestroyedNotification as CFString, refcon) != .cannotComplete
    }

    func stop() {
        generation += 1   // a registration still under way is undone when it finishes
        registering = false
        retry?.invalidate(); retry = nil
        wanted = nil
        trailing?.invalidate(); trailing = nil
        settleTimers.forEach { $0.invalidate() }
        settleTimers = []
        burstMoved = false
        if let obs = observer, let app = appElement {
            // No more callbacks from here on; telling the app (a round trip each) can come later.
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obs), .commonModes)
            let names = watched
            Self.queue.async { Self.unregister(obs, app, names: names) }
        }
        observer = nil
        appElement = nil
        pid = nil
    }

    deinit { MainActor.assumeIsolated { stop() } }   // owned and released on the main thread

    /// The window server can still report the old window order just after the app announces the
    /// change, so the first refresh may see nothing new: look again a few times after the last
    /// event of a burst. Early first: measured with ⌘` in TextEdit, the new order shows ~4 ms after
    /// the announcement, and with 25 ms as the first look the black moved ~28 ms after it; with
    /// 6 and 12 ms, ~10. Sheets and panels animate in for longer (a Print sheet: lit ~450 ms after
    /// it appeared, at the next poll): a few later looks too. (Each look is one window-server
    /// query, ~0.5 ms, and only after a burst's last event.)
    static let settleDelays: [TimeInterval] = [0.006, 0.012, 0.025, 0.06, 0.12, 0.2, 0.3, 0.45]
    private var settleTimers: [Timer] = []

    private var burstMoved = false

    private func fire(moved: Bool) {
        // A burst of moves stays a move until it settles; a focus change in it is not one.
        burstMoved = moved && (burstMoved || settleTimers.isEmpty)
        settleTimers.forEach { $0.invalidate() }
        settleTimers = Self.settleDelays.enumerated().map { i, d in
            let last = i == Self.settleDelays.count - 1
            let t = Timer(timeInterval: d, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.onChange?(self.burstMoved)
                    if last { self.settleTimers = []; self.burstMoved = false }
                }
            }
            RunLoop.main.add(t, forMode: .common)
            return t
        }
        let now = ProcessInfo.processInfo.systemUptime
        if now - lastFired >= minInterval {
            lastFired = now
            onChange?(burstMoved)
            return
        }
        // Too soon after the last one: make sure the burst's final position is applied.
        guard trailing == nil else { return }
        let t = Timer(timeInterval: minInterval - (now - lastFired), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.trailing = nil
                self.lastFired = ProcessInfo.processInfo.systemUptime
                self.onChange?(self.burstMoved)
            }
        }
        RunLoop.main.add(t, forMode: .common)
        trailing = t
    }
}

