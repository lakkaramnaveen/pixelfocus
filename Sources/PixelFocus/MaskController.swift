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

/// Owns a reusable pool of panes and lays them out from `MaskLayout` rects.
final class MaskController {
    private var pool: [MaskPane] = []
    var onDoubleClick: (() -> Void)?

    func apply(rects: [CGRect], opacity: CGFloat, blockClicks: Bool) {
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

    func hide() {
        pool.forEach { $0.orderOut(nil) }
    }

    /// Drop cached panes, e.g. after a display configuration change.
    func reset() {
        hide()
        pool.forEach { $0.close() }
        pool.removeAll()
    }
}
