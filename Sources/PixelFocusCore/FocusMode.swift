import CoreGraphics

/// One part of a multi-area selection.
public enum FocusTarget: Equatable, Codable {
    /// A whole window (tracked as it moves).
    case window(UInt32)
    /// A rectangle: relative to `anchor`'s top-left when anchored, otherwise fixed and global.
    case crop(anchor: UInt32?, rect: CGRect)

    var windowID: UInt32? {
        switch self {
        case .window(let id): return id
        case .crop(let anchor, _): return anchor
        }
    }
}

/// One lit area. `isWindow` areas get rounded corners to match the window; others get
/// `cornerRadius` if set (a notification banner's), or none.
public struct Hole: Equatable {
    public var rect: CGRect
    public var isWindow: Bool
    public var cornerRadius: CGFloat?
    public init(rect: CGRect, isWindow: Bool, cornerRadius: CGFloat? = nil) {
        self.rect = rect; self.isWindow = isWindow; self.cornerRadius = cornerRadius
    }
}

/// What stays visible while focus mode is on.
public enum FocusMode: Equatable, Codable {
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
    /// Several windows and/or areas at once (e.g. a video next to a terminal), possibly on
    /// different displays. Each part is tracked independently.
    case multi([FocusTarget])

    /// A fixed crop never moves, so it needs no polling.
    public var needsTracking: Bool {
        switch self {
        case .crop(nil, _): return false
        case .multi(let targets): return targets.contains { $0.windowID != nil }
        default: return true
        }
    }

    /// Whether the visible area is a whole window (so its rounded corners should be matched).
    public var holeIsWindow: Bool {
        switch self {
        case .follow, .pin: return true
        case .video(_, let rect): return rect == nil
        case .crop, .multi: return false
        }
    }

    /// The parts this mode lights, as a multi selection would hold them (empty for `follow`).
    public var targets: [FocusTarget] {
        switch self {
        case .follow: return []
        case .pin(let id): return [.window(id)]
        case .crop(let anchor, let rect): return [.crop(anchor: anchor, rect: rect)]
        case .video(let id, let rect): return [rect.map { .crop(anchor: id, rect: $0) } ?? .window(id)]
        case .multi(let t): return t
        }
    }

    /// The smallest mode that lights exactly `targets`: none → follow, one window → pin,
    /// one area → crop, several → multi.
    public static func lighting(_ targets: [FocusTarget]) -> FocusMode {
        switch targets.count {
        case 0: return .follow
        case 1:
            switch targets[0] {
            case .window(let id): return .pin(id)
            case .crop(let anchor, let rect): return .crop(anchor: anchor, rect: rect)
            }
        default: return .multi(targets)
        }
    }

    /// Drops fixed crops that no longer touch any display (the display they were on was
    /// unplugged), which would otherwise leave every screen black. Anchored parts move with their
    /// window and are left alone. Returns nil when nothing changes.
    public func droppingOffscreenCrops(screens: [CGRect]) -> FocusMode? {
        func visible(_ r: CGRect) -> Bool {
            screens.contains { let i = $0.intersection(r); return !i.isNull && i.width >= 1 && i.height >= 1 }
        }
        guard !screens.isEmpty else { return nil }   // mid-reconfiguration: no displays listed yet
        let t = targets
        let kept = t.filter { if case .crop(nil, let r) = $0 { return visible(r) } else { return true } }
        guard kept.count != t.count else { return nil }
        return .lighting(kept)
    }

    /// Adds window `id` to what's lit, or takes it out when it's already a whole-window part.
    /// Returns the new mode and whether the window was added (false = removed).
    public func togglingWindow(_ id: UInt32) -> (mode: FocusMode, added: Bool) {
        var t = targets
        if let i = t.firstIndex(of: .window(id)) {
            t.remove(at: i)
            return (.lighting(t), false)
        }
        t.append(.window(id))
        return (.lighting(t), true)
    }

    public var name: String {
        switch self {
        case .follow: return "follow"
        case .pin: return "pin"
        case .crop: return "crop"
        case .video: return "video"
        case .multi(let t): return "multi \(t.count)"
        }
    }
}

public enum ResolutionEvent: Equatable {
    /// The pinned or cropped window was closed; the mode fell back to `.follow`.
    case targetClosed
    /// A fixed area's display was disconnected, so the area was dropped.
    case areaOffscreen
}

public struct Resolution: Equatable {
    /// Everything that stays lit (one area, except in multi mode; empty = all black).
    public var holes: [Hole]
    public var mode: FocusMode
    public var event: ResolutionEvent?
    /// How many of `holes` (at the end) are extra windows lit on top of the mode's own areas:
    /// picture-in-picture videos, pop-ups and system dialogs.
    public var extraCount = 0

    /// The single lit area of the one-area modes.
    public var hole: CGRect? { modeHoles.first?.rect }
    /// The mode's own lit areas, without the extra windows.
    public var modeHoles: ArraySlice<Hole> { holes.dropLast(extraCount) }

    public init(hole: CGRect?, mode: FocusMode, event: ResolutionEvent? = nil) {
        self.init(holes: hole.map { [Hole(rect: $0, isWindow: mode.holeIsWindow)] } ?? [], mode: mode, event: event)
    }

    public init(holes: [Hole], mode: FocusMode, event: ResolutionEvent? = nil) {
        self.holes = holes; self.mode = mode; self.event = event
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
    /// The displays' frames (same coordinates as the windows'). The margin stays on the displays
    /// a window is on: a window against the edge between two displays would otherwise light a
    /// strip of the other one (seen: 30 pt of the built-in display beside a monitor's window).
    public var displays: [CGRect] = []
    /// Which picture-in-picture windows may stay lit (Deep Focus allows only its apps' ones).
    public var allowsPictureInPicture: (WindowInfo) -> Bool
    /// Processes of the system picture-in-picture agent (Safari, TV, QuickTime): their PiP
    /// windows can't be traced to an app, so they count as whichever video is focused.
    public var systemPiPPIDs: Set<Int32>

    public init(selfPID: Int32, padding: CGFloat = 0, systemPiPPIDs: Set<Int32> = [],
                allowsPictureInPicture: @escaping (WindowInfo) -> Bool = { _ in true }) {
        self.selfPID = selfPID; self.padding = padding; self.systemPiPPIDs = systemPiPPIDs
        self.allowsPictureInPicture = allowsPictureInPicture
    }

    /// Picture-in-picture videos stay lit in every mode: they're what you chose to watch while
    /// working in another window. They come after the mode's own areas (callers read `hole`).
    public func resolve(mode: FocusMode, source: WindowSource, previous: CGRect?) -> Resolution {
        var r = resolveMode(mode, source: source, previous: previous)
        // Picture-in-picture videos and pop-ups (in Deep Focus only the allowed apps'), and system
        // dialogs (always: a Wi-Fi sign-in page or password prompt must never be hidden). Padded
        // like other windows, so corner rounding uses one radius for every window area.
        let allowed = (source.pictureInPictureWindows() + source.floatingWindows()).filter(allowsPictureInPicture)
        for w in allowed + source.systemDialogWindows() where w.pid != selfPID {
            let rect = pad(w.frame)
            guard !r.holes.contains(where: { $0.rect.contains(rect) }) else { continue }
            r.holes.append(Hole(rect: rect, isWindow: true))
            r.extraCount += 1
        }
        // Notification banners (in Deep Focus, not Notification Center's: they stay dark), with
        // their own corners at rest (not a window's: see `NotificationBanners.areas`).
        for (w, radius) in source.notificationBanners() where allowsPictureInPicture(w) && w.pid != selfPID {
            guard !r.holes.contains(where: { $0.rect.contains(w.frame) }) else { continue }
            r.holes.append(Hole(rect: w.frame, isWindow: false, cornerRadius: radius))
            r.extraCount += 1
        }
        return r
    }

    /// `frame` with the margin around it, kept to the displays the window is on.
    public func pad(_ frame: CGRect) -> CGRect {
        let grown = frame.insetBy(dx: -padding, dy: -padding)
        guard padding > 0 else { return grown }
        let on = displays.filter { $0.intersects(frame) }
        guard let first = on.first else { return grown }
        let bounds = on.dropFirst().reduce(first) { $0.union($1) }
        return grown.intersection(bounds)
    }

    /// Whether `pid`'s video plays in a picture-in-picture window that may stay lit.
    func videoIsInPiP(pid: Int32, source: WindowSource) -> Bool {
        PictureInPicture.isPlayingInPiP(videoPID: pid, pipWindows: source.pictureInPictureWindows().filter(allowsPictureInPicture),
                                        agentPIDs: systemPiPPIDs)
    }

    /// You clicked the front app's picture-in-picture window (to pause, skip or move it), which
    /// brought the app to the front with the PiP focused. You're still working where you were:
    /// that window stays lit, not the page behind the PiP, which only shows a placeholder. Only
    /// for a switch made by clicking the PiP: switching with ⌘Tab lights the app's window even
    /// if the app hands focus back to its PiP. Clicking one of the app's windows ends it.
    func isControllingPiP(pid: Int32, source: WindowSource) -> Bool {
        guard let click = source.activationClick else { return false }
        let pips = source.pictureInPictureWindows().filter { $0.pid == pid && $0.frame.contains(click) }
        guard !pips.isEmpty, let focused = source.focusedWindowFrame(of: pid) else { return false }
        return pips.contains { Geometry.isSameFrame($0.frame, focused) }
    }

    private func resolveMode(_ mode: FocusMode, source: WindowSource, previous: CGRect?) -> Resolution {
        if case .crop(nil, let rect) = mode { return Resolution(hole: rect, mode: mode) }

        let windows = source.onScreenWindows()

        func padded(_ r: CGRect) -> CGRect { pad(r) }

        func focusedHole() -> CGRect? {
            guard let pid = source.frontmostPID else { return nil }
            if pid == selfPID || isControllingPiP(pid: pid, source: source) { return previous }
            return WindowSelector.mainWindow(of: pid, in: windows, focused: { source.focusedWindowFrame(of: pid, stack: $0) }, mismatched: source.focusedWindowFrameMismatched)
                .map { padded($0.frame) }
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
            // The front app's own pop-ups that sit away from its window (not merged into it).
            var holes = focusedHole().map { [Hole(rect: $0, isWindow: true)] } ?? []
            if let pid = source.frontmostPID, pid != selfPID, let main = WindowSelector.mainWindow(of: pid, in: windows, focused: { source.focusedWindowFrame(of: pid, stack: $0) }, mismatched: source.focusedWindowFrameMismatched) {
                for w in WindowSelector.detachedPopups(of: main, in: windows) {
                    holes.append(Hole(rect: padded(w.frame), isWindow: true))
                }
            }
            return Resolution(holes: holes, mode: mode)
        case .pin(let id):
            return track(id) { padded(WindowSelector.attachedFrame(of: $0, in: windows)) }
        case .crop(let anchor?, let rel):
            return track(anchor) { Geometry.absolute(rel, in: $0.frame) }
        case .video(let id, let rel):
            // The video moved into picture-in-picture: the page only shows a placeholder, so
            // only the PiP window (lit as an extra) stays lit. Closing PiP brings the player back.
            if let w = windows.first(where: { $0.id == id }), videoIsInPiP(pid: w.pid, source: source) {
                return Resolution(hole: nil, mode: mode)
            }
            return track(id) { w in
                rel.map { Geometry.absolute($0, in: w.frame) } ?? padded(WindowSelector.attachedFrame(of: w, in: windows))
            }
        case .multi(let targets):
            // Each part: on screen → lit; hidden (minimized, other desktop) → skipped for now;
            // closed → dropped from the selection. Nothing left at all → back to follow.
            var holes: [Hole] = []
            var kept: [FocusTarget] = []
            for t in targets {
                switch t {
                case .crop(nil, let rect):
                    holes.append(Hole(rect: rect, isWindow: false)); kept.append(t)
                case .window(let id):
                    if let w = windows.first(where: { $0.id == id }) {
                        holes.append(Hole(rect: padded(WindowSelector.attachedFrame(of: w, in: windows)), isWindow: true))
                        kept.append(t)
                    } else if source.windowExists(id) { kept.append(t) }
                case .crop(let anchor?, let rel):
                    if let w = windows.first(where: { $0.id == anchor }) {
                        holes.append(Hole(rect: Geometry.absolute(rel, in: w.frame), isWindow: false))
                        kept.append(t)
                    } else if source.windowExists(anchor) { kept.append(t) }
                }
            }
            if kept.isEmpty {
                return Resolution(hole: focusedHole(), mode: .follow, event: .targetClosed)
            }
            let next: FocusMode = kept.count == targets.count ? mode : .multi(kept)
            if holes.isEmpty {   // every part temporarily hidden: follow focus meanwhile
                return Resolution(holes: focusedHole().map { [Hole(rect: $0, isWindow: true)] } ?? [], mode: next)
            }
            return Resolution(holes: holes, mode: next)
        case .crop(nil, let rect):
            return Resolution(hole: rect, mode: mode)   // unreachable; handled above
        }
    }
}
