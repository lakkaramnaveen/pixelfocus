// Used by scripts/notifications.sh. Posts a notification and watches, every 20 ms, where
// Notification Center's banner is (Accessibility) and what PixelFocus's black covers.
// Optional third argument: "burst" posts 3 at once (stacked banners); "flood" posts 20; "hover" puts
// the pointer on the banner for 3 s once it shows (it expands, and stays up while hovered), then back.
// Prints one line: banner_ms lit_ms leak_ms dark_again_ms  (-1 = never)
//   banner_ms     when the banner element appeared (after posting)
//   lit_ms        when the banner's centre was first not covered by the black
//   leak_ms       total time a point far from the banner and the front window was NOT black
//   dark_again_ms after the banner left, when its spot was black again
import AppKit

let dark = CGPoint(x: Double(CommandLine.arguments[1])!, y: Double(CommandLine.arguments[2])!)   // CG coordinates
let pf = Set(NSRunningApplication.runningApplications(withBundleIdentifier: "com.pixelfocus.app").map(\.processIdentifier))
let nc = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.notificationcenterui").first!.processIdentifier

func attr(_ e: AXUIElement, _ a: String) -> CFTypeRef? { var v: CFTypeRef?; return AXUIElementCopyAttributeValue(e, a as CFString, &v) == .success ? v : nil }
func frame(_ e: AXUIElement) -> CGRect {
    var p = CGPoint.zero, s = CGSize.zero
    if let v = attr(e, kAXPositionAttribute) { AXValueGetValue(v as! AXValue, .cgPoint, &p) }
    if let v = attr(e, kAXSizeAttribute) { AXValueGetValue(v as! AXValue, .cgSize, &s) }
    return CGRect(origin: p, size: s)
}
func banner() -> CGRect? {
    let app = AXUIElementCreateApplication(nc)
    AXUIElementSetMessagingTimeout(app, 0.2)   // Notification Center may be frozen on purpose
    func walk(_ e: AXUIElement, _ d: Int) -> CGRect? {
        if (attr(e, kAXSubroleAttribute) as? String) == "AXNotificationCenterBanner" { return frame(e) }
        guard d < 6 else { return nil }
        for c in attr(e, kAXChildrenAttribute) as? [AXUIElement] ?? [] { if let r = walk(c, d + 1) { return r } }
        return nil
    }
    for w in attr(app, kAXWindowsAttribute) as? [AXUIElement] ?? [] { if let r = walk(w, 0) { return r } }
    return nil
}
func covered(_ p: CGPoint) -> Bool {
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as! [[String: Any]]
    return list.contains { w in
        guard pf.contains(w[kCGWindowOwnerPID as String] as! Int32), (w[kCGWindowAlpha as String] as? Double ?? 1) > 0.5 else { return false }
        let b = w[kCGWindowBounds as String] as! [String: Double]
        return CGRect(x: b["X"]!, y: b["Y"]!, width: b["Width"]!, height: b["Height"]!).contains(p)
    }
}
let variant = CommandLine.arguments.count > 3 ? CommandLine.arguments[3] : ""
let start = Date()
func ms() -> Int { Int(Date().timeIntervalSince(start) * 1000) }
for i in 1...(variant == "burst" ? 3 : variant == "flood" ? 20 : 1) {
    Process.launchedProcess(launchPath: "/usr/bin/osascript",
                            arguments: ["-e", "display notification \"Focus test \(i) \(Int.random(in: 1000...9999))\" with title \"PixelFocus test\""])
}
func pointer(_ p: CGPoint) {
    CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
}
let home = CGEvent(source: nil)!.location
var hoverUntil = -1
var stillLit = true
var bannerAt = -1, litAt = -1, leak = 0, goneAt = -1, darkAgain = -1
var last = CGRect.null, lastT = 0
while ms() < 15000 {
    let t = ms()
    let b = banner()
    if let b { last = b; if bannerAt < 0 { bannerAt = t } }
    if b != nil, litAt < 0, !covered(CGPoint(x: b!.midX, y: b!.midY)) { litAt = t }
    if variant == "hover", let b {
        if hoverUntil < 0 { hoverUntil = t + 3000; pointer(CGPoint(x: b.midX, y: b.midY)) }
        // Hovered (expanded): its current spot must stay lit, after the first 200 ms to follow.
        if t < hoverUntil, t > bannerAt + 200, covered(CGPoint(x: b.midX, y: b.midY)) { stillLit = false }
        if hoverUntil > 0, t >= hoverUntil { pointer(home); hoverUntil = Int.max }
    }
    if !covered(dark) { leak += t - lastT }
    if b == nil, bannerAt >= 0, goneAt < 0 { goneAt = t }
    if goneAt >= 0, darkAgain < 0, !last.isNull, covered(CGPoint(x: last.midX, y: last.midY)) { darkAgain = t - goneAt }
    if darkAgain >= 0 { break }
    lastT = t
    usleep(20000)
}
if hoverUntil > 0, hoverUntil != Int.max { pointer(home) }
print(bannerAt, litAt, leak, darkAgain, stillLit ? 1 : 0)
