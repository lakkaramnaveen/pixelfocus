import AppKit
import ApplicationServices
import PixelFocusCore

/// Finds the on-screen video player inside an app's windows via the Accessibility API.
///
/// Why Accessibility: it's the only public, browser-agnostic way to get element geometry from
/// another process (AppleScript `execute javascript` needs a hidden per-browser opt-in, and
/// screen capture would need Screen Recording permission and is far more expensive).
///
/// Chromium-based browsers (Chrome, Edge, Brave, Arc, Electron apps) only build their web
/// accessibility tree when a client sets `AXManualAccessibility`. That has a CPU/memory cost in
/// the browser, so we switch it on only while video mode needs it and switch it back off after.
///
/// All AX calls run on a private serial queue (they are synchronous IPC and can stall on a busy
/// app); results are delivered on the main queue.
final class VideoLocator {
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

    static func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    private let queue = DispatchQueue(label: "pixelfocus.video-locator", qos: .userInitiated)
    /// PIDs we switched Chromium accessibility on for (so we only ever undo our own change).
    private var manualAXPIDs = Set<pid_t>()   // queue-confined

    /// Max nodes visited per scan; a heavy page is ~2–5k nodes and a scan takes ~0.1 s.
    private let nodeBudget = 8000

    /// Looks for a player in `windows` (front-to-back, AppKit coordinates, all owned by `pid`).
    /// Delivers the first window's best player, or nil.
    func locate(pid: pid_t, windows: [WindowInfo], completion: @escaping (Hit?) -> Void) {
        guard Self.isTrusted, !windows.isEmpty else { completion(nil); return }
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        queue.async { [self] in
            let hit = scan(pid: pid, windows: windows, primaryHeight: primaryHeight)
            DispatchQueue.main.async { completion(hit) }
        }
    }

    /// Undo `AXManualAccessibility` for apps we enabled it on (when video mode ends).
    func releaseAll() {
        queue.async { [self] in
            for pid in manualAXPIDs {
                AXUIElementSetAttributeValue(AXUIElementCreateApplication(pid),
                                             "AXManualAccessibility" as CFString, kCFBooleanFalse)
            }
            manualAXPIDs.removeAll()
        }
    }

    // MARK: - Scanning (queue only)

    private func scan(pid: pid_t, windows: [WindowInfo], primaryHeight: CGFloat) -> Hit? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        if !manualAXPIDs.contains(pid),
           AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue) == .success {
            manualAXPIDs.insert(pid)
            // Chromium builds the tree asynchronously after the switch; give it a moment once.
            Thread.sleep(forTimeInterval: 0.35)
        }

        let axWindows = (copy(app, kAXWindowsAttribute) as? [AXUIElement]) ?? []
        let framed = axWindows.compactMap { w -> (AXUIElement, CGRect)? in
            guard let f = frame(of: w) else { return nil }
            return (w, Geometry.cgToAppKit(f, primaryHeight: primaryHeight))
        }

        for win in windows {
            // Match AX windows to window-server windows by frame (AX has no public window id).
            guard let ax = framed.first(where: { Self.close($0.1, win.frame) })?.0 else { continue }
            var candidates: [VideoCandidate] = []
            var budget = nodeBudget
            walk(ax, webDepth: 0, windowCG: Self.toCG(win.frame, primaryHeight: primaryHeight),
                 primaryHeight: primaryHeight, budget: &budget, into: &candidates)
            if let rect = VideoRegionFinder.best(candidates, in: win.frame) {
                return Hit(windowID: win.id, rect: rect)
            }
        }
        return nil
    }

    private static let attrs = [kAXRoleAttribute, kAXRoleDescriptionAttribute, kAXPositionAttribute,
                                kAXSizeAttribute, kAXChildrenAttribute, "AXDOMClassList", "AXDOMIdentifier"] as CFArray

    private func walk(_ e: AXUIElement, webDepth: Int, windowCG: CGRect, primaryHeight: CGFloat,
                      budget: inout Int, into out: inout [VideoCandidate]) {
        guard budget > 0 else { return }
        budget -= 1

        var raw: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(e, Self.attrs, [], &raw) == .success,
              let v = raw as? [AnyObject], v.count == 7 else { return }
        // Missing attributes come back as AXValue errors, not nil; the casts below filter them.
        let role = v[0] as? String ?? ""
        let depth = role == "AXWebArea" ? webDepth + 1 : webDepth
        var cg: CGRect?
        if let p = point(v[2]), let s = size(v[3]) { cg = CGRect(origin: p, size: s) }

        if let cg, cg.width > 0, cg.height > 0 {
            // Off-window subtrees (other tabs' content, scrolled-away parts) can't hold our player.
            if !cg.intersects(windowCG) { return }
            if let c = VideoCandidate.classify(
                frame: Geometry.cgToAppKit(cg, primaryHeight: primaryHeight), role: role,
                roleDescription: v[1] as? String ?? "", domClasses: v[5] as? [String] ?? [],
                domIdentifier: v[6] as? String ?? "", webAreaDepth: depth) {
                out.append(c)
            }
        }
        for child in (v[4] as? [AXUIElement]) ?? [] {
            walk(child, webDepth: depth, windowCG: windowCG, primaryHeight: primaryHeight, budget: &budget, into: &out)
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
