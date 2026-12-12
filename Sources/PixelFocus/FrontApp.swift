import AppKit

/// The app in front, as the activation notifications say.
///
/// `NSWorkspace.frontmostApplication` is a cached value that this process updates from the same
/// "app activated" notification our observers react to, so reading it inside an observer (or
/// right after) can still return the *previous* app: switching from Terminal to Chrome lit
/// Terminal's window, sometimes for seconds. The notification names the new app itself, so
/// that's what this keeps. Start it before anything else observes activations.
enum FrontApp {
    private static var activated: NSRunningApplication?
    /// Its pid, read once: on current macOS even `processIdentifier` can refetch the app's details
    /// from LaunchServices with a synchronous round trip (measured in a drag profile), and the
    /// window refresh asks for the front app's pid up to 120 times a second.
    private static var activatedPID: pid_t?
    private static var tokens: [NSObjectProtocol] = []
    /// Counts app switches, so answers cached about the app in front can tell they're stale.
    private(set) static var switches = 0
    /// Where the click that brought the app in front landed (AppKit global coordinates); nil when
    /// the switch came from the keyboard (⌘Tab), the Dock's own handling, or an app itself.
    private(set) static var clickPoint: CGPoint?

    private static func recentClick() -> CGPoint? {
        let since = [CGEventType.leftMouseDown, .rightMouseDown].map {
            CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0)
        }.min() ?? .infinity
        return since < 0.5 ? NSEvent.mouseLocation : nil
    }

    static func start() {
        guard tokens.isEmpty else { return }
        let nc = NSWorkspace.shared.notificationCenter
        tokens.append(nc.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { n in
            let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated {
                if let app {
                    activated = app
                    activatedPID = app.processIdentifier
                }
                switches &+= 1
                clickPoint = Self.recentClick()
            }
        })
        // Forget an app that quit. (Asking `isTerminated` instead is a synchronous round trip to
        // LaunchServices on every call.)
        tokens.append(nc.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { n in
            let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated {
                if let app, let pid = activatedPID, app.processIdentifier == pid { activated = nil; activatedPID = nil }
            }
        })
    }

    /// The app in front (before the first switch, or after it quit: macOS's own answer).
    static var current: NSRunningApplication? {
        if let a = activated { return a }
        return NSWorkspace.shared.frontmostApplication
    }

    /// The pid of `current`, without asking LaunchServices once it's known. For hot paths.
    static var currentPID: pid_t? {
        if let p = activatedPID { return p }
        // Before the first switch (just launched): read once, then kept like a switch's.
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        activated = app
        activatedPID = app.processIdentifier
        return activatedPID
    }
}
