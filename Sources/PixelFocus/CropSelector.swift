import AppKit
import PixelFocusCore


/// One thing picked in the crop picker.
enum CropPick {
    case rect(NSRect)              // global AppKit rect the user dragged
    case window(WindowInfo)        // user clicked a window without dragging

    var frame: NSRect {
        switch self {
        case .rect(let r): return r
        case .window(let w): return w.frame
        }
    }
}

enum CropResult {
    case rect(NSRect)
    case window(WindowInfo)
    /// Several areas picked with ⇧ (possibly on different displays).
    case multi([CropPick])
    case cancelled
}

/// Picks shared by the picker's views on every display (global coordinates).
private final class CropSession {
    var picks: [CropPick] = []
    var onChange: (() -> Void)?
}

/// Full-screen picker shown on every display: drag to draw the area to keep visible,
/// click to pick a whole window, Esc (or right-click) cancels.
final class CropSelector {
    private var panels: [NSPanel] = []
    private var completion: ((CropResult) -> Void)?
    private var session = CropSession()
    /// Looks up the window under a global point (injected so this UI stays dumb).
    var windowAt: (CGPoint) -> WindowInfo? = { _ in nil }

    var isActive: Bool { !panels.isEmpty }

    func begin(completion: @escaping (CropResult) -> Void) {
        guard panels.isEmpty else { return }
        self.completion = completion
        session = CropSession()
        session.onChange = { [weak self] in self?.panels.forEach { $0.contentView?.needsDisplay = true } }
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
            v.session = session
            v.showsInstructions = (screen == NSScreen.main)
            v.onFinish = { [weak self] r in self?.finish(r) }
            v.windowAt = { [weak self] p in self?.windowAt(p) }
            p.contentView = v
            panels.append(p)
        }
        guard !panels.isEmpty else { finish(.cancelled); return }   // no displays (e.g. mid-reconfiguration)
        NSApp.activate(ignoringOtherApps: true)
        panels.forEach { $0.orderFrontRegardless() }
        let target = panels.first { $0.screen == NSScreen.main } ?? panels.first
        target?.makeKey()
        target?.makeFirstResponder(target?.contentView)

        // Cancel rather than leave a stale overlay: displays changed (panels no longer match),
        // or the user switched to another app (keys like Esc would no longer reach us).
        let nc = NotificationCenter.default
        for name in [NSApplication.didChangeScreenParametersNotification, NSApplication.didResignActiveNotification] {
            observers.append(nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.finish(.cancelled) }
            })
        }
    }

    private var observers: [NSObjectProtocol] = []

    private func finish(_ r: CropResult) {
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers.removeAll()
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
    fileprivate var session: CropSession?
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

    /// Already-picked areas, in this view's coordinates.
    private var pickedRects: [NSRect] {
        guard let window, let session else { return [] }
        return session.picks.map { window.convertFromScreen($0.frame) }.filter { $0.intersects(bounds) }
    }

    override func draw(_ dirty: NSRect) {
        let path = NSBezierPath(rect: bounds)
        for r in pickedRects + (selection.map { [$0] } ?? []) { path.append(NSBezierPath(rect: r)) }
        path.windingRule = .evenOdd
        NSColor.black.withAlphaComponent(0.55).setFill()
        path.fill()

        // Picked areas: outlined and numbered.
        if let window, let session {
            for (n, pick) in session.picks.enumerated() {
                let r = window.convertFromScreen(pick.frame)
                guard r.intersects(bounds) else { continue }
                NSColor.controlAccentColor.setStroke()
                let b = NSBezierPath(rect: r.insetBy(dx: 1.5, dy: 1.5)); b.lineWidth = 3; b.stroke()
                drawPill("\(n + 1)", at: NSPoint(x: r.minX + 22, y: r.maxY - 22), size: 13)
            }
        }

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
            let count = session?.picks.count ?? 0
            let text = count == 0
                ? "Drag an area or click a window to keep it visible  ·  Hold ⇧ to pick several  ·  Esc to cancel"
                : "\(count) picked  ·  ⇧-drag or ⇧-click to add more  ·  Return to finish  ·  Esc to cancel"
            drawPill(text, at: NSPoint(x: bounds.midX, y: bounds.maxY - 90), size: 15)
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
        var pick: CropPick?
        if sel.width >= 24 && sel.height >= 24 {
            pick = .rect(window.convertToScreen(sel))
        } else {
            let p = window.convertPoint(toScreen: convert(e.locationInWindow, from: nil))
            pick = windowAt(p).map { .window($0) }
        }
        start = nil; current = nil; needsDisplay = true
        guard let pick, let session else { return }

        // ⇧, or anything already picked, means building a multi-area selection.
        if e.modifierFlags.contains(.shift) || !session.picks.isEmpty {
            // ⇧-clicking a window that's already picked removes it again.
            if case .window(let w) = pick, let i = session.picks.firstIndex(where: {
                if case .window(let o) = $0 { return o.id == w.id } else { return false } }) {
                session.picks.remove(at: i)
            } else {
                session.picks.append(pick)
            }
            session.onChange?()
            return
        }
        switch pick {
        case .rect(let r): onFinish?(.rect(r))
        case .window(let w): onFinish?(.window(w))
        }
    }

    /// Return finishes a multi-area selection.
    private func finishMulti() {
        guard let session, !session.picks.isEmpty else { return }
        onFinish?(session.picks.count == 1 ? Self.single(session.picks[0]) : .multi(session.picks))
    }

    private static func single(_ p: CropPick) -> CropResult {
        switch p {
        case .rect(let r): return .rect(r)
        case .window(let w): return .window(w)
        }
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    /// The pointer moved to another display: its highlight is drawn there, not left behind here.
    override func mouseExited(with e: NSEvent) {
        if hover != nil { hover = nil; needsDisplay = true }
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
        switch e.keyCode {
        case 53: onFinish?(.cancelled)
        case 36, 76: finishMulti()          // Return / keypad Enter
        default: super.keyDown(with: e)
        }
    }
    override func cancelOperation(_ sender: Any?) { onFinish?(.cancelled) }
}
