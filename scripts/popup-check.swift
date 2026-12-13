import AppKit
// popup-check <seconds> <owner>...: every 20 ms, windows of those owners (window-server owner
// names) above layer 0, and whether 9 points across each (inset 10 pt, clear of the corner
// rounding) are under a PixelFocus pane. Corner-rounding panes (≤ 40 pt) don't count as black.
// Prints "<ms until first seen> <ms until fully lit after that> <ms partly black once lit>".
// LAYER0=1: windows at layer 0 count too (sheets, panels of the front app). KEY="<code> <mods>"
// (mods: c ⌘, s ⇧, o ⌥, t ⌃): only windows that weren't there are judged, then the key is pressed.
let args = CommandLine.arguments
let secs = Double(args[1])!
let owners = Set(args.dropFirst(2))
let env = ProcessInfo.processInfo.environment
let minLayer = env["LAYER0"] == nil ? 1 : 0
var before: Set<UInt32> = []
func ids() -> Set<UInt32> {
    Set((CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? [])
        .filter { owners.contains($0[kCGWindowOwnerName as String] as? String ?? "") }.compactMap { $0[kCGWindowNumber as String] as? UInt32 })
}
if let k = env["KEY"]?.split(separator: " "), let code = UInt16(k[0]) {
    before = ids()
    var f: CGEventFlags = []
    for ch in k.count > 1 ? k[1] : "" {
        switch ch { case "c": f.insert(.maskCommand); case "s": f.insert(.maskShift); case "o": f.insert(.maskAlternate); case "t": f.insert(.maskControl); default: break }
    }
    for down in [true, false] { let e = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)!; e.flags = f; e.post(tap: .cghidEventTap); usleep(20_000) }
}
let t0 = Date(); var seen = -1, lit = -1, black = 0
func ms() -> Int { Int(Date().timeIntervalSince(t0) * 1000) }
while Date().timeIntervalSince(t0) < secs {
    let ws = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
    let rect = { (w: [String: Any]) in CGRect(dictionaryRepresentation: w[kCGWindowBounds as String] as! CFDictionary)! }
    let panes = ws.filter { ($0[kCGWindowOwnerName as String] as? String) == "PixelFocus" }.map(rect).filter { $0.width > 40 && $0.height > 40 }
    let targets = ws.filter { owners.contains($0[kCGWindowOwnerName as String] as? String ?? "") && ($0[kCGWindowLayer as String] as? Int ?? 0) >= minLayer
                                && ($0[kCGWindowAlpha as String] as? Double ?? 1) >= 0.05
                                && !before.contains($0[kCGWindowNumber as String] as? UInt32 ?? 0) }
        .map(rect).filter { $0.width > 60 && $0.height > 40 }
    if !targets.isEmpty {
        if seen < 0 { seen = ms() }
        let covered = targets.contains { t in
            let r = t.insetBy(dx: 10, dy: 10)
            return [0.0, 0.5, 1.0].contains { fx in [0.0, 0.5, 1.0].contains { fy in
                panes.contains { $0.contains(CGPoint(x: r.minX + r.width * fx, y: r.minY + r.height * fy)) } } }
        }
        if covered, env["DEBUG"]?.isEmpty == false, black == 0, lit < 0, seen == ms() || ms() - seen < 25 {
            let d = targets.map { "\(Int($0.minX)),\(Int($0.minY)) \(Int($0.width))x\(Int($0.height))" }.joined(separator: " ")
            let by = panes.filter { p in targets.contains { p.intersects($0.insetBy(dx: 10, dy: 10)) } }.map { "\(Int($0.minX)),\(Int($0.minY)) \(Int($0.width))x\(Int($0.height))" }.joined(separator: " ")
            FileHandle.standardError.write("windows: \(d) | panes over them: \(by)\n".data(using: .utf8)!)
        }
        if !covered, lit < 0 { lit = ms() }
        if covered, lit >= 0 { black += 20 }
    }
    usleep(20_000)
}
print(seen, lit < 0 ? -1 : lit - seen, black)
