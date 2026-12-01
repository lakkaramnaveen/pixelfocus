import AppKit
import PixelFocusCore

/// One black, borderless, non-activating panel. A few of these tile around the visible area,
/// so that area is a real gap: clicks, scrolling and hover reach the app underneath without
/// any hit-testing tricks.
final class MaskPane: NSPanel {
    var onDoubleClick: (() -> Void)?

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 10, height: 10),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .black
        hasShadow = false
        level = Levels.mask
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
        NSColor.black.setFill()
        path.fill()
    }
}

/// Owns a reusable pool of panes and lays them out from `MaskLayout` rects.
final class MaskController {
    private var pool: [MaskPane] = []
    private var cornerPool: [CornerPane] = []
    var onDoubleClick: (() -> Void)?

    func apply(rects: [CGRect], corners: [CornerPatch] = [], opacity: CGFloat, blockClicks: Bool) {
        applyCorners(corners, opacity: opacity)
        while pool.count < rects.count {
            let p = MaskPane()
            p.onDoubleClick = { [weak self] in self?.onDoubleClick?() }
            pool.append(p)
        }
        // Resize all panes first, then show; avoids a frame where a pane covers the hole.
        for (p, r) in zip(pool, rects) {
            p.ignoresMouseEvents = !blockClicks
            p.alphaValue = opacity
            if p.frame != r { p.setFrame(r, display: false) }
        }
        for p in pool.prefix(rects.count) where !p.isVisible { p.orderFrontRegardless() }
        for p in pool.dropFirst(rects.count) where p.isVisible { p.orderOut(nil) }
    }

    private func applyCorners(_ corners: [CornerPatch], opacity: CGFloat) {
        while cornerPool.count < corners.count { cornerPool.append(CornerPane()) }
        for (p, c) in zip(cornerPool, corners) {
            p.alphaValue = opacity
            if p.corner != c.corner { p.corner = c.corner }
            if p.frame != c.rect { p.setFrame(c.rect, display: true) }
        }
        for p in cornerPool.prefix(corners.count) where !p.isVisible { p.orderFrontRegardless() }
        for p in cornerPool.dropFirst(corners.count) where p.isVisible { p.orderOut(nil) }
    }

    func hide() {
        pool.forEach { $0.orderOut(nil) }
        cornerPool.forEach { $0.orderOut(nil) }
    }

    /// Drop cached panes, e.g. after a display configuration change.
    func reset() {
        hide()
        pool.forEach { $0.close() }
        pool.removeAll()
        cornerPool.forEach { $0.close() }
        cornerPool.removeAll()
    }
}
