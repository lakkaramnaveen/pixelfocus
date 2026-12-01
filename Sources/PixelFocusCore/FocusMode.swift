import CoreGraphics

/// What stays visible while focus mode is on.
public enum FocusMode: Equatable {
    /// The frontmost app's main window; the visible area follows as focus changes.
    case follow
    /// One specific window, regardless of focus.
    case pin(UInt32)
    /// A user-drawn rectangle. With an anchor window, `rect` is stored relative to that window's
    /// top-left (see `Geometry.relative`) so it moves with the window; without one it's a fixed global rect.
    case crop(anchor: UInt32?, rect: CGRect)
    /// The video player inside a window. `rect` is relative to the window (like an anchored crop)
    /// and is refreshed by the app as the page scrolls or resizes; nil means "whole window"
    /// (player not found yet, or scrolled out of view).
    case video(window: UInt32, rect: CGRect?)

    /// A fixed crop never moves, so it needs no polling.
    public var needsTracking: Bool {
        if case .crop(nil, _) = self { return false }
        return true
    }

    /// Whether the visible area is a whole window (so its rounded corners should be matched).
    public var holeIsWindow: Bool {
        switch self {
        case .follow, .pin: return true
        case .video(_, let rect): return rect == nil
        case .crop: return false
        }
    }

    public var name: String {
        switch self {
        case .follow: return "follow"
        case .pin: return "pin"
        case .crop: return "crop"
        case .video: return "video"
        }
    }
}

public enum ResolutionEvent: Equatable {
    /// The pinned or cropped window was closed; the mode fell back to `.follow`.
    case targetClosed
}

public struct Resolution: Equatable {
    public var hole: CGRect?
    public var mode: FocusMode
    public var event: ResolutionEvent?

    public init(hole: CGRect?, mode: FocusMode, event: ResolutionEvent? = nil) {
        self.hole = hole; self.mode = mode; self.event = event
    }
}

/// Pure state machine: (mode, window snapshot) -> visible hole (+ any mode transition).
///
/// Rules:
/// - `follow`: the frontmost app's main window. If *we* are frontmost (Settings open, crop
///   picker), keep the previous hole so the screen doesn't flash black.
/// - `pin` / anchored `crop` / `video`: track the target window. While it's temporarily hidden
///   (minimized, other Space), fall back to following focus without changing mode. Once it's
///   closed for good, switch to `follow` and report `.targetClosed`.
/// - Fixed `crop`: the stored rect, without touching the window server.
public struct HoleResolver {
    public var selfPID: Int32
    public var padding: CGFloat

    public init(selfPID: Int32, padding: CGFloat = 0) {
        self.selfPID = selfPID; self.padding = padding
    }

    public func resolve(mode: FocusMode, source: WindowSource, previous: CGRect?) -> Resolution {
        if case .crop(nil, let rect) = mode { return Resolution(hole: rect, mode: mode) }

        let windows = source.onScreenWindows()

        func padded(_ r: CGRect) -> CGRect { r.insetBy(dx: -padding, dy: -padding) }

        func focusedHole() -> CGRect? {
            guard let pid = source.frontmostPID else { return nil }
            if pid == selfPID { return previous }
            return WindowSelector.mainWindow(of: pid, in: windows).map { padded($0.frame) }
        }

        /// Shared handling for modes that track a specific window.
        func track(_ id: UInt32, _ hole: (WindowInfo) -> CGRect) -> Resolution {
            if let w = windows.first(where: { $0.id == id }) {
                return Resolution(hole: hole(w), mode: mode)
            }
            if source.windowExists(id) {
                return Resolution(hole: focusedHole(), mode: mode)
            }
            return Resolution(hole: focusedHole(), mode: .follow, event: .targetClosed)
        }

        switch mode {
        case .follow:
            return Resolution(hole: focusedHole(), mode: mode)
        case .pin(let id):
            return track(id) { padded(WindowSelector.attachedFrame(of: $0, in: windows)) }
        case .crop(let anchor?, let rel):
            return track(anchor) { Geometry.absolute(rel, in: $0.frame) }
        case .video(let id, let rel):
            return track(id) { w in
                rel.map { Geometry.absolute($0, in: w.frame) } ?? padded(WindowSelector.attachedFrame(of: w, in: windows))
            }
        case .crop(nil, let rect):
            return Resolution(hole: rect, mode: mode)   // unreachable; handled above
        }
    }
}
