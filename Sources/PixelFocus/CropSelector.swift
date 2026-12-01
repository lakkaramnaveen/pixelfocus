import AppKit
import PixelFocusCore


enum CropResult {
    case rect(NSRect)              // global AppKit rect the user dragged
    case window(WindowInfo)        // user clicked a window without dragging
    case cancelled
}

/// Full-screen picker shown on every display: drag to draw the area to keep visible,
/// click to pick a whole window, Esc (or right-click) cancels.
final class CropSelector {
    private var panels: [NSPanel] = []
    private var completion: ((CropResult) -> Void)?
    /// Looks up the window under a global point (injected so this UI stays dumb).
    var windowAt: (CGPoint) -> WindowInfo? = { _ in nil }

    var isActive: Bool { !panels.isEmpty }

    func begin(completion: @escaping (CropResult) -> Void) {
        guard panels.isEmpty else { return }
        self.completion = completion
        for screen in NSScreen.screens {
            let p = CropPanel(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            p.setFrame(screen.frame, display: false)
            p.isOpaque = false
            p.backgroundColor = .clear
            p.level = Levels.cropPicker
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            p.isReleasedWhenClosed = false
            p.sharingType = .none
            let v = CropView(frame: NSRect(origin: .zero, size: screen.frame.size))
            v.showsInstructions = (screen == NSScreen.main)
            v.onFinish = { [weak self] r in self?.finish(r) }
            v.windowAt = { [weak self] p in self?.windowAt(p) }
            p.contentView = v
            panels.append(p)
        }
        NSApp.activate(ignoringOtherApps: true)
        panels.forEach { $0.orderFrontRegardless() }
        let target = panels.first { $0.screen == NSScreen.main } ?? panels.first
        target?.makeKey()
        target?.makeFirstResponder(target?.contentView)
    }

    private func finish(_ r: CropResult) {
        panels.forEach { $0.orderOut(nil) }
        panels.removeAll()
        let c = completion
        completion = nil
        c?(r)
    }
}

private final class CropPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

private final class CropView: NSView {
    var onFinish: ((CropResult) -> Void)?
    var windowAt: (CGPoint) -> WindowInfo? = { _ in nil }
    var showsInstructions = false
    private var hover: NSRect?   // window highlighted under the cursor before dragging
    private var start: NSPoint?
    private var current: NSPoint?

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }

    private var selection: NSRect? {
        guard let s = start, let c = current else { return nil }
        return Geometry.rect(from: s, to: c)
    }

    override func draw(_ dirty: NSRect) {
        let path = NSBezierPath(rect: bounds)
        if let sel = selection {
            path.append(NSBezierPath(rect: sel))
            path.windingRule = .evenOdd
        }
        NSColor.black.withAlphaComponent(0.55).setFill()
        path.fill()

        if selection == nil, let hover {
            NSColor.controlAccentColor.withAlphaComponent(0.9).setStroke()
            let b = NSBezierPath(rect: hover.insetBy(dx: 2, dy: 2)); b.lineWidth = 3; b.stroke()
        }

        if let sel = selection {
            NSColor.white.setStroke()
            let b = NSBezierPath(rect: sel.insetBy(dx: -1, dy: -1)); b.lineWidth = 2; b.stroke()
            let label = "\(Int(sel.width)) × \(Int(sel.height))"
            drawPill(label, at: NSPoint(x: sel.midX, y: max(sel.minY - 22, 20)), size: 12)
        }
        if showsInstructions && start == nil {
            drawPill("Drag to choose the area to keep visible  ·  Click a window to keep all of it  ·  Esc to cancel",
                     at: NSPoint(x: bounds.midX, y: bounds.maxY - 90), size: 15)
        }
    }

    private func drawPill(_ text: String, at center: NSPoint, size: CGFloat) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: size, weight: .medium), .foregroundColor: NSColor.white]
        let s = NSAttributedString(string: text, attributes: attrs)
        let sz = s.size()
        let r = NSRect(x: center.x - sz.width / 2 - 14, y: center.y - sz.height / 2 - 7,
                       width: sz.width + 28, height: sz.height + 14)
        NSColor(white: 0.12, alpha: 0.92).setFill()
        NSBezierPath(roundedRect: r, xRadius: r.height / 2, yRadius: r.height / 2).fill()
        s.draw(at: NSPoint(x: r.minX + 14, y: r.minY + 7))
    }

    override func mouseDown(with e: NSEvent) {
        hover = nil
        start = convert(e.locationInWindow, from: nil)
        current = start
        needsDisplay = true
    }
    override func mouseDragged(with e: NSEvent) {
        current = convert(e.locationInWindow, from: nil)
        needsDisplay = true
    }
    override func mouseUp(with e: NSEvent) {
        guard let window, let sel = selection else { return }
        if sel.width >= 24 && sel.height >= 24 {
            onFinish?(.rect(window.convertToScreen(sel)))
        } else {
            let p = window.convertPoint(toScreen: convert(e.locationInWindow, from: nil))
            if let w = windowAt(p) { onFinish?(.window(w)) }
            else { start = nil; current = nil; needsDisplay = true }
        }
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    /// Highlight the window under the cursor so "click to keep this window" is discoverable.
    override func mouseMoved(with e: NSEvent) {
        guard start == nil, let window else { return }
        let p = window.convertPoint(toScreen: convert(e.locationInWindow, from: nil))
        let r = windowAt(p).map { window.convertFromScreen($0.frame) }
        if r != hover { hover = r; needsDisplay = true }
    }

    override func rightMouseDown(with e: NSEvent) { onFinish?(.cancelled) }

    override func keyDown(with e: NSEvent) {
        if e.keyCode == 53 { onFinish?(.cancelled) } else { super.keyDown(with: e) }
    }
    override func cancelOperation(_ sender: Any?) { onFinish?(.cancelled) }
}
