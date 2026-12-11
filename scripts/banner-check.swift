import AppKit
// Posts a banner (arguments: "-" = from Script Editor, or app names to post through), then every
// 20 ms for 6 s checks 9 points across each banner's part on screen against PixelFocus's panes.
// Prints "<ms partly black> <most banners at once>" (details on stderr), then closes them.
let nc = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.notificationcenterui").first!.processIdentifier
func attr(_ e: AXUIElement, _ a: String) -> CFTypeRef? { var v: CFTypeRef?; return AXUIElementCopyAttributeValue(e, a as CFString, &v) == .success ? v : nil }
func frame(_ e: AXUIElement) -> CGRect {
    var p = CGPoint.zero, s = CGSize.zero
    if let v = attr(e, kAXPositionAttribute) { AXValueGetValue(v as! AXValue, .cgPoint, &p) }
    if let v = attr(e, kAXSizeAttribute) { AXValueGetValue(v as! AXValue, .cgSize, &s) }
    return CGRect(origin: p, size: s)
}
func banners() -> [AXUIElement] {
    var out: [AXUIElement] = []
    func f(_ e: AXUIElement, _ d: Int) {
        if (attr(e, kAXSubroleAttribute) as? String) == "AXNotificationCenterBanner" { out.append(e); return }
        if d < 6 { for c in attr(e, kAXChildrenAttribute) as? [AXUIElement] ?? [] { f(c, d + 1) } }
    }
    for w in attr(AXUIElementCreateApplication(nc), kAXWindowsAttribute) as? [AXUIElement] ?? [] { f(w, 0) }
    return out
}
/// Whether pane `r` blacks out `p`. A corner-rounding pane (a small square at a lit area's corner)
/// is black only outside its quarter circle, centred on its corner nearest `around`'s centre.
func black(_ r: CGRect, _ p: CGPoint, around: CGRect) -> Bool {
    guard r.contains(p) else { return false }
    guard r.width <= 40, r.height <= 40, abs(r.width - r.height) < 1 else { return true }
    let corners = [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.minX, y: r.maxY), CGPoint(x: r.maxX, y: r.maxY)]
    let o = corners.min { hypot($0.x - around.midX, $0.y - around.midY) < hypot($1.x - around.midX, $1.y - around.midY) }!
    return hypot(p.x - o.x, p.y - o.y) > r.width
}
let screen = CGRect(origin: .zero, size: NSScreen.screens[0].frame.size)
let apps = CommandLine.arguments.dropFirst()
for (i, a) in apps.enumerated() {
    let s = a == "-" ? "display notification \"multi \(i)\" with title \"PixelFocus test\"" : "tell application \"\(a)\" to display notification \"multi \(i) from \(a)\" with title \"PixelFocus test\""
    Process.launchedProcess(launchPath: "/usr/bin/osascript", arguments: ["-e", s])
}
let t0 = Date(); var black = 0, maxCount = 0, firstNote = ""
while Date().timeIntervalSince(t0) < 6 {
    let ps = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as! [[String: Any]]).filter { ($0[kCGWindowOwnerName as String] as? String) == "PixelFocus" }.map { CGRect(dictionaryRepresentation: $0[kCGWindowBounds as String] as! CFDictionary)! }
    let bs = banners().map(frame).map { $0.intersection(screen) }.filter { !$0.isNull && $0.width >= 20 && $0.height >= 20 }
    maxCount = max(maxCount, bs.count)
    var hit = false
    for b in bs {
        let r = b.insetBy(dx: 6, dy: 6)
        for fx in [0.0, 0.5, 1.0] { for fy in [0.0, 0.5, 1.0] {
            let p = CGPoint(x: r.minX + r.width * fx, y: r.minY + r.height * fy)
            if ps.contains(where: { black($0, p, around: b) }) { hit = true; if firstNote.isEmpty { firstNote = "at \(Int(Date().timeIntervalSince(t0) * 1000)) ms: banner \(Int(b.minX)),\(Int(b.minY)) \(Int(b.width))x\(Int(b.height)) black at \(Int(p.x)),\(Int(p.y))" } }
        } }
    }
    if hit { black += 20 }
    usleep(20_000)
}
print(black, maxCount)
if !firstNote.isEmpty { FileHandle.standardError.write("first partly black \(firstNote)\n".data(using: .utf8)!) }
for b in banners() { var n: CFArray?; AXUIElementCopyActionNames(b, &n); for a in (n as? [String]) ?? [] where a.contains("Close") { AXUIElementPerformAction(b, a as CFString) } }
