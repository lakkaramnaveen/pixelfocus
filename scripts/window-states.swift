// Live check of what's black around a browser window as it changes size and goes full screen.
// Borrows your front Google Chrome window, drives it through Accessibility, reads
// PixelFocus's panes from the window server, then puts back its size and position, the focus
// state, the front app and the pointer. No window or tab is opened or closed.
//
//   make windows        (or: swift scripts/window-states.swift [path/to/PixelFocus.app])
//
// Needs: PixelFocus running, Chrome running, and Accessibility access for the terminal. Takes ~30 s and switches to a full-screen Space and back. Checks, for the menu bar
// setting in effect:
//   - small window:       window lit, menu bar black
//   - Zoom / Fill:        window lit, menu bar black (regression: it was lit, Dec 2026)
//   - full screen:        tabs/address-bar strip lit with the page (regression: it was black),
//                         band above it black, also with the pointer pushed to the top
import AppKit

// MARK: - Plumbing

let appPath = CommandLine.arguments.dropFirst().first ?? "/Applications/PixelFocus.app"
let cli = appPath + "/Contents/MacOS/PixelFocus"
var passed = 0, failed = 0

@discardableResult
func run(_ args: [String]) -> String {
    let p = Process(), out = Pipe()
    p.executableURL = URL(fileURLWithPath: args[0])
    p.arguments = Array(args.dropFirst())
    p.standardOutput = out
    p.standardError = out
    try? p.run()
    p.waitUntilExit()
    return String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
        .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
}
func pf(_ args: String...) -> String { run([cli] + args) }
@discardableResult
func osa(_ script: String) -> String { run(["/usr/bin/osascript", "-e", script]) }
func wait(_ s: Double) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }

func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
    if ok { print("  ✓ \(name)"); passed += 1 } else { print("  ✗ \(name) — \(detail())"); failed += 1 }
}

func movePointer(to p: CGPoint, deltaY: Int64 = 0) {
    let e = CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left)
    e?.setIntegerValueField(.mouseEventDeltaY, value: deltaY)
    e?.post(tap: .cghidEventTap)
}

// MARK: - Window server (CG coordinates: origin top-left of the main display)

struct Win { let id: Int; let owner: String; let layer: Int; let frame: CGRect }
func windows() -> [Win] {
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
    return list.compactMap { w in
        guard let b = w[kCGWindowBounds as String] as? NSDictionary, let r = CGRect(dictionaryRepresentation: b) else { return nil }
        return Win(id: w[kCGWindowNumber as String] as? Int ?? 0, owner: w[kCGWindowOwnerName as String] as? String ?? "",
                   layer: w[kCGWindowLayer as String] as? Int ?? 0, frame: r)
    }
}
/// PixelFocus's black panes (layer 26), without the small rounded-corner patches.
func panes() -> [CGRect] {
    windows().filter { $0.owner == "PixelFocus" && $0.layer == 26 && $0.frame.width > 20 && $0.frame.height > 20 }.map(\.frame)
}
/// No black pane reaches into `r` (4 pt of slack for rounding and padding).
func isLit(_ r: CGRect) -> Bool { !panes().contains { $0.intersects(r.insetBy(dx: 4, dy: 4)) } }
/// Black panes cover (almost) all of `r` (panes never overlap each other).
func isBlack(_ r: CGRect) -> Bool {
    let covered = panes().reduce(0.0) { sum, p in
        let i = p.intersection(r)
        return i.isNull ? sum : sum + i.width * i.height
    }
    return covered >= 0.98 * r.width * r.height
}

// MARK: - Setup

guard AXIsProcessTrusted() else {
    print("Allow Accessibility for this terminal (System Settings → Privacy & Security → Accessibility)."); exit(2)
}
let initial = pf("status")
guard initial.hasPrefix("on") || initial == "off" else { print("PixelFocus isn't running (\(appPath)): \(initial)"); exit(2) }
guard let chrome = NSRunningApplication.runningApplications(withBundleIdentifier: "com.google.Chrome").first else {
    print("  - skipped (needs Google Chrome running)"); exit(0)
}
guard let screen = NSScreen.screens.first else { exit(2) }
let menuBar = CGRect(x: 0, y: 0, width: screen.frame.width, height: screen.frame.maxY - screen.visibleFrame.maxY)
let keepsMenuBar = run(["/usr/bin/defaults", "read", "com.pixelfocus.app", "keepMenuBar"]) == "1"
let previousFront = NSWorkspace.shared.frontmostApplication
let pointer = CGEvent(source: nil)?.location ?? CGPoint(x: screen.frame.midX, y: screen.frame.midY)

// The test's own window, found by AppleScript id and, in the window server, by its frame.
/// Your Chrome windows (AppleScript id → bounds): all where they were at the end.
func chromeBounds() -> String { osa("tell application \"Google Chrome\" to get {id, bounds} of every window") }
let yourWindows = chromeBounds()
let small = CGRect(x: 300, y: 250, width: 800, height: 600)
// Borrows your front Chrome window (no window is opened or closed) and puts it back after.
let testID = osa("tell application \"Google Chrome\" to return id of window 1")
guard Int(testID) != nil else { print("  - skipped (needs a Chrome window): \(testID)"); exit(0) }
let chromeWin = "window id \(testID) of application \"Google Chrome\""
let testBounds = osa("tell application \"Google Chrome\" to get bounds of \(chromeWin)")
func makeSmall() {
    osa("tell application \"Google Chrome\" to set bounds of \(chromeWin) to {\(Int(small.minX)), \(Int(small.minY)), \(Int(small.maxX)), \(Int(small.maxY))}")
    osa("tell application \"Google Chrome\" to set index of \(chromeWin) to 1")
    chrome.activate()
    wait(1.5)
}
makeSmall()
guard let cgID = windows().first(where: { $0.owner == "Google Chrome" && $0.layer == 0 && $0.frame == small })?.id else {
    print("Couldn't find the test window on screen"); osa("tell application \"Google Chrome\" to set bounds of \(chromeWin) to {\(testBounds)}"); exit(2)
}
func testFrame() -> CGRect { windows().first { $0.id == cgID }?.frame ?? .null }

// The test window's Accessibility element, so menu commands and full screen act on it and not on
// whichever Chrome window happens to be main.
func axFrame(_ e: AXUIElement) -> CGRect {
    var pos = CGPoint.zero, size = CGSize.zero
    var v: CFTypeRef?
    if AXUIElementCopyAttributeValue(e, kAXPositionAttribute as CFString, &v) == .success { AXValueGetValue(v as! AXValue, .cgPoint, &pos) }
    if AXUIElementCopyAttributeValue(e, kAXSizeAttribute as CFString, &v) == .success { AXValueGetValue(v as! AXValue, .cgSize, &size) }
    return CGRect(origin: pos, size: size)
}
let axApp = AXUIElementCreateApplication(chrome.processIdentifier)
var axList: CFTypeRef?
AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &axList)
guard let axWin = (axList as? [AXUIElement])?.first(where: { axFrame($0) == small }) else {
    print("Couldn't reach the test window through Accessibility"); osa("tell application \"Google Chrome\" to set bounds of \(chromeWin) to {\(testBounds)}"); exit(2)
}
func raiseTestWindow() {
    AXUIElementSetAttributeValue(axWin, kAXMainAttribute as CFString, kCFBooleanTrue)
    AXUIElementPerformAction(axWin, kAXRaiseAction as CFString)
    chrome.activate()
    wait(0.5)
}
func isFullScreen() -> Bool {
    var v: CFTypeRef?
    return AXUIElementCopyAttributeValue(axWin, "AXFullScreen" as CFString, &v) == .success && (v as? Bool) == true
}
func setFullScreen(_ on: Bool) { AXUIElementSetAttributeValue(axWin, "AXFullScreen" as CFString, on as CFBoolean) }

func cleanUp() {
    if isFullScreen() { setFullScreen(false); wait(4) }
    osa("tell application \"Google Chrome\" to set bounds of \(chromeWin) to {\(testBounds)}")
    _ = pf(initial.hasPrefix("on") ? "on" : "off")
    previousFront?.activate()
    movePointer(to: pointer)
}

print("Window states (PixelFocus \(pf("--version")), menu bar \(Int(menuBar.height)) pt\(keepsMenuBar ? ", kept visible" : ""))")
func menuBarOK() -> Bool { keepsMenuBar ? isLit(menuBar) : isBlack(menuBar) }
let menuBarState = keepsMenuBar ? "lit" : "black"

// MARK: - Checks

_ = pf("on")
raiseTestWindow(); wait(1)
check("small window lit", isLit(testFrame()), "window \(testFrame()), panes \(panes())")
check("small window: menu bar \(menuBarState)", menuBarOK(), "panes \(panes())")

// Zoom: what double-clicking the title bar does. Fill: the window takes the whole visible area,
// as Window ▸ Fill does. Both act on the test window itself: the Window menu would act on
// whichever Chrome window is key.
let fill: () -> Void = {
    let v = screen.visibleFrame, top = Int(screen.frame.maxY - v.maxY)
    osa("tell application \"Google Chrome\" to set bounds of \(chromeWin) to {\(Int(v.minX)), \(top), \(Int(v.maxX)), \(top + Int(v.height))}")
}
let zoom: () -> Void = { osa("tell application \"Google Chrome\" to set zoomed of \(chromeWin) to true") }
for (item, action) in [("Zoom", zoom), ("Fill", fill)] {
    makeSmall()
    raiseTestWindow()
    action()
    wait(1.5)
    let w = testFrame()
    check("\(item): fills the screen under the menu bar", abs(w.minY - menuBar.maxY) < 2 && w.width >= screen.frame.width - 2, "window \(w)")
    check("\(item): window lit", isLit(w), "window \(w), panes \(panes())")
    check("\(item): menu bar \(menuBarState)", menuBarOK(), "panes \(panes())")
}

makeSmall()
raiseTestWindow()
setFullScreen(true); wait(4)
movePointer(to: CGPoint(x: screen.frame.midX, y: screen.frame.midY)); wait(1)
let page = testFrame()
let strips = windows().filter { w in
    w.owner == "Google Chrome" && w.layer == 0 && w.id != cgID && abs(w.frame.minX - page.minX) < 2
        && abs(w.frame.width - page.width) < 2 && w.frame.minY < page.minY && w.frame.maxY >= page.minY - 2
}.map(\.frame)
let band = CGRect(x: 0, y: 0, width: screen.frame.width, height: strips.map(\.minY).min() ?? page.minY)
check("full screen: page lit", isLit(page), "page \(page), panes \(panes())")
check("full screen: tabs and address bar lit", !strips.isEmpty && strips.allSatisfy(isLit), "strips \(strips), panes \(panes())")
check("full screen: band above the toolbar black", band.height < 1 || isBlack(band), "band \(band), panes \(panes())")
for y in stride(from: 120.0, through: 0, by: -6) { movePointer(to: CGPoint(x: screen.frame.midX, y: y), deltaY: -6); wait(0.02) }
for _ in 0..<40 { movePointer(to: CGPoint(x: screen.frame.midX, y: 0), deltaY: -4); wait(0.03) }
wait(1)
check("full screen, pointer at the top: band still black", band.height < 1 || isBlack(band), "panes \(panes())")
movePointer(to: CGPoint(x: screen.frame.midX, y: screen.frame.midY))

cleanUp()
wait(1)
check("your Chrome windows back where they were", chromeBounds() == yourWindows, "before \(yourWindows), after \(chromeBounds())")
print("Passed \(passed), failed \(failed)")
exit(failed == 0 ? 0 : 1)
