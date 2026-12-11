// Used by scripts/latency.sh. Performs one action and watches PixelFocus's black panes every ~4 ms.
//   latency-probe click <x> <y>     click there, pointer put back
//   latency-probe cmdbacktick       ⌘` (the front app's next window)
//   latency-probe hotkey            ⌃⌥⌘B, PixelFocus's default on/off shortcut
//   latency-probe activate <app>    bring an app to the front (like the Dock or ⌘Tab)
//   latency-probe run <cmd> <args…> run a command (e.g. the app's `toggle`)
// Prints: switched_ms first_ms settled_ms ok
//   switched_ms when the front window changed in the window server (-1: it never did; nothing to time)
//   first_ms    when the panes first changed (frame or opacity) after the action
//   settled_ms  the last change (the transition's end); measured over 1.2 s
//   ok          1 if, at the end, the front window's centre is lit
import AppKit

let args = Array(CommandLine.arguments.dropFirst())
let pf = Set(NSRunningApplication.runningApplications(withBundleIdentifier: "com.pixelfocus.app").map(\.processIdentifier))

func panes() -> [String] {
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
    return list.compactMap { w in
        guard pf.contains(w[kCGWindowOwnerPID as String] as! Int32) else { return nil }
        let b = w[kCGWindowBounds as String] as! [String: Double]
        let a = w[kCGWindowAlpha as String] as? Double ?? 1
        guard a > 0.01 else { return nil }
        return "\(Int(b["X"]!)),\(Int(b["Y"]!)),\(Int(b["Width"]!)),\(Int(b["Height"]!)),\(Int(a * 100)),\(w[kCGWindowLayer as String]!)"
    }.sorted()
}
func rects(_ p: [String]) -> [CGRect] {
    p.map { $0.split(separator: ",").map { Double($0)! } }.filter { $0[5] == 26 && $0[4] > 50 }.map { CGRect(x: $0[0], y: $0[1], width: $0[2], height: $0[3]) }
}
func post(_ t: CGEventType, _ p: CGPoint) {
    CGEvent(mouseEventSource: nil, mouseType: t, mouseCursorPosition: p, mouseButton: .left)!.post(tap: .cghidEventTap)
}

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

/// The frontmost normal window (the window server lists front to back; not ours). Read this way
/// because a tool without an event loop never sees NSWorkspace's front app change.
func frontWindow() -> (id: Int, rect: CGRect)? {
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
    guard let w = focusedAmong(list.filter { !pf.contains($0[kCGWindowOwnerPID as String] as! Int32)
                                              && ($0[kCGWindowLayer as String] as? Int) == 0
                                              && (($0[kCGWindowBounds as String] as? [String: Double])?["Height"] ?? 0) > 100 }) else { return nil }
    let b = w[kCGWindowBounds as String] as! [String: Double]
    return (w[kCGWindowNumber as String] as! Int, CGRect(x: b["X"]!, y: b["Y"]!, width: b["Width"]!, height: b["Height"]!))
}
let winBefore = frontWindow()?.id
let before = panes()
if ProcessInfo.processInfo.environment["DEBUG"] != nil {
    FileHandle.standardError.write("pf pids \(pf) panes \(before.count): \(before.prefix(4))\n".data(using: .utf8)!)
}
var start = Date()
switch args.first {
case "click":
    let p = CGPoint(x: Double(args[1])!, y: Double(args[2])!)
    let home = CGEvent(source: nil)!.location
    post(.mouseMoved, p); usleep(60_000)
    start = Date()
    post(.leftMouseDown, p); usleep(20_000); post(.leftMouseUp, p)
    DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { post(.mouseMoved, home) }
case "cmdbacktick":
    func key(_ k: CGKeyCode, _ down: Bool) {
        let e = CGEvent(keyboardEventSource: nil, virtualKey: k, keyDown: down)!; e.flags = .maskCommand; e.post(tap: .cghidEventTap)
    }
    start = Date()
    key(50, true); usleep(20_000); key(50, false)
case "hotkey":
    let e1 = CGEvent(keyboardEventSource: nil, virtualKey: 11, keyDown: true)!, e2 = CGEvent(keyboardEventSource: nil, virtualKey: 11, keyDown: false)!
    e1.flags = [.maskControl, .maskAlternate, .maskCommand]; e2.flags = e1.flags
    start = Date()
    e1.post(tap: .cghidEventTap); usleep(20_000); e2.post(tap: .cghidEventTap)
case "activate":
    // Through AppleScript: macOS ignores a background tool's own activate() calls. Timed from the
    // window change anyway, so its start-up time doesn't count.
    let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
    p.arguments = ["-e", "tell application \"\(args[1])\" to activate"]
    start = Date()
    try! p.run()
case "run":
    start = Date()
    let p = Process(); p.executableURL = URL(fileURLWithPath: args[1]); p.arguments = Array(args.dropFirst(2))
    p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
    try! p.run()
default: exit(2)
}
var last = before, first = -1, settled = -1, switched = -1
while Date().timeIntervalSince(start) < 1.2 {
    let p = panes()
    let t = Int(Date().timeIntervalSince(start) * 1000)
    if switched < 0, args.first == "run" || args.first == "hotkey" { switched = 0 }   // no window changes: timed from the action
    if switched < 0, let w = frontWindow()?.id, w != winBefore { switched = t }
    if p != last {
        if ProcessInfo.processInfo.environment["DEBUG"] != nil {
            let gone = Set(last).subtracting(p), new = Set(p).subtracting(last)
            FileHandle.standardError.write("  \(t) ms: -\(gone.sorted()) +\(new.sorted())\n".data(using: .utf8)!)
        }
        if first < 0 { first = t }; settled = t; last = p
    }
    usleep(4000)
}
// Correct at the end: the front app's front window's centre isn't black.
var ok = 1
if let w = frontWindow(), rects(last).contains(where: { $0.contains(CGPoint(x: w.rect.midX, y: w.rect.midY)) }) { ok = 0 }
print(switched, first, settled, ok)
