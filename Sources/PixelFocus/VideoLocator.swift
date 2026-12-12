import AppKit
@preconcurrency import ApplicationServices
import PixelFocusCore

/// Finds the on-screen video player inside an app's windows via the Accessibility API.
///
/// Why Accessibility: it's the only public, browser-agnostic way to get element geometry from
/// another process (AppleScript `execute javascript` needs a hidden per-browser opt-in, and
/// screen capture would need Screen Recording permission and is far more expensive).
///
/// Chromium-based browsers (Chrome, Edge, Brave, Arc, Electron apps) only build their web
/// accessibility tree when a client sets `AXManualAccessibility`. We switch it on the first time
/// video mode needs it and deliberately never switch it off: Chrome doesn't let us read the
/// attribute, so we can't tell whether a screen reader, password manager or other assistive tool
/// already relies on it, and turning it off would break that tool. (No CPU difference in Chrome
/// was measurable either way.)
///
/// All AX calls run on a private serial queue (they are synchronous IPC and can stall on a busy
/// app); results are delivered on the main queue.
/// Window-server id of an AX window. Private but long-stable SPI (used by Rectangle, yabai,
/// AltTab…); the only exact way to pair AX windows with CGWindowList windows, since frames
/// alone are ambiguous (two maximized windows share one frame). We fall back to frames if it fails.
@_silgen_name("_AXUIElementGetWindow")
nonisolated private func _AXUIElementGetWindow(_ element: AXUIElement, _ id: UnsafeMutablePointer<CGWindowID>) -> AXError

// Not on the main actor: the scanning runs on `queue`, and the mutable state is confined to it.
// Only `locate`, which reads the screens, is called from (and runs on) the main thread.
nonisolated final class VideoLocator: @unchecked Sendable {
    struct Hit: Equatable {
        var windowID: UInt32
        /// Player rect in AppKit global coordinates.
        var rect: CGRect
    }

    static var isTrusted: Bool { AXIsProcessTrusted() }

    /// Shows the system "allow Accessibility" prompt (once per app identity).
    static func requestTrust() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    /// Removes this app's Accessibility entry (no admin rights needed for one's own bundle id), so
    /// the next request shows a fresh prompt instead of a stale, already-"on" switch.
    static func resetStaleTrust() {
        guard let id = Bundle.main.bundleIdentifier else { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
        p.arguments = ["reset", "Accessibility", id]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try? p.run()
        p.waitUntilExit()
    }

    static func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    private let queue = DispatchQueue(label: "pixelfocus.video-locator", qos: .userInitiated)
    /// A full scan gives up after this long (a normal one takes ~0.1 s).
    private let scanDeadline: TimeInterval = 2

    init() {
        // Every AX call from this process times out after 0.5 s instead of macOS's 6 s default,
        // so a frozen app can't stall scans (per-element timeouts don't reach child elements).
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.5)
    }
    /// PIDs we already switched Chromium accessibility on for (so the one-time wait for the tree
    /// to build happens once per browser process).
    private var manualAXPIDs = Set<pid_t>()   // queue-confined

    /// Max nodes visited per scan; a heavy page is ~2–5k nodes and a scan takes ~0.1 s.
    private let nodeBudget = 8000

    /// The player element found by the last full scan. Re-reading its frame costs one AX call
    /// (~1 ms) instead of a full tree walk (~100 ms), which keeps video mode cheap. Queue-confined.
    private var cached: (pid: pid_t, windowID: UInt32, element: AXUIElement, kind: VideoCandidate.Kind)?
    private var lastFullScan = Date.distantPast
    /// Even while the cached player stays valid, re-check the whole page this often, in case
    /// another (bigger) player appeared.
    private let fullScanEvery: TimeInterval = 30

    /// Looks for a player in `windows` (front-to-back, AppKit coordinates, all owned by `pid`).
    /// Delivers the first window's best player, or nil.
    /// `fullScan` skips the cached-element shortcut (e.g. after a click, which may switch tabs).
    @MainActor
    func locate(pid: pid_t, windows: [WindowInfo], fullScan: Bool = false, completion: @escaping @MainActor @Sendable (Hit?) -> Void) {
        guard Self.isTrusted, !windows.isEmpty else { completion(nil); return }
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        queue.async { [self] in
            if fullScan { cached = nil }
            let hit = scan(pid: pid, windows: windows, primaryHeight: primaryHeight)
            DispatchQueue.main.async { completion(hit) }
        }
    }

    /// Video mode ended: drop the cached player (accessibility stays on; see the type comment).
    func reset() {
        queue.async { [self] in cached = nil }
    }

    // MARK: - Scanning (queue only)

    private func scan(pid: pid_t, windows: [WindowInfo], primaryHeight: CGFloat) -> Hit? {
        if let hit = quickRefresh(pid: pid, windows: windows, primaryHeight: primaryHeight) { return hit }
        cached = nil
        lastFullScan = Date()
        let deadline = Date().addingTimeInterval(scanDeadline)
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        if !manualAXPIDs.contains(pid),
           AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue) == .success {
            manualAXPIDs.insert(pid)
            // Chromium builds the tree asynchronously after the switch; give it a moment once.
            Thread.sleep(forTimeInterval: 0.35)
        }

        let axWindows = (copy(app, kAXWindowsAttribute) as? [AXUIElement]) ?? []
        let indexed = axWindows.map { w -> (element: AXUIElement, id: CGWindowID?, frame: CGRect?) in
            var id: CGWindowID = 0
            let gotID = _AXUIElementGetWindow(w, &id) == .success && id != 0
            return (w, gotID ? id : nil, frame(of: w).map { Geometry.cgToAppKit($0, primaryHeight: primaryHeight) })
        }

        for win in windows {
            // Exact match by window id; frame match only for windows whose id we couldn't read.
            let ax = indexed.first(where: { $0.id == win.id })?.element
                ?? indexed.first(where: { $0.id == nil && $0.frame.map { Self.close($0, win.frame) } == true })?.element
            guard let ax else { continue }
            var candidates: [VideoCandidate] = []
            var elements: [AXUIElement] = []
            var pauseButtons: [CGRect] = []
            var budget = nodeBudget
            walk(ax, windowCG: Self.toCG(win.frame, primaryHeight: primaryHeight), primaryHeight: primaryHeight,
                 budget: &budget, deadline: deadline, into: &candidates, elements: &elements,
                 pauseButtons: &pauseButtons)
            // A player showing a "Pause" button is the one playing: it wins over a bigger paused one.
            if let best = VideoRegionFinder.bestIndex(candidates, in: win.frame, pauseButtons: pauseButtons) {
                cached = (pid, win.id, elements[best.index], candidates[best.index].kind)
                return Hit(windowID: win.id, rect: best.rect)
            }
        }
        return nil
    }

    /// Re-reads the cached player's frame. nil = cache missing, stale or due for a full scan.
    private func quickRefresh(pid: pid_t, windows: [WindowInfo], primaryHeight: CGFloat) -> Hit? {
        guard let c = cached, c.pid == pid, Date().timeIntervalSince(lastFullScan) < fullScanEvery,
              let win = windows.first(where: { $0.id == c.windowID }) else { return nil }
        AXUIElementSetMessagingTimeout(c.element, 0.25)
        guard let f = frame(of: c.element) else { return nil }   // element gone (navigation, tab switch)
        // Same validity rules as a full scan (size, shape, mostly on screen).
        let candidate = VideoCandidate(frame: Geometry.cgToAppKit(f, primaryHeight: primaryHeight), kind: c.kind)
        guard let rect = VideoRegionFinder.best([candidate], in: win.frame) else { return nil }
        return Hit(windowID: win.id, rect: rect)
    }

    // Immutable, so safe to share (CFArray just isn't marked Sendable).
    nonisolated(unsafe) private static let attrs = [kAXRoleAttribute, kAXRoleDescriptionAttribute, kAXPositionAttribute,
                                kAXSizeAttribute, kAXChildrenAttribute, "AXDOMClassList", "AXDOMIdentifier",
                                kAXDescriptionAttribute, kAXTitleAttribute] as CFArray

    /// Depth-first, pre-order walk with an explicit stack: page trees can nest thousands of levels
    /// deep, and recursion on a background thread (512 KB stack) could overflow. Stops at the
    /// node budget or the deadline (a frozen app answers each call only after the timeout).
    private func walk(_ root: AXUIElement, windowCG: CGRect, primaryHeight: CGFloat, budget: inout Int,
                      deadline: Date, into out: inout [VideoCandidate], elements: inout [AXUIElement],
                      pauseButtons: inout [CGRect]) {
        var stack: [(element: AXUIElement, webDepth: Int)] = [(root, 0)]
        while let (e, webDepth) = stack.popLast(), budget > 0 {
            budget -= 1
            if budget % 256 == 0, Date() > deadline { return }

            var raw: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(e, Self.attrs, [], &raw) == .success,
                  let v = raw as? [AnyObject], v.count == 9 else { continue }
            // Missing attributes come back as AXValue errors, not nil; the casts below filter them.
            let role = v[0] as? String ?? ""
            let depth = role == "AXWebArea" ? webDepth + 1 : webDepth
            var cg: CGRect?
            if let p = point(v[2]), let s = size(v[3]) { cg = CGRect(origin: p, size: s) }

            if let cg, cg.width > 0, cg.height > 0 {
                // Off-window subtrees (other tabs' content, scrolled-away parts) can't hold our player.
                if !cg.intersects(windowCG) { continue }
                // Play/pause buttons tell which player is playing (labelled with their action).
                if role == "AXButton" || role == "AXToggleButton" || role == "AXCheckBox",
                   [v[7], v[8]].contains(where: { ($0 as? String).map(VideoCandidate.isPauseLabel) == true }) {
                    pauseButtons.append(Geometry.cgToAppKit(cg, primaryHeight: primaryHeight))
                }
                if let c = VideoCandidate.classify(
                    frame: Geometry.cgToAppKit(cg, primaryHeight: primaryHeight), role: role,
                    roleDescription: v[1] as? String ?? "", domClasses: v[5] as? [String] ?? [],
                    domIdentifier: v[6] as? String ?? "", webAreaDepth: depth) {
                    out.append(c)
                    elements.append(e)
                }
            }
            // Reversed, so children are visited in document order (same order as recursion).
            for child in ((v[4] as? [AXUIElement]) ?? []).reversed() { stack.append((child, depth)) }
        }
    }

    // MARK: - AX helpers

    private func copy(_ e: AXUIElement, _ attr: String) -> AnyObject? {
        var v: AnyObject?
        return AXUIElementCopyAttributeValue(e, attr as CFString, &v) == .success ? v : nil
    }

    private func frame(of e: AXUIElement) -> CGRect? {
        guard let p = point(copy(e, kAXPositionAttribute)), let s = size(copy(e, kAXSizeAttribute)) else { return nil }
        return CGRect(origin: p, size: s)
    }

    private func point(_ o: AnyObject?) -> CGPoint? {
        guard let o, CFGetTypeID(o) == AXValueGetTypeID() else { return nil }
        var p = CGPoint.zero
        return AXValueGetValue(o as! AXValue, .cgPoint, &p) ? p : nil
    }

    private func size(_ o: AnyObject?) -> CGSize? {
        guard let o, CFGetTypeID(o) == AXValueGetTypeID() else { return nil }
        var s = CGSize.zero
        return AXValueGetValue(o as! AXValue, .cgSize, &s) ? s : nil
    }

    private static func close(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) < 3 && abs(a.minY - b.minY) < 3 && abs(a.width - b.width) < 3 && abs(a.height - b.height) < 3
    }

    /// AppKit -> CG is the same flip as CG -> AppKit.
    private static func toCG(_ r: CGRect, primaryHeight: CGFloat) -> CGRect {
        Geometry.cgToAppKit(r, primaryHeight: primaryHeight)
    }
}
