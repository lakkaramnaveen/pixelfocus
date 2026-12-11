import CoreGraphics

/// One window as the window server lists it, already in AppKit coordinates.
public struct RawWindow: Equatable {
    public var id: UInt32
    public var pid: Int32
    public var layer: Int
    public var alpha: Double
    public var frame: CGRect
    /// Only with Screen Recording access; a bonus hint for picture-in-picture.
    public var title: String?

    public init(id: UInt32, pid: Int32, layer: Int, alpha: Double, frame: CGRect, title: String? = nil) {
        self.id = id; self.pid = pid; self.layer = layer; self.alpha = alpha; self.frame = frame; self.title = title
    }

    var info: WindowInfo { WindowInfo(id: id, pid: pid, frame: frame) }
}

/// Every list a refresh needs, sorted out of one window-server query in one pass.
/// (Querying is the expensive part, ~0.3 ms; each list used to re-read the raw dictionaries.)
public struct WindowSnapshot: Equatable {
    /// Normal (layer 0) windows on screen, front to back.
    public var normal: [WindowInfo] = []
    public var pictureInPicture: [WindowInfo] = []
    /// Pop-ups, bubbles and "always on top" windows below the mask (not ours, not the Dock).
    public var floating: [WindowInfo] = []
    /// Dialogs of background system helpers (Wi-Fi sign-in, password prompts…).
    public var systemDialogs: [WindowInfo] = []
    /// Floating windows that cover a whole display: transparent overlays (Notification Center
    /// shows banners in one; screen-sharing borders, window-snapping previews). Lighting one as a
    /// pop-up would light the whole display, so they aren't in `floating`; what's shown in
    /// Notification Center's is looked up separately.
    public var overlays: [WindowInfo] = []
    /// Mission Control, App Exposé or Show Desktop is up: macOS's overview of your windows (or
    /// your desktop), which the black would cover. Measured (macOS 27): each puts a full-display
    /// WindowManager window below the mask (layer 19; 18 for Show Desktop), present only then.
    public var systemOverview = false

    public init() {}

    /// Smallest normal window considered (thinner ones are hairlines and helpers).
    public static let minNormalSide: CGFloat = 40

    public static func classify(_ raw: [RawWindow], screens: [CGRect], selfPID: Int32, maskLayer: Int,
                                bundleID: (Int32) -> String?, isApp: (Int32) -> Bool = { _ in false }) -> WindowSnapshot {
        var s = WindowSnapshot()
        let below = 0..<maskLayer
        for w in raw where below.contains(w.layer) && w.alpha >= 0.05 {
            let big = w.frame.width >= SystemDialogs.minSize.width && w.frame.height >= SystemDialogs.minSize.height
            if w.layer == 0, w.frame.width > minNormalSide, w.frame.height > minNormalSide {
                s.normal.append(w.info)
            }
            // Bundle ids only where they decide something (cached by the caller anyway).
            if PictureInPicture.layers.contains(w.layer),
               PictureInPicture.isPiP(layer: w.layer, bundleID: bundleID(w.pid), title: w.title,
                                      frame: w.frame, alpha: w.alpha) {
                s.pictureInPicture.append(w.info)
            }
            guard big else { continue }
            let bundle = bundleID(w.pid)
            if w.layer >= SystemOverview.minLayer, bundle == SystemOverview.bundleID, coversDisplay(w.frame, screens: screens) {
                s.systemOverview = true
            }
            // An app without a bundle id (osascript's `display dialog`, a Python or Java tool's
            // window) is still an app whose dialog must be seen; the window server's own windows
            // (the menu bar's backing) belong to no app.
            if w.layer > 0, w.pid != selfPID, let b = bundle ?? (isApp(w.pid) ? "" : nil), !SystemDialogs.floatingExcluded.contains(b) {
                if coversDisplay(w.frame, screens: screens) { s.overlays.append(w.info) } else { s.floating.append(w.info) }
            }
            if let b = bundle, SystemDialogs.bundleIDs.contains(b) {
                s.systemDialogs.append(w.info)
            }
        }
        s.normal = WindowSelector.visible(s.normal, screens: screens)
        s.floating = WindowSelector.visible(s.floating, screens: screens)
        s.systemDialogs = WindowSelector.visible(s.systemDialogs, screens: screens)
        return s
    }

    public enum SystemOverview {
        public static let bundleID = "com.apple.WindowManager"
        /// Show Desktop's layer; Mission Control and App Exposé use 19. (Stage Manager's own
        /// windows are lower, and don't cover the display.)
        public static let minLayer = 18
    }

    /// Covers at least this much of a display: an overlay, not a pop-up.
    public static let overlayCoverage: CGFloat = 0.9

    static func coversDisplay(_ r: CGRect, screens: [CGRect]) -> Bool {
        screens.contains { s in
            let i = s.intersection(r)
            return !i.isNull && i.width * i.height >= overlayCoverage * s.width * s.height
        }
    }
}
