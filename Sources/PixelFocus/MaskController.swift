import AppKit
import PixelFocusCore

/// The colour the black is drawn in: white while Invert Colours is on (Accessibility → Display,
/// Smart or Classic), so it shows as black. Drawn black, inverted, it was bright white.
enum MaskInk {
    static var color: NSColor { inverted ? .white : .black }

    /// Smart Invert sets `accessibilityDisplayShouldInvertColors`. Classic Invert doesn't (it
    /// reports false, meaning apps shouldn't adjust: everything is inverted anyway), so it's
    /// read from the Accessibility settings themselves.
    static var inverted: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldInvertColors || classicInvert
    }

    static var classicInvert: Bool {
        let domain = "com.apple.universalaccess" as CFString
        CFPreferencesAppSynchronize(domain)   // changed by System Settings a moment ago
        func on(_ key: String) -> Bool {
            (CFPreferencesCopyAppValue(key as CFString, domain) as? NSNumber)?.boolValue ?? false
        }
        return on("whiteOnBlack") && on("classicInvertColor")
    }
}

/// One black, borderless, non-activating panel. A few of these tile around the visible area,
/// so that area is a real gap: clicks, scrolling and hover reach the app underneath without
/// any hit-testing tricks.
final class MaskPane: NSPanel {
    var onDoubleClick: (() -> Void)?

    init(level: NSWindow.Level = Levels.mask) {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 10, height: 10),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = MaskInk.color
        hasShadow = false
        self.level = level
        // On every Space, including full-screen ones; ignored by Cmd-` cycling and Exposé.
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        isMovable = false
        animationBehavior = .none
        sharingType = .none          // excluded from screenshots / screen recordings
        let v = MaskView()
        v.pane = self
        contentView = v
    }

    // Never steal focus from the window the user is watching.
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    // Purely visual: hidden from VoiceOver and other assistive apps, which otherwise list every
    // pane as an untitled dialog (measured: 19 of them with one window lit).
    override func isAccessibilityElement() -> Bool { false }
}

private final class MaskView: NSView {
    weak var pane: MaskPane?
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with e: NSEvent) {
        if e.clickCount == 2 { pane?.onDoubleClick?() }
    }
}

/// A small square at one corner of the hole: black outside a quarter circle, so the mask follows
/// the window's rounded corner instead of leaving the desktop showing. Always click-through, so
/// dragging a window by its corner to resize still works.
final class CornerPane: NSPanel {
    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 16, height: 16),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = Levels.mask
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        animationBehavior = .none
        sharingType = .none
        ignoresMouseEvents = true
        contentView = CornerView()
    }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    // Purely visual: hidden from VoiceOver and other assistive apps, which otherwise list every
    // pane as an untitled dialog (measured: 19 of them with one window lit).
    override func isAccessibilityElement() -> Bool { false }

    var corner: Corner = .topLeft {
        didSet { (contentView as? CornerView)?.corner = corner }
    }
}

private final class CornerView: NSView {
    var corner: Corner = .topLeft { didSet { needsDisplay = true } }

    override func draw(_ dirty: NSRect) {
        let r = bounds.width
        // Center of the window's corner arc, in this square's coordinates (y up).
        let c: NSPoint
        switch corner {
        case .topLeft: c = NSPoint(x: r, y: 0)
        case .topRight: c = NSPoint(x: 0, y: 0)
        case .bottomLeft: c = NSPoint(x: r, y: r)
        case .bottomRight: c = NSPoint(x: 0, y: r)
        }
        let path = NSBezierPath(rect: bounds)
        path.appendOval(in: NSRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
        path.windingRule = .evenOdd
        MaskInk.color.setFill()
        path.fill()
    }
}

/// Owns a reusable pool of panes and lays them out from `MaskLayout` rects.
final class MaskController {
    /// Invert Colours turned on or off: repaint every pane, shown or pooled, in the new ink.
    func inkChanged() {
        let ink = MaskInk.color
        for p in pool + underDockPool { p.backgroundColor = ink }
        for c in cornerPool { c.contentView?.needsDisplay = true }
    }

    private var pool: [MaskPane] = []
    private var cornerPool: [CornerPane] = []
    /// Black under the revealed Dock (see `DockReveal.underDock`). Click-through, so the Dock's
    /// own auto-show and the pointer behave as if nothing were there.
    private var underDockPool: [MaskPane] = []
    var onDoubleClick: (() -> Void)?
    /// Bumped by every apply/hide, so a fade-out that finishes after a newer apply leaves it alone.
    private var generation = 0

    /// How a change is shown: instantly, or with the lit area sliding (window switch) and the
    /// black fading in (focus turned on).
    enum Transition { case instant, animated }
    /// Short, and eased out: the lit area moves most in the first frames, so the window you
    /// switched to is (nearly) uncovered at once and only the last few points glide.
    /// (Measured with scripts/latency.sh: the black starts moving ~10 ms after an app switch and
    /// ~30–40 ms after ⌘`, so the animation was most of what you waited for; shortened from
    /// 0.12 / 0.22 s.)
    static let slideDuration: TimeInterval = 0.08
    static let fadeDuration: TimeInterval = 0.15

    private var visibleCount: Int { pool.filter(\.isVisible).count }
    private var visibleCornerCount: Int { cornerPool.filter(\.isVisible).count }

    func apply(rects: [CGRect], corners: [CornerPatch] = [], underDock: [CGRect] = [], opacity: CGFloat,
               blockClicks: Bool, transition: Transition = .instant) {
        // Black goes under the Dock before the mask opens there, and the mask closes before it
        // goes: the desktop never flashes through.
        if !underDock.isEmpty { applyUnderDock(underDock, opacity: opacity) }
        defer { if underDock.isEmpty { applyUnderDock([], opacity: opacity) } }
        generation += 1
        let wasHidden = visibleCount == 0
        // Sliding works pane by pane, so only when the tiling keeps its shape (same pane count);
        // otherwise, or when the panes are just appearing, jump (and fade in instead).
        let slide = transition == .animated && !wasHidden && rects.count == visibleCount
            && corners.count == visibleCornerCount
            && MaskTransition.canSlide(from: pool.prefix(rects.count).map(\.frame), to: rects,
                                       screens: NSScreen.screens.map(\.frame))
        let fadeIn = transition == .animated && wasHidden && !rects.isEmpty
        if slide {
            // A slide still running is replaced pane by pane: one already where the new slide
            // wants it would otherwise be skipped and carried on to the old target.
            let replacing = ProcessInfo.processInfo.systemUptime < slidingUntil
            slidingUntil = ProcessInfo.processInfo.systemUptime + Self.slideDuration
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = Self.slideDuration
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                for (p, r) in zip(pool, rects) {
                    p.ignoresMouseEvents = !blockClicks
                    p.alphaValue = opacity
                    if replacing || p.frame != r { p.animator().setFrame(r, display: true) }
                }
                for (p, c) in zip(cornerPool, corners) {
                    p.alphaValue = opacity
                    if p.corner != c.corner { p.corner = c.corner }
                    if replacing || p.frame != c.rect { p.animator().setFrame(c.rect, display: true) }
                }
            }
            return
        }
        // A slide still running would carry on to its old targets over the frames set below
        // (measured: during a zoom the menu bar's pane slid off the screen), so replace it.
        let stopSlide = ProcessInfo.processInfo.systemUptime < slidingUntil
        slidingUntil = 0
        applyCorners(corners, opacity: fadeIn ? 0 : opacity, stopSlide: stopSlide)
        while pool.count < rects.count {
            let p = MaskPane()
            p.onDoubleClick = { [weak self] in self?.onDoubleClick?() }
            pool.append(p)
        }
        // Resize all panes first, then show; avoids a frame where a pane covers the hole.
        for (p, r) in zip(pool, rects) {
            p.ignoresMouseEvents = !blockClicks
            Self.setAlpha(p, fadeIn ? 0 : opacity)   // transparent before it's shown, when fading in
            Self.setFrame(p, r, stopSlide: stopSlide)
        }
        for p in pool.prefix(rects.count) where !p.isVisible { p.orderFrontRegardless() }
        for p in pool.dropFirst(rects.count) where p.isVisible { p.orderOut(nil) }
        if fadeIn {
            let shown = Array(pool.prefix(rects.count)) as [NSWindow] + Array(cornerPool.prefix(corners.count))
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = Self.fadeDuration
                shown.forEach { $0.animator().alphaValue = opacity }
            }
        }
    }

    private func applyUnderDock(_ rects: [CGRect], opacity: CGFloat) {
        while underDockPool.count < rects.count {
            let p = MaskPane(level: Levels.underDock)
            p.ignoresMouseEvents = true
            underDockPool.append(p)
        }
        for (p, r) in zip(underDockPool, rects) {
            Self.setAlpha(p, opacity)
            if p.frame != r { p.setFrame(r, display: false) }
            if !p.isVisible { p.orderFrontRegardless() }
        }
        for p in underDockPool.dropFirst(rects.count) where p.isVisible { p.orderOut(nil) }
    }

    private func applyCorners(_ corners: [CornerPatch], opacity: CGFloat, stopSlide: Bool) {
        while cornerPool.count < corners.count { cornerPool.append(CornerPane()) }
        for (p, c) in zip(cornerPool, corners) {
            Self.setAlpha(p, opacity)
            // Its drawing depends only on the corner and the size: a pure move (every step of a
            // drag) needs no redraw, but a pane reused for another corner must show the new shape
            // in the same frame it moves (a queued redraw could show the old one for a frame).
            let redraw = p.corner != c.corner || p.frame.size != c.rect.size
            if p.corner != c.corner { p.corner = c.corner }
            Self.setFrame(p, c.rect, stopSlide: stopSlide, display: redraw)
        }
        for p in cornerPool.prefix(corners.count) where !p.isVisible { p.orderFrontRegardless() }
        for p in cornerPool.dropFirst(corners.count) where p.isVisible { p.orderOut(nil) }
    }

    /// When the last slide ends (0: none running).
    private var slidingUntil: TimeInterval = 0

    /// Puts a pane in place at once. With a slide running, through a zero-length animation that
    /// replaces it (a plain `setFrame` would be overridden by the slide's next step, and a pane
    /// that's momentarily at its target would be skipped and then carried past it).
    private static func setFrame(_ w: NSWindow, _ r: CGRect, stopSlide: Bool, display: Bool = false) {
        if stopSlide {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0
                w.animator().setFrame(r, display: display)
            }
        } else if w.frame != r {
            w.setFrame(r, display: display)
        }
    }

    /// Sets a pane's darkness at once, replacing any fade still running on it (a plain
    /// assignment could be overwritten by the fade's next step).
    private static func setAlpha(_ w: NSWindow, _ a: CGFloat) {
        guard w.alphaValue != a else { return }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0
            w.animator().alphaValue = a
        }
    }

    func hide() {
        generation += 1
        pool.forEach { $0.orderOut(nil) }
        cornerPool.forEach { $0.orderOut(nil) }
        underDockPool.forEach { $0.orderOut(nil) }
    }

    /// Fades the black out, then hides it (unless something was shown again meanwhile).
    func fadeOut() {
        let shown = (pool as [NSWindow] + cornerPool + underDockPool).filter(\.isVisible)
        guard !shown.isEmpty else { return }
        generation += 1
        let g = generation
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = Self.fadeDuration
            shown.forEach { $0.animator().alphaValue = 0 }
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.generation == g else { return }
                self.hide()
            }
        })
    }

    /// Drop cached panes, e.g. after a display configuration change.
    /// Typical pane counts (one window lit, rounded corners): a cold first "on" then just shows them.
    static let prewarmPanes = 12, prewarmCorners = 8

    /// Creates the usual panes ahead of time, hidden (see `FocusController.prewarm`).
    func prewarm() {
        while pool.count < Self.prewarmPanes {
            let p = MaskPane()
            p.onDoubleClick = { [weak self] in self?.onDoubleClick?() }
            pool.append(p)
        }
        while cornerPool.count < Self.prewarmCorners { cornerPool.append(CornerPane()) }
    }

    func reset() {
        hide()
        pool.forEach { $0.close() }
        pool.removeAll()
        cornerPool.forEach { $0.close() }
        cornerPool.removeAll()
        underDockPool.forEach { $0.close() }
        underDockPool.removeAll()
    }
}
