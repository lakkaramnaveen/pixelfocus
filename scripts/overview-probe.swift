// Used by scripts/overview.sh. Opens Mission Control (no argument), App Exposé ("2") or Show
// Desktop ("1"), keeps it up 1.5 s, closes it (Escape; Show Desktop: TextEdit brought forward), and watches
// every ~5 ms (with DEBUG set, prints each change):
// Prints: shown_ms aside_ms stayed back_ms ok right_ms
//   shown_ms  when the overview's window appeared (after opening)
//   aside_ms  when PixelFocus's black was out of the way (no pane above 10 % opacity)
//   stayed    1 if it stayed out of the way while the overview was up
//   back_ms   after the overview closed, when the black was back (a pane above 90 %)
//   ok        1 if, then (within 1.5 s), the front window's centre is lit and a far point is black
//   right_ms  how long after the black was back and TextEdit in front that was so
import AppKit

let mode = CommandLine.arguments.count > 1 ? [CommandLine.arguments[1]] : []
let far = CGPoint(x: 120, y: 1000)   // window-server coordinates: bottom left, clear of the test windows
let pf = Set(NSRunningApplication.runningApplications(withBundleIdentifier: "com.pixelfocus.app").map(\.processIdentifier))
func list() -> [[String: Any]] { CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? [] }
func rect(_ w: [String: Any]) -> CGRect { CGRect(dictionaryRepresentation: w[kCGWindowBounds as String] as! CFDictionary)! }
func overviewUp(_ l: [[String: Any]]) -> Bool {
    l.contains { ($0[kCGWindowOwnerName as String] as? String) == "WindowManager" && ($0[kCGWindowLayer as String] as! Int) >= 18
                 && ($0[kCGWindowLayer as String] as! Int) < 26 && rect($0).width > 1000 }
}
func panes(_ l: [[String: Any]], above a: Double) -> [CGRect] {
    l.filter { pf.contains($0[kCGWindowOwnerPID as String] as! Int32) && ($0[kCGWindowLayer as String] as! Int) == 26
               && ($0[kCGWindowAlpha as String] as? Double ?? 1) > a }.map(rect)
}
func escape() { for d in [true, false] { CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: d)!.post(tap: .cghidEventTap); usleep(20000) } }
// Show Desktop ends when another app comes forward (opening it again is unreliable: error -600/-1712).
func activateTextEdit() {
    let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
    // Another app first: bringing forward the app that's already active doesn't end it.
    p.arguments = ["-e", "tell application \"Finder\" to activate", "-e", "delay 0.2", "-e", "tell application \"TextEdit\" to activate"]; try! p.run()
}
func open() { let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/open"); p.arguments = ["-a", "Mission Control", "--args"] + mode; try! p.run() }

/// The window you're in, given the window server's candidates (front to back): the front one's
/// app's focused window per Accessibility (macOS's text-input bubble sits in a clear window over
/// the document), else the topmost.
func focusedAmong(_ c: [[String: Any]]) -> [String: Any]? {
    guard let top = c.first else { return nil }
    let pid = top[kCGWindowOwnerPID as String] as! Int32
    var w: CFTypeRef?, p: CFTypeRef?, s: CFTypeRef?
    let app = AXUIElementCreateApplication(pid)
    guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &w) == .success, let w,
          AXUIElementCopyAttributeValue(w as! AXUIElement, kAXPositionAttribute as CFString, &p) == .success,
          AXUIElementCopyAttributeValue(w as! AXUIElement, kAXSizeAttribute as CFString, &s) == .success else { return top }
    var pt = CGPoint.zero, sz = CGSize.zero
    AXValueGetValue(p as! AXValue, .cgPoint, &pt); AXValueGetValue(s as! AXValue, .cgSize, &sz)
    let f = CGRect(origin: pt, size: sz)
    return c.first { ($0[kCGWindowOwnerPID as String] as! Int32) == pid && {
        let b = $0[kCGWindowBounds as String] as! [String: Double]
        return abs(b["X"]! - f.minX) < 2 && abs(b["Y"]! - f.minY) < 2 && abs(b["Width"]! - f.width) < 2 && abs(b["Height"]! - f.height) < 2
    }($0) } ?? top
}

let t0 = Date()
func ms() -> Int { Int(Date().timeIntervalSince(t0) * 1000) }
open()
var lastState = ""
var shown = -1, aside = -1, stayed = 1, closedAt = -1, back = -1
while ms() < 6000 {
    let l = list(), up = overviewUp(l), t = ms()
    if ProcessInfo.processInfo.environment["DEBUG"] != nil {
        let state = "up \(up) panes>0.1: \(panes(l, above: 0.1).count) >0.9: \(panes(l, above: 0.9).count)"
        if state != lastState { FileHandle.standardError.write("  \(t) ms: \(state)\n".data(using: .utf8)!); lastState = state }
    }
    if up, shown < 0 { shown = t }
    if shown >= 0, closedAt < 0 {
        if panes(l, above: 0.1).isEmpty { if aside < 0 { aside = t } } else if aside >= 0 { stayed = 0 }
        if t - shown >= 1500 { if mode == ["1"] { activateTextEdit() } else { escape() }; closedAt = -2 }
    }
    if closedAt == -2, !up { closedAt = t }
    if closedAt >= 0, back < 0, !panes(l, above: 0.9).isEmpty { back = t - closedAt }
    if back >= 0 { break }
    usleep(5000)
}
// Then: the front window's centre lit and a far point black, within 1.5 s (Show Desktop's
// windows slide back after it ends). right_ms: how long after the black was back.
func focusedRight() -> (Bool, [String: Any]?, [CGRect]) {
    let l = list()
    let front = focusedAmong(l.filter { !pf.contains($0[kCGWindowOwnerPID as String] as! Int32) && ($0[kCGWindowLayer as String] as! Int) == 0 && rect($0).height > 100 })
    let black = panes(l, above: 0.5)
    var ok = black.contains { $0.contains(far) }
    if let f = front.map(rect), black.contains(where: { $0.contains(CGPoint(x: f.midX, y: f.midY)) }) { ok = false }
    return (ok, front, black)
}
// Show Desktop is ended by bringing Finder forward, then TextEdit (osascript: 0.2 s, sometimes
// up to ~1 s, later). Until TextEdit is in front, Finder is, with no window: nothing of
// TextEdit's is meant to be lit. So "right" is timed from when TextEdit is in front (the run
// loop turns, so this process hears of the switch).
func textEditInFront() -> Bool { NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.TextEdit" }
let tWait = ms()
while !textEditInFront(), ms() - tWait < 3000 { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
let tBack = max(ms(), 0)
var (good, front, black) = focusedRight()
var lastWhy = ""
while !good, ms() - tBack < 1500 {
    if ProcessInfo.processInfo.environment["DEBUG"] != nil {
        let farBlack = black.contains { $0.contains(far) }
        let why = "far point \(farBlack ? "black" : "LIT"), front \(front.map { rect($0) } ?? .null), panes \(black.filter { $0.width > 20 }.map { "\(Int($0.minX)),\(Int($0.minY)) \(Int($0.width))x\(Int($0.height))" })"
        if why != lastWhy { FileHandle.standardError.write("  \(ms() - tBack) ms after back: \(why)\n".data(using: .utf8)!); lastWhy = why }
    }
    RunLoop.current.run(until: Date().addingTimeInterval(0.01)); (good, front, black) = focusedRight()
}
let ok = good ? 1 : 0
let rightMs = good ? ms() - tBack : -1
if ProcessInfo.processInfo.environment["DEBUG"] != nil {
    let owner = front?[kCGWindowOwnerName as String] as? String ?? "none"
    FileHandle.standardError.write("  end (\(rightMs) ms): front \(owner) \(front.map { rect($0) } ?? .null), panes \(black.map { "\(Int($0.minX)),\(Int($0.minY)) \(Int($0.width))x\(Int($0.height))" })\n".data(using: .utf8)!)
}
print(shown, aside < 0 ? -1 : aside - shown, stayed, back, ok, rightMs)
