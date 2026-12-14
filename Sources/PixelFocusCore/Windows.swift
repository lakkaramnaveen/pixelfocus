import CoreGraphics

/// A normal (layer-0) application window, in AppKit global coordinates
/// (origin at the bottom-left of the primary display, y pointing up).
public struct WindowInfo: Equatable, Sendable {
    public let id: UInt32
    public let pid: Int32
    public let frame: CGRect

    public init(id: UInt32, pid: Int32, frame: CGRect) {
        self.id = id; self.pid = pid; self.frame = frame
    }
}

/// Abstraction over the window server so the focus logic can be unit-tested.
public protocol WindowSource {
    /// Visible normal windows, ordered front to back.
    func onScreenWindows() -> [WindowInfo]
    /// Whether a window still exists anywhere (it may be minimized or on another Space).
    func windowExists(_ id: UInt32) -> Bool
    /// PID of the app that currently has keyboard focus.
    var frontmostPID: Int32? { get }
    /// Picture-in-picture video windows (they float above normal windows), front to back.
    func pictureInPictureWindows() -> [WindowInfo]
    /// Windows that float above normal ones but below the mask: pop-ups, bubbles, palettes,
    /// "always on top" windows. Something you need to see right now, so they stay lit.
    func floatingWindows() -> [WindowInfo]
    /// System dialogs from background helpers (Wi-Fi sign-in, password and permission prompts),
    /// at any level below the mask. They never become the front app, so following focus misses them.
    func systemDialogWindows() -> [WindowInfo]
    /// Frame of `pid`'s focused window (keyboard focus within the app), when known.
    func focusedWindowFrame(of pid: Int32) -> CGRect?
    /// The same, cached only while the app's window stack is unchanged (`stack`, see `WindowSelector.mainWindow`).
    func focusedWindowFrame(of pid: Int32, stack: Int) -> CGRect?
    /// That answer matched none of the app's windows (it was from a moment ago): drop it, ask again soon.
    func focusedWindowFrameMismatched()
    /// Where the click that brought the front app forward landed; nil if it came from the keyboard.
    var activationClick: CGPoint? { get }
    /// Mission Control, App Exposé or Show Desktop is showing (see `WindowSnapshot.systemOverview`).
    var systemOverviewShown: Bool { get }
    /// Notification banners: each one's row, out to the display's edge (see `NotificationBanners.lane`).
    /// Each area's window is Notification Center's overlay, with the area as its frame.
    func notificationBanners() -> [(window: WindowInfo, cornerRadius: CGFloat?)]
}

extension WindowSource {
    public func pictureInPictureWindows() -> [WindowInfo] { [] }
    public func floatingWindows() -> [WindowInfo] { [] }
    public func systemDialogWindows() -> [WindowInfo] { [] }
    public func focusedWindowFrame(of pid: Int32) -> CGRect? { nil }
    public func focusedWindowFrame(of pid: Int32, stack: Int) -> CGRect? { focusedWindowFrame(of: pid) }
    public func focusedWindowFrameMismatched() {}
    public var activationClick: CGPoint? { nil }
    public var systemOverviewShown: Bool { false }
    public func notificationBanners() -> [(window: WindowInfo, cornerRadius: CGFloat?)] { [] }
}

/// Background system helpers whose windows are dialogs that need you (and are always lit, even
/// in Deep Focus: Wi-Fi sign-in and password prompts must never be hidden behind the black).
public enum SystemDialogs {
    public static let bundleIDs: Set<String> = [
        "com.apple.CaptiveNetworkAssistant",      // Wi-Fi sign-in page (hotels, cafés, airports)
        "com.apple.wifi.WiFiAgent",                // Wi-Fi password prompt
        "com.apple.SecurityAgent",                 // administrator password
        "com.apple.coreservices.uiagent",          // "downloaded from the Internet" warnings
        "com.apple.UserNotificationCenter",        // system alerts
        "com.apple.LocalAuthentication.UIAgent",   // Touch ID / password
        "com.apple.AuthenticationServicesCore.AuthenticationServicesAgent",   // passkeys, Sign in with Apple
        "com.apple.CoreLocationAgent",             // location permission
        "com.apple.accessibility.universalAccessAuthWarn",                     // accessibility permission
        "com.apple.ScreenContinuity",              // AirPlay / continuity prompts
        "com.apple.bluetoothUIServer",             // Bluetooth pairing
    ]
    /// Apps whose floating windows are part of the system chrome, not pop-ups to light.
    /// DockHelper draws the highlight behind a Dock icon you right-click (layer 3, 56×68 measured
    /// on macOS 27) while its menu is up: lit, it opened a hole in the black under the Dock and the
    /// window behind showed through. (Its menu is above the black anyway: layer 101.)
    public static let floatingExcluded: Set<String> = ["com.apple.dock", "com.apple.dock.helper", "com.apple.WindowManager"]
    /// Smallest floating window worth lighting (status items and hairlines are smaller).
    public static let minSize = CGSize(width: 40, height: 40)
}

/// Recognizes picture-in-picture video windows. They aren't normal (layer 0) windows: Chrome,
/// Edge, Brave, Arc and Firefox show PiP as their own floating window (layer 3, measured with
/// Chrome); Safari, the TV app, QuickTime and most native players hand the video to the system's
/// PIPAgent (layer 19, measured with an AVKit player).
/// Window titles need Screen Recording access, so the title is only a bonus signal.
public enum PictureInPicture {
    public static let systemAgent = "com.apple.PIPAgent"
    /// Apps whose floating windows are PiP players.
    public static let browsers: Set<String> = [
        "com.google.Chrome", "com.google.Chrome.beta", "com.google.Chrome.dev", "com.google.Chrome.canary",
        "org.chromium.Chromium", "com.microsoft.edgemac", "com.microsoft.edgemac.Beta", "com.microsoft.edgemac.Dev",
        "com.brave.Browser", "com.brave.Browser.beta", "company.thebrowser.Browser", "com.vivaldi.Vivaldi",
        "com.operasoftware.Opera", "org.mozilla.firefox", "org.mozilla.firefoxdeveloperedition",
        "org.mozilla.nightly", "app.zen-browser.zen", "com.kagi.kagimacOS", "com.apple.Safari",
    ]
    /// Floating levels (above normal windows, below the menu bar and our mask).
    public static let layers = 1...23
    public static let minSize = CGSize(width: 120, height: 68)
    /// Landscape 21:9 down to portrait 9:16 (vertical videos, Shorts).
    public static let aspectRange: ClosedRange<CGFloat> = 0.5...2.6

    /// Whether the video playing in `videoPID` is shown in picture-in-picture: one of that app's
    /// own PiP windows, or a system (PIPAgent) one, which can't be traced to an app but in
    /// practice belongs to whatever is playing.
    public static func isPlayingInPiP(videoPID: Int32, pipWindows: [WindowInfo], agentPIDs: Set<Int32>) -> Bool {
        pipWindows.contains { $0.pid == videoPID || agentPIDs.contains($0.pid) }
    }

    public static func isPiP(layer: Int, bundleID: String?, title: String?, frame: CGRect, alpha: Double) -> Bool {
        guard layers.contains(layer), alpha >= 0.05,
              frame.width >= minSize.width, frame.height >= minSize.height,
              aspectRange.contains(frame.width / frame.height) else { return false }
        if bundleID == systemAgent { return true }
        if let t = title?.lowercased(), t.contains("picture in picture") || t.contains("picture-in-picture") { return true }
        return bundleID.map(browsers.contains) == true
    }
}

/// Heuristics for picking "the window the user is looking at".
public enum WindowSelector {
    /// Below this size a window is treated as a popup, toolbar strip, or tooltip rather than a main window.
    public static let minMainSize = CGSize(width: 200, height: 150)

    public static func isMainSized(_ r: CGRect) -> Bool {
        r.width >= minMainSize.width && r.height >= minMainSize.height && !isStrip(r)
    }

    /// Long thin windows are toolbars, not content. Chrome, for example, keeps its full-screen
    /// toolbar (a 1728×158 strip) as a separate window, listed as on screen even while you're on
    /// another desktop. A real window is never more than ~5:1.
    public static let maxAspect: CGFloat = 5

    public static func isStrip(_ r: CGRect) -> Bool {
        guard r.width > 0, r.height > 0 else { return true }
        return r.width / r.height > maxAspect || r.height / r.width > maxAspect
    }

    /// Whether a window fills a display (full screen, or full screen below the camera notch).
    /// Used to recognise full-screen transitions, during which apps like Chrome replace the window.
    public static func isFullScreenLike(_ r: CGRect, screens: [CGRect]) -> Bool {
        screens.contains { s in
            abs(r.minX - s.minX) < 2 && abs(r.width - s.width) < 2
                && abs(r.minY - s.minY) < 2 && r.height >= s.height - 40
        }
    }

    /// Drops windows that don't meaningfully overlap any display. Chrome, for example, keeps
    /// invisible helper strips parked just above the top of the screen.
    public static func visible(_ windows: [WindowInfo], screens: [CGRect], minOverlap: CGFloat = 20) -> [WindowInfo] {
        windows.filter { w in
            screens.contains { s in
                let i = s.intersection(w.frame)
                return !i.isNull && i.width >= minOverlap && i.height >= minOverlap
            }
        }
    }

    /// Whether `w` is a popup of `parent` even though it's big enough to look like a window:
    /// a smaller same-app window lying (almost) entirely inside it. Chrome's address-bar
    /// suggestions, extension popups, permission prompts and `window.open` sign-in popups are
    /// all like that, and treating them as the main window lit only the popup and blacked
    /// out the page behind it. The cost: a small window placed entirely over a bigger window of
    /// the same app lights the bigger one too, which beats blacking out what you're looking at.
    public static let popupContainment: CGFloat = 0.9

    /// Nearly as wide and most of the height: another window of the app (a second document that
    /// macOS resized and moved onto this display when a monitor went away), not a pop-up of it.
    /// Pop-ups, sheets and suggestion lists are clearly narrower or shorter than their window.
    /// Seen: a 600×400 document over a 603×505 one, 91 % inside it, lit together with it.
    static func isSibling(_ w: WindowInfo, of parent: WindowInfo) -> Bool {
        w.frame.width >= siblingWidth * parent.frame.width && w.frame.height >= siblingHeight * parent.frame.height
    }
    static let siblingWidth: CGFloat = 0.95, siblingHeight: CGFloat = 0.75

    public static func isContainedPopup(_ w: WindowInfo, of parent: WindowInfo) -> Bool {
        guard w.id != parent.id, w.pid == parent.pid, !isStrip(w.frame),
              w.frame.width * w.frame.height < parent.frame.width * parent.frame.height,
              !isSibling(w, of: parent) else { return false }
        let i = w.frame.intersection(parent.frame)
        guard !i.isNull else { return false }
        return i.width * i.height >= popupContainment * w.frame.width * w.frame.height
    }

    /// Whether `strip` is a toolbar docked to `window`: a long thin window of the same app with
    /// the same left edge and width, touching or overlapping it from above or below. Chrome's
    /// full-screen toolbar (tabs and address bar, 1728×158) is a separate window like that, and
    /// leaving it out blacked out the top of the screen in full screen. A strip parked elsewhere
    /// (Chrome keeps one on screen while you're on another desktop) doesn't line up, so it stays out.
    public static func isDockedToolbar(_ strip: WindowInfo, of window: WindowInfo) -> Bool {
        let s = strip.frame, f = window.frame
        guard strip.id != window.id, strip.pid == window.pid, isStrip(s),
              abs(s.minX - f.minX) < 2, abs(s.width - f.width) < 2 else { return false }
        return s.minY <= f.maxY + 2 && s.maxY >= f.minY - 2
    }

    /// `window`'s frame extended by same-app popups stacked above it: small ones that overlap it
    /// (autocomplete lists, sheets) and bigger ones that lie inside it (`isContainedPopup`), and
    /// by toolbars docked to it (`isDockedToolbar`). Overlapping main-sized windows that stick
    /// out are separate windows and are *not* merged.
    public static func attachedFrame(of window: WindowInfo, in windows: [WindowInfo]) -> CGRect {
        guard let idx = windows.firstIndex(where: { $0.id == window.id }) else { return window.frame }
        var frame = window.frame
        for w in windows[..<idx] where w.pid == window.pid && !isStrip(w.frame) {
            let small = !isMainSized(w.frame) && w.frame.intersects(window.frame)
            if small || isContainedPopup(w, of: window) { frame = frame.union(w.frame) }
        }
        for w in windows where isDockedToolbar(w, of: window) { frame = frame.union(w.frame) }
        return frame
    }

    /// Same-app windows stacked above `main` that weren't merged into it: pop-ups placed away
    /// from the window (a sign-in pop-up beside a small browser window, a palette). In follow
    /// mode `main` is the topmost real window, so anything of the app above it is a pop-up.
    public static func detachedPopups(of main: WindowInfo, in windows: [WindowInfo]) -> [WindowInfo] {
        guard let idx = windows.firstIndex(where: { $0.id == main.id }) else { return [] }
        return windows[..<idx].filter { w in
            w.pid == main.pid && !isStrip(w.frame) && !main.frame.contains(w.frame)
                // Main-sized and partly over it: only when `main` came from the focused window (see
                // `mainWindow`), i.e. the text-input bubble's clear window, not a pop-up.
                && !(isMainSized(w.frame) && overlapsLarger(w, main))
        }
    }

    /// The app's main window: the topmost main-sized window that isn't a popup of a window
    /// below it, plus its attached popups. Falls back to the topmost non-strip window when the
    /// app only shows small ones.
    ///
    /// `focused`, given a key for the app's window stack (ids and frames), answers the app's focused window (from
    /// Accessibility). It's asked only when the topmost candidate is smaller than, and partly over,
    /// another of the app's windows: macOS's text-input bubble by the cursor sits in a mostly clear
    /// 280×168 window like that (measured, macOS 27), which was lit instead of the document.
    public static func mainWindow(of pid: Int32, in windows: [WindowInfo],
                                  focused: ((Int) -> CGRect?)? = nil, mismatched: (() -> Void)? = nil) -> WindowInfo? {
        let own = windows.filter { $0.pid == pid }
        let mains = own.filter { isMainSized($0.frame) }
        guard var main = mains.first else {
            return own.first { !isStrip($0.frame) }
        }
        // Unsure which: the app couldn't say (frozen or busy before it ever answered), or its
        // answer was from a moment ago. Then the larger window is lit too, so whichever you're in
        // isn't blacked out.
        var unsureOf: WindowInfo?
        if let focused, let under = mains.dropFirst().first(where: { overlapsLarger(main, $0) }) {
            let f = focused(stackKey(mains))
            if let f, Geometry.isSameFrame(f, main.frame) {
                // the top one it is
            } else if let f, let match = mains.dropFirst().first(where: { Geometry.isSameFrame($0.frame, f) }) {
                main = match
            } else {
                if f != nil { mismatched?() }   // an answer from a moment ago (mid-drag): not to be kept
                unsureOf = under
            }
        }
        // A popup can sit on a popup (a dialog over a sign-in window): walk down to the real window.
        while let parent = mains.drop(while: { $0.id != main.id }).dropFirst().first(where: { isContainedPopup(main, of: $0) }) {
            main = parent
        }
        let frame = attachedFrame(of: main, in: windows)
        return WindowInfo(id: main.id, pid: pid, frame: unsureOf.map { frame.union($0.frame) } ?? frame)
    }

    /// Changes whenever a window of the stack opens, closes, moves, resizes or is reordered: an
    /// answer cached under it is never stale.
    static func stackKey(_ windows: [WindowInfo]) -> Int {
        var h = Hasher()
        for w in windows {
            h.combine(w.id)
            for v in [w.frame.minX, w.frame.minY, w.frame.width, w.frame.height] { h.combine(v) }
        }
        return h.finalize()
    }

    /// `top` is smaller than `below` and partly over it (not a pop-up inside it).
    static func overlapsLarger(_ top: WindowInfo, _ below: WindowInfo) -> Bool {
        top.frame.width * top.frame.height < below.frame.width * below.frame.height
            && top.frame.intersects(below.frame) && !isContainedPopup(top, of: below)
    }

    /// Topmost window under a point, preferring main-sized windows, ignoring one PID (our own).
    public static func window(at p: CGPoint, in windows: [WindowInfo], excluding pid: Int32) -> WindowInfo? {
        let hits = windows.filter { $0.pid != pid && $0.frame.contains(p) }
        return hits.first(where: { isMainSized($0.frame) }) ?? hits.first
    }
}
