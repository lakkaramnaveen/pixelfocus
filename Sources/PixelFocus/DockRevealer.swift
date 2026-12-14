import AppKit
import PixelFocusCore

/// Lights the Dock while the pointer is on it, so apps stay one click away in focus mode.
///
/// No global mouse monitoring: a 2-pt strip along the Dock's edge (above the mask) gets
/// `mouseEntered` from the window server, so nothing runs until the pointer actually reaches the
/// edge. Then the mask opens over the Dock's area (a real gap, so the Dock's own auto-show trigger
/// receives the pointer) and black panes fill it *under* the Dock, so only the Dock's icons show,
/// magnified or not, with no lit rectangle around them. A light 8 Hz check closes it again shortly
/// after the pointer leaves.
final class DockRevealer {
    /// The lit Dock area, or nil. Set by this class; the controller lights it.
    var onChange: ((CGRect?) -> Void)?
    private(set) var revealed: CGRect?

    private var strips: [HotStripPane] = []
    private var exitTimer: Timer?
    private var leftAt: TimeInterval?
    /// Stays lit this long after the pointer leaves (the Dock itself hides with a similar delay).
    private let linger: TimeInterval = 0.5

    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    var isInstalled: Bool { !strips.isEmpty }
    /// The Dock's edge the strips were put on.
    private var installedEdge: DockEdge?
    private var edgeCheckedAt: TimeInterval = 0

    /// Whether the Dock has moved to another edge since the strips were put on (moved in System
    /// Settings, or `defaults` and a Dock restart): left where they were, they'd never reveal it.
    /// Its preferences are read at most once a second.
    var dockMoved: Bool {
        guard isInstalled, now - edgeCheckedAt >= 1 else { return false }
        edgeCheckedAt = now
        return Self.dock.edge != installedEdge
    }

    /// Puts the hot strips on `screens` (the displays being blacked out).
    func install(screens: [NSScreen]) {
        remove()
        let edge = Self.dock.edge
        installedEdge = edge
        edgeCheckedAt = now
        for r in DockReveal.hotStrips(screens: screens.map(\.frame), edge: edge) {
            guard let screen = screens.first(where: { $0.frame.intersects(r) }) else { continue }
            let p = HotStripPane(frame: r)
            p.onEnter = { [weak self] in self?.reveal(on: screen) }
            p.orderFrontRegardless()
            strips.append(p)
        }
    }

    func remove() {
        strips.forEach { $0.orderOut(nil); $0.close() }
        strips.removeAll()
        conceal()
    }

    private func reveal(on screen: NSScreen) {
        let d = Self.dock
        let area = DockReveal.area(screen: screen.frame, visible: screen.visibleFrame, edge: d.edge,
                                   tileSize: d.tileSize, magnifiedSize: d.magnifiedSize)
        leftAt = nil
        guard revealed != area else { return }
        Log.focus.info("Dock revealed on \(screen.localizedName, privacy: .public): area \(String(describing: area), privacy: .public), pointer \(String(describing: NSEvent.mouseLocation), privacy: .public)")
        revealed = area
        strips.forEach { $0.orderOut(nil) }   // inside the hole now; the Dock needs the pointer
        onChange?(area)
        exitTimer?.invalidate()
        let t = Timer(timeInterval: 0.125, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.checkPointer() } }
        t.tolerance = 0.03
        RunLoop.main.add(t, forMode: .common)
        exitTimer = t
    }

    private func checkPointer() {
        guard let area = revealed else { return }
        if !DockReveal.pointerLeft(NSEvent.mouseLocation, area: area) { leftAt = nil; return }
        if leftAt == nil { leftAt = now }
        if let l = leftAt, now - l >= linger { conceal() }
    }

    private func conceal() {
        exitTimer?.invalidate(); exitTimer = nil
        leftAt = nil
        guard revealed != nil else { return }
        Log.focus.info("Dock concealed, pointer \(String(describing: NSEvent.mouseLocation), privacy: .public)")
        revealed = nil
        strips.forEach { $0.orderFrontRegardless() }
        onChange?(nil)
    }

    /// The Dock's position and icon sizes, from its own preferences (re-read on every reveal,
    /// so moving the Dock or changing its size needs no restart).
    static var dock: (edge: DockEdge, tileSize: CGFloat, magnifiedSize: CGFloat?) {
        let d = UserDefaults(suiteName: "com.apple.dock")
        let edge = DockEdge(rawValue: d?.string(forKey: "orientation") ?? "") ?? .bottom
        let tile = CGFloat(d?.double(forKey: "tilesize") ?? 0)
        let magnified = d?.bool(forKey: "magnification") == true ? CGFloat(d?.double(forKey: "largesize") ?? 0) : nil
        return (edge, tile > 0 ? tile : 48, magnified)
    }
}

/// A thin strip along the Dock's edge that reports the pointer arriving. Almost transparent
/// (1 % black): invisible over the mask and over a window touching the edge, but still a hit
/// target, because the window server only passes the pointer through fully transparent pixels.
private final class HotStripPane: NSPanel {
    var onEnter: (() -> Void)?

    init(frame: CGRect) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = NSColor.black.withAlphaComponent(0.01)
        hasShadow = false
        level = Levels.appWindowWhileFocused
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        animationBehavior = .none
        sharingType = .none
        let v = HotStripView()
        v.onEnter = { [weak self] in self?.onEnter?() }
        contentView = v
    }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    // Purely visual: hidden from VoiceOver and other assistive apps, which otherwise list every
    // pane as an untitled dialog (measured: 19 of them with one window lit).
    override func isAccessibilityElement() -> Bool { false }
}

private final class HotStripView: NSView {
    var onEnter: (() -> Void)?
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }
    override func mouseEntered(with event: NSEvent) { onEnter?() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
