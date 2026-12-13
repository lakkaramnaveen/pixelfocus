// Helper for scripts/edge-cases.sh (compiled once per run). Subcommands:
//   check                   lit area vs. the front app's front window: OK / COVERED / STALE / NOWIN / NOPANES
//   drag <x> <y> <seconds>  press at (x, y), drag in a half circle at 120 Hz, release, put the pointer back
//   dragline <x1> <y1> <x2> <y2>  a straight drag, then the pointer back (crop's picker)
//   click <x> <y> [count]   click (count 2: double-click), put the pointer back
//   activate <app>...       activate each app in turn; with STORM=<n>: n random switches 40 ms apart, ending on the first
//   cmdtab                  ⌘Tab with Command really held (reaches even a frozen app)
//   key <code> [flags]      press a key; flags: any of c (⌘) t (⌃) o (⌥) s (⇧) a (arrow key: the
//                           function and keypad flags, without which a shortcut like ⌃← is ignored)
//   panes                   PixelFocus's visible black panes, one line (to spot any change)
//   quickpanel <file>       a background app (never in front): once <file> exists, presses and
//                           releases ⌘ and ~0.1 s later shows a non-activating floating panel for
//                           2.5 s, like a launcher or emoji picker opened by a shortcut
//   blackspot               "x y" of a point that's black: under PixelFocus's mask, and under no
//                           floating window (a picture-in-picture video there is lit on purpose)
// Coordinates are the window server's (top-left origin).
import AppKit

let args = Array(CommandLine.arguments.dropFirst())
guard let cmd = args.first else { print("usage: edge-helper check|drag|click|activate|cmdtab"); exit(2) }

func post(_ t: CGEventType, _ p: CGPoint, clicks: Int = 1) {
    let e = CGEvent(mouseEventSource: nil, mouseType: t, mouseCursorPosition: p, mouseButton: .left)!
    e.setIntegerValueField(.mouseEventClickState, value: Int64(clicks))
    e.post(tap: .cghidEventTap)
}

func rect(_ w: [String: Any]) -> CGRect { CGRect(dictionaryRepresentation: w["kCGWindowBounds"] as! CFDictionary) ?? .zero }

switch cmd {
case "check":
    // Black over the window (beyond its rounded corners) is a failure; so is a lit edge 40 pt outside
    // it, unless something else that may be lit is there (another window of the app, a floating one).
    guard let front = NSWorkspace.shared.frontmostApplication else { print("NOWIN ?"); exit(0) }
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
    let layer = { (w: [String: Any]) in w["kCGWindowLayer"] as? Int ?? -1 }
    let panes = list.filter { ($0["kCGWindowOwnerName"] as? String) == "PixelFocus" && layer($0) == 26 }.map(rect)
    // The window you're in: Accessibility's focused window (not just the topmost: macOS's
    // text-input bubble sits in a clear window over the document), else the topmost.
    let candidates = list.filter { ($0["kCGWindowOwnerPID"] as? Int32) == front.processIdentifier && layer($0) == 0
                                   && rect($0).width > 100 && rect($0).height > 100 }
    var focusedFrame: CGRect?
    let axApp = AXUIElementCreateApplication(front.processIdentifier)
    var axWin: CFTypeRef?, axPos: CFTypeRef?, axSize: CFTypeRef?
    if AXUIElementCopyAttributeValue(axApp, kAXFocusedWindowAttribute as CFString, &axWin) == .success, let axWin,
       AXUIElementCopyAttributeValue(axWin as! AXUIElement, kAXPositionAttribute as CFString, &axPos) == .success,
       AXUIElementCopyAttributeValue(axWin as! AXUIElement, kAXSizeAttribute as CFString, &axSize) == .success {
        var p = CGPoint.zero, sz = CGSize.zero
        AXValueGetValue(axPos as! AXValue, .cgPoint, &p); AXValueGetValue(axSize as! AXValue, .cgSize, &sz)
        focusedFrame = CGRect(origin: p, size: sz)
    }
    let focusedWin = focusedFrame.flatMap { ff in candidates.first { abs(rect($0).minX - ff.minX) < 2 && abs(rect($0).minY - ff.minY) < 2
                                                                   && abs(rect($0).width - ff.width) < 2 && abs(rect($0).height - ff.height) < 2 } }
    // No answer (the app is frozen): the larger window under a smaller one partly over it (the
    // input bubble's), which in these tests is the document.
    let fallback = candidates.first.map { top in
        candidates.dropFirst().first { w in rect(w).width * rect(w).height > rect(top).width * rect(top).height
                                       && rect(w).intersects(rect(top)) && !rect(w).contains(rect(top)) } ?? top }
    guard let win = focusedWin ?? (focusedFrame == nil ? fallback : candidates.first) else {
        print("NOWIN \(front.localizedName ?? "?")"); exit(0)
    }
    let f = rect(win)
    let name = "\(front.localizedName ?? "?") \(Int(f.minX)),\(Int(f.minY)) \(Int(f.width))x\(Int(f.height))"
    if panes.isEmpty { print("NOPANES \(name)"); exit(0) }
    let inner = f.insetBy(dx: 26, dy: 26)
    if let o = panes.map({ $0.intersection(inner) }).filter({ !$0.isNull }).max(by: { $0.width * $0.height < $1.width * $1.height }),
       o.width * o.height > 4 {
        let own = candidates.map { w -> String in let r = rect(w); return "\(w["kCGWindowNumber"] ?? 0)@\(Int(r.minX)),\(Int(r.minY)) \(Int(r.width))x\(Int(r.height)) a\(w["kCGWindowAlpha"] ?? 1)" }
        print("COVERED \(name): black \(Int(o.width))x\(Int(o.height)) at \(Int(o.minX)),\(Int(o.minY)) [app's windows: \(own.joined(separator: "; "))]"); exit(0)
    }
    let primary = NSScreen.screens.first?.frame.height ?? 0
    let screens = NSScreen.screens.map { s in CGRect(x: s.frame.minX, y: primary - s.frame.maxY, width: s.frame.width, height: s.frame.height) }
    let mayBeLit = list.filter { (layer($0) == 0 && ($0["kCGWindowOwnerPID"] as? Int32) == front.processIdentifier && rect($0) != f)
                                 || (1...23).contains(layer($0)) }.map(rect)
    var stale: [String] = []
    for (edge, p) in [("left", CGPoint(x: f.minX - 40, y: f.midY)), ("right", CGPoint(x: f.maxX + 40, y: f.midY)),
                      ("top", CGPoint(x: f.midX, y: f.minY - 40)), ("bottom", CGPoint(x: f.midX, y: f.maxY + 40))] {
        guard screens.contains(where: { $0.contains(p) }), p.y > 60,
              !mayBeLit.contains(where: { $0.insetBy(dx: -30, dy: -30).contains(p) }) else { continue }
        if !panes.contains(where: { $0.contains(p) }) { stale.append(edge) }
    }
    print(stale.isEmpty ? "OK \(name)" : "STALE \(name): lit outside \(stale.joined(separator: ","))")

case "drag":
    guard args.count == 4, let x = Double(args[1]), let y = Double(args[2]), let secs = Double(args[3]) else { exit(2) }
    let home = CGEvent(source: nil)!.location
    let start = CGPoint(x: x, y: y)
    post(.mouseMoved, start); usleep(80_000)
    post(.leftMouseDown, start); usleep(80_000)
    let n = Int(secs * 120)
    for i in 0...n {
        let th = Double(i) / Double(max(n, 1)) * .pi
        post(.leftMouseDragged, CGPoint(x: x + 150 * sin(th), y: y + 100 * (1 - cos(th))))
        usleep(8333)
    }
    post(.leftMouseUp, CGPoint(x: x, y: y + 200)); usleep(80_000)
    post(.mouseMoved, home)

case "dragline":   // dragline x1 y1 x2 y2: a straight drag (window-server coordinates), ~0.4 s
    guard args.count == 5, let x1 = Double(args[1]), let y1 = Double(args[2]),
          let x2 = Double(args[3]), let y2 = Double(args[4]) else { exit(2) }
    let home = CGEvent(source: nil)!.location
    post(.mouseMoved, CGPoint(x: x1, y: y1)); usleep(120_000)
    post(.leftMouseDown, CGPoint(x: x1, y: y1)); usleep(80_000)
    for i in 1...48 {
        let t = Double(i) / 48
        post(.leftMouseDragged, CGPoint(x: x1 + (x2 - x1) * t, y: y1 + (y2 - y1) * t)); usleep(8333)
    }
    post(.leftMouseUp, CGPoint(x: x2, y: y2)); usleep(120_000)
    post(.mouseMoved, home)

case "click":
    guard args.count >= 3, let x = Double(args[1]), let y = Double(args[2]) else { exit(2) }
    let n = args.count > 3 ? Int(args[3]) ?? 1 : 1
    let home = CGEvent(source: nil)!.location
    let p = CGPoint(x: x, y: y)
    post(.mouseMoved, p); usleep(80_000)
    for c in 1...max(1, n) { post(.leftMouseDown, p, clicks: c); usleep(30_000); post(.leftMouseUp, p, clicks: c); usleep(60_000) }
    usleep(100_000); post(.mouseMoved, home)

case "activate":
    let apps = args.dropFirst().compactMap { n in NSWorkspace.shared.runningApplications.first { $0.localizedName == n } }
    guard !apps.isEmpty else { print("no such app"); exit(1) }
    if let n = ProcessInfo.processInfo.environment["STORM"].flatMap(Int.init) {
        for _ in 0..<n { apps.randomElement()!.activate(options: []); usleep(40_000) }
        apps[0].activate(options: [])
    } else {
        for a in apps { a.activate(options: []); usleep(300_000) }
    }

case "cmdtab":
    func key(_ k: CGKeyCode, _ down: Bool, _ flags: CGEventFlags) {
        let e = CGEvent(keyboardEventSource: nil, virtualKey: k, keyDown: down)!
        e.flags = flags; e.post(tap: .cghidEventTap)
    }
    key(55, true, .maskCommand); usleep(50_000)                                  // ⌘ down
    key(48, true, .maskCommand); usleep(30_000); key(48, false, .maskCommand)  // Tab
    usleep(50_000); key(55, false, []); usleep(50_000)                          // ⌘ up

case "key":
    guard args.count >= 2, let code = UInt16(args[1]) else { exit(2) }
    var f: CGEventFlags = []
    for ch in args.count > 2 ? args[2] : "" {
        switch ch {
        case "c": f.insert(.maskCommand); case "t": f.insert(.maskControl); case "o": f.insert(.maskAlternate)
        case "s": f.insert(.maskShift); case "a": f.formUnion([.maskSecondaryFn, .maskNumericPad]); default: break
        }
    }
    for down in [true, false] {
        let e = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)!
        e.flags = f; e.post(tap: .cghidEventTap); usleep(30_000)
    }

case "panes":
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
    print(list.filter { ($0["kCGWindowOwnerName"] as? String) == "PixelFocus" && ($0["kCGWindowLayer"] as? Int) == 26
                        && ($0["kCGWindowAlpha"] as? Double ?? 1) > 0.5 }
        .map { let r = rect($0); return "\(Int(r.minX)),\(Int(r.minY)),\(Int(r.width)),\(Int(r.height))" }.sorted().joined(separator: " "))

case "blackspot":
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
    let layer = { (w: [String: Any]) in w["kCGWindowLayer"] as? Int ?? -1 }
    let mine = { (w: [String: Any]) in (w["kCGWindowOwnerName"] as? String) == "PixelFocus" }
    let panes = list.filter { mine($0) && layer($0) == 26 && ($0["kCGWindowAlpha"] as? Double ?? 1) > 0.5 }.map(rect)
    // Anything that may be lit or take the click: floating windows below the mask, the front window.
    let lit = list.filter { !mine($0) && (1...25).contains(layer($0)) && rect($0).width < 1700 }.map(rect)
        + list.filter { !mine($0) && layer($0) == 0 }.prefix(1).map(rect)
    // From the bottom-right inwards, clear of the menu bar and the Dock's edge.
    let screen = NSScreen.screens.first?.frame ?? .zero
    for y in stride(from: screen.height - 150, to: 120, by: -40) {
        for x in stride(from: screen.width - 150, to: 100, by: -40) {
            let p = CGPoint(x: x, y: y)
            if panes.contains(where: { $0.insetBy(dx: 20, dy: 20).contains(p) }),
               !lit.contains(where: { $0.insetBy(dx: -30, dy: -30).contains(p) }) {
                print(Int(x), Int(y)); exit(0)
            }
        }
    }
    print("none"); exit(1)

case "quickpanel":
    let trigger = args[1]
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    func flag(_ down: Bool) {
        let e = CGEvent(keyboardEventSource: nil, virtualKey: 55, keyDown: down)!
        e.flags = down ? .maskCommand : []
        e.type = .flagsChanged
        e.post(tap: .cghidEventTap)
    }
    Timer.scheduledTimer(withTimeInterval: 0.02, repeats: true) { t in
        guard FileManager.default.fileExists(atPath: trigger) else { return }
        t.invalidate()
        flag(true); usleep(40_000); flag(false)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            let screen = NSScreen.screens[0].frame
            let panel = NSPanel(contentRect: NSRect(x: screen.maxX - 460, y: screen.maxY - 520, width: 360, height: 240),
                                styleMask: [.titled, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.level = .floating
            panel.title = "PixelFocus quick panel"
            panel.orderFrontRegardless()
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { exit(0) }
        }
    }
    app.run()

default:
    print("unknown subcommand \(cmd)"); exit(2)
}
