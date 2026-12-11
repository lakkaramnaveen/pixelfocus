// Used by scripts/notifications.sh. Posts a notification and watches, every 20 ms, where
// Notification Center's banner is (Accessibility) and what PixelFocus's black covers.
// Optional third argument: "burst" posts 3 at once (stacked banners); "flood" posts 20; "hover" puts
// the pointer on the banner for 0.8 s once it shows (it expands, and stays up while hovered), then back.
// Banners are closed (their Close action, as its close button) 0.25 s after showing, not left to
// leave on their own (~5 s each): the measurements are done by then, and the departure is timed alike.
// Prints one line: banner_ms lit_ms leak_ms dark_again_ms held partly_ms  (-1 = never)
//   banner_ms     when the banner element appeared (after posting)
//   lit_ms        when the banner's centre was first not covered by the black
//   leak_ms       total time a point far from the banner and the front window was NOT black
//   dark_again_ms after the banner left, when its spot was black again
//   partly_ms     total time, once lit, that any part of the banner was black (9 points across
//                 it, 6 pt in from its edges): a banner half covered as it slides in or grows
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
func banners() -> [AXUIElement] {
    let app = AXUIElementCreateApplication(nc)
    AXUIElementSetMessagingTimeout(app, 0.2)   // Notification Center may be frozen on purpose
    var found: [AXUIElement] = []
    func walk(_ e: AXUIElement, _ d: Int) {
        if (attr(e, kAXSubroleAttribute) as? String) == "AXNotificationCenterBanner" { found.append(e); return }
        guard d < 6 else { return }
        for c in attr(e, kAXChildrenAttribute) as? [AXUIElement] ?? [] { walk(c, d + 1) }
    }
    for w in attr(app, kAXWindowsAttribute) as? [AXUIElement] ?? [] { walk(w, 0) }
    return found
}
func banner() -> CGRect? { banners().first.map(frame) }
/// Closes every banner up (its "Close" action); a stack shows the next, so it's repeated.
func closeBanners() {
    for b in banners() {
        var names: CFArray?
        AXUIElementCopyActionNames(b, &names)
        if let close = (names as? [String])?.first(where: { $0.hasPrefix("Name:Close") }) { AXUIElementPerformAction(b, close as CFString) }
    }
}
/// Whether `p` is under PixelFocus's black. A corner-rounding pane (a small square at a lit area's
/// corner) is black only outside its quarter circle, centred on its corner nearest `around`'s centre.
func covered(_ p: CGPoint, in list: [[String: Any]]? = nil, around: CGRect? = nil) -> Bool {
    let list = list ?? (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as! [[String: Any]])
    return list.contains { w in
        guard pf.contains(w[kCGWindowOwnerPID as String] as! Int32), (w[kCGWindowAlpha as String] as? Double ?? 1) > 0.5 else { return false }
        let b = w[kCGWindowBounds as String] as! [String: Double]
        let r = CGRect(x: b["X"]!, y: b["Y"]!, width: b["Width"]!, height: b["Height"]!)
        guard r.contains(p) else { return false }
        guard r.width <= 40, r.height <= 40, abs(r.width - r.height) < 1 else { return true }
        let c = around.map { CGPoint(x: $0.midX, y: $0.midY) } ?? p
        let corners = [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.minX, y: r.maxY), CGPoint(x: r.maxX, y: r.maxY)]
        let o = corners.min { hypot($0.x - c.x, $0.y - c.y) < hypot($1.x - c.x, $1.y - c.y) }!
        return hypot(p.x - o.x, p.y - o.y) > r.width
    }
}
let screenCG: CGRect = { let f = NSScreen.screens[0].frame; return CGRect(x: 0, y: 0, width: f.width, height: f.height) }()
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
var last = CGRect.null, lastT = 0, lastClose = -1000, partly = 0, worstPartly = ""
/// Any of 9 points across the banner (6 pt in) under the black.
func partlyCovered(_ b: CGRect) -> String? {
    let r = b.insetBy(dx: 6, dy: 6)
    guard r.width > 0, r.height > 0 else { return nil }
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as! [[String: Any]]
    for fx in [0.0, 0.5, 1.0] { for fy in [0.0, 0.5, 1.0] {
        let p = CGPoint(x: r.minX + r.width * fx, y: r.minY + r.height * fy)
        if covered(p, in: list, around: b) { return "banner \(Int(b.minX)),\(Int(b.minY)) \(Int(b.width))x\(Int(b.height)): black at \(Int(p.x)),\(Int(p.y))" }
    } }
    return nil
}
while ms() < 15000 {
    let t = ms()
    let b = banner()
    if let b { last = b; if bannerAt < 0 { bannerAt = t } }
    // Judged on the part on screen: it slides in from past the edge (its centre off screen at first).
    let seen = b.map { $0.intersection(screenCG) }.flatMap { $0.isNull || $0.width < 20 ? nil : $0 }
    if let v = seen, litAt < 0, !covered(CGPoint(x: v.midX, y: v.midY)) { litAt = t }
    if variant == "hover", let b {
        if hoverUntil < 0 { hoverUntil = t + 800; pointer(CGPoint(x: b.midX, y: b.midY)) }
        // Hovered (expanded): its current spot must stay lit, after the first 200 ms to follow.
        if t < hoverUntil, t > bannerAt + 200, covered(CGPoint(x: b.midX, y: b.midY)) { stillLit = false }
        if hoverUntil > 0, t >= hoverUntil { pointer(home); hoverUntil = Int.max }
    }
    if !covered(dark) { leak += t - lastT }
    // Once lit, all of it must stay lit (the hover case checks while hovered on its own).
    if let v = seen, litAt >= 0, t > litAt, let why = partlyCovered(v) {
        partly += t - lastT
        if worstPartly.isEmpty { worstPartly = "at \(t) ms: \(why)" }
    }
    // Measured: close it (and the rest of a burst). Not while hovered; again every 0.5 s, as a
    // stack shows its next banner, and a frozen Notification Center can't act on it yet.
    if ProcessInfo.processInfo.environment["NOCLOSE"] == nil,   // NOCLOSE=1: let banners leave on their own
       b != nil, bannerAt >= 0, t - bannerAt >= 250, hoverUntil == -1 || hoverUntil == Int.max, t - lastClose >= 500 {
        closeBanners(); lastClose = t
    }
    if b == nil, bannerAt >= 0, goneAt < 0 { goneAt = t }
    if goneAt >= 0, darkAgain < 0, !last.isNull, covered(CGPoint(x: last.midX, y: last.midY)) { darkAgain = t - goneAt }
    if darkAgain >= 0 { break }
    lastT = t
    usleep(20000)
}
if hoverUntil > 0, hoverUntil != Int.max { pointer(home) }
print(bannerAt, litAt, leak, darkAgain, stillLit ? 1 : 0, partly)
if !worstPartly.isEmpty { FileHandle.standardError.write("    first partly black \(worstPartly)\n".data(using: .utf8)!) }
