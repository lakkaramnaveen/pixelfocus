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

    private static let notifications = [
        kAXFocusedWindowChangedNotification, kAXMainWindowChangedNotification, kAXWindowCreatedNotification,
        kAXWindowMovedNotification, kAXWindowResizedNotification,
        kAXWindowMiniaturizedNotification, kAXWindowDeminiaturizedNotification,
    ]

    /// Watches `pid`'s windows (nil, our own app or no Accessibility access: watches nothing).
    func watch(_ pid: pid_t?) {
        guard pid != self.pid else { return }
        stop()
        guard let pid, pid != getpid(), AXIsProcessTrusted() else { return }
        var obs: AXObserver?
        let callback: AXObserverCallback = { _, element, name, refcon in
            guard let refcon else { return }
            let watcher = Unmanaged<WindowEventWatcher>.fromOpaque(refcon).takeUnretainedValue()
            if name as String == kAXWindowCreatedNotification { watcher.watchClosing(element) }
            let moved = [kAXWindowMovedNotification, kAXWindowResizedNotification].contains(name as String)
            watcher.fire(moved: moved)
        }
        guard AXObserverCreate(pid, callback, &obs) == .success, let obs else { return }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.1)   // a hung app must not stall us
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        var added = 0
        for n in Self.notifications where AXObserverAddNotification(obs, app, n as CFString, refcon) == .success {
            added += 1
        }
        guard added > 0 else { return }   // not an accessible app (or not ready yet): polling it is
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obs), .commonModes)
        observer = obs
        appElement = app
        self.pid = pid
        // Asking for the windows waits on the app (Chrome with many windows: several ms), so
        // after the current refresh rather than inside it.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.pid == pid else { return }
            var windows: CFTypeRef?
            if AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &windows) == .success {
                (windows as? [AXUIElement])?.forEach(self.watchClosing)
            }
        }
    }

    /// Closing a window is only reported per window (and closing the app's last one changes no
    /// focus), so each window is registered: when it opens, or when watching starts. A closed
    /// window's registration goes with it.
    private func watchClosing(_ window: AXUIElement) {
        guard let observer else { return }
        AXObserverAddNotification(observer, window, kAXUIElementDestroyedNotification as CFString,
                                  Unmanaged.passUnretained(self).toOpaque())
    }

    func stop() {
        trailing?.invalidate(); trailing = nil
        settleTimers.forEach { $0.invalidate() }
        settleTimers = []
        burstMoved = false
        if let obs = observer, let app = appElement {
            for n in Self.notifications { AXObserverRemoveNotification(obs, app, n as CFString) }
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obs), .commonModes)
        }
        observer = nil
        appElement = nil
        pid = nil
    }

    deinit { stop() }

    /// The window server can still report the old window order for 10–20 ms after the app
    /// announces the change (measured with ⌘`), so the first refresh may see nothing new: look
    /// again a few times after the last event of a burst.
    static let settleDelays: [TimeInterval] = [0.025, 0.06, 0.12]
    private var settleTimers: [Timer] = []

    private var burstMoved = false

    private func fire(moved: Bool) {
        // A burst of moves stays a move until it settles; a focus change in it is not one.
        burstMoved = moved && (burstMoved || settleTimers.isEmpty)
        settleTimers.forEach { $0.invalidate() }
        settleTimers = Self.settleDelays.enumerated().map { i, d in
            let last = i == Self.settleDelays.count - 1
            let t = Timer(timeInterval: d, repeats: false) { [weak self] _ in
                guard let self else { return }
                self.onChange?(self.burstMoved)
                if last { self.settleTimers = []; self.burstMoved = false }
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
            guard let self else { return }
            self.trailing = nil
            self.lastFired = ProcessInfo.processInfo.systemUptime
            self.onChange?(self.burstMoved)
        }
        RunLoop.main.add(t, forMode: .common)
        trailing = t
    }
}

