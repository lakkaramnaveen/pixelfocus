import AppKit
import PixelFocusCore

/// One black, borderless, non-activating panel. Up to 4 per screen surround the visible hole,
/// so the visible area is a real gap — clicks there always reach the app underneath.
final class MaskPane: NSPanel {
    var onDoubleClick: (() -> Void)?

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 10, height: 10),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .black
        hasShadow = false
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        isMovable = false
        animationBehavior = .none
        sharingType = .none
        let v = MaskView()
        v.pane = self
        contentView = v
    }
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

final class MaskController {
    private var pool: [MaskPane] = []
    private var shownCount = 0
    var onDoubleClick: (() -> Void)?

    func apply(hole: NSRect?, opacity: CGFloat, blockClicks: Bool) {
        let rects = NSScreen.screens.flatMap { Geometry.maskRects(screen: $0.frame, hole: hole?.integral) }
        while pool.count < rects.count {
            let p = MaskPane()
            p.onDoubleClick = { [weak self] in self?.onDoubleClick?() }
            pool.append(p)
        }
        for (i, r) in rects.enumerated() {
            let p = pool[i]
            p.ignoresMouseEvents = !blockClicks
            p.alphaValue = opacity
            if p.frame != r { p.setFrame(r, display: false) }
            if !p.isVisible { p.orderFrontRegardless() }
        }
        for p in pool.dropFirst(rects.count) where p.isVisible { p.orderOut(nil) }
        shownCount = rects.count
    }

    func hide() {
        pool.forEach { $0.orderOut(nil) }
        shownCount = 0
    }

    /// Drop cached panes (e.g. after display configuration changes).
    func reset() {
        hide()
        pool.forEach { $0.close() }
        pool.removeAll()
    }
}
