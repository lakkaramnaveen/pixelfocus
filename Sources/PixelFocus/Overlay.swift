import AppKit
import QuartzCore

/// A borderless, click-through black window covering one screen, with a hole
/// cut out where the focused window sits.
final class OverlayWindow: NSWindow {
    private let shape = CAShapeLayer()

    init(screen: NSScreen) {
        super.init(contentRect: screen.frame, styleMask: .borderless,
                   backing: .buffered, defer: false)
        setFrame(screen.frame, display: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true          // clicks pass through to apps below
        isReleasedWhenClosed = false
        level = .screenSaver               // above normal windows & menu bar
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        sharingType = .none                // keep it out of screenshots/recordings

        let view = NSView(frame: NSRect(origin: .zero, size: screen.frame.size))
        view.wantsLayer = true
        shape.fillColor = NSColor.black.cgColor
        shape.fillRule = .evenOdd
        view.layer?.addSublayer(shape)
        contentView = view
    }

    /// `hole` is in global AppKit coordinates (bottom-left origin).
    func update(hole: NSRect?, opacity: CGFloat) {
        let bounds = CGRect(origin: .zero, size: frame.size)
        let path = CGMutablePath()
        path.addRect(bounds)
        if let hole {
            let local = hole.offsetBy(dx: -frame.minX, dy: -frame.minY).intersection(bounds)
            if !local.isNull && !local.isEmpty { path.addRect(local) }
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shape.frame = bounds
        shape.path = path
        shape.opacity = Float(opacity)
        CATransaction.commit()
    }
}
