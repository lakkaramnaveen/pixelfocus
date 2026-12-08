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
    private static var token: NSObjectProtocol?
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
        guard token == nil else { return }
        token = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { n in
            if let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication { activated = app }
            switches &+= 1
            clickPoint = Self.recentClick()
        }
    }

    /// The app in front (before the first switch, or after it quit: macOS's own answer).
    static var current: NSRunningApplication? {
        if let a = activated, !a.isTerminated { return a }
        return NSWorkspace.shared.frontmostApplication
    }
}
