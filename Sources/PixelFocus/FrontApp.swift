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

    static func start() {
        guard token == nil else { return }
        token = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { n in
            if let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication { activated = app }
        }
    }

    /// The app in front (before the first switch, or after it quit: macOS's own answer).
    static var current: NSRunningApplication? {
        if let a = activated, !a.isTerminated { return a }
        return NSWorkspace.shared.frontmostApplication
    }
}
