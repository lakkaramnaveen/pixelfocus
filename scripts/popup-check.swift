import AppKit
// popup-check <seconds> <owner>...: every 20 ms, windows of those owners (window-server owner
// names) above layer 0, and whether 9 points across each (inset 10 pt, clear of the corner
// rounding) are under a PixelFocus pane. Corner-rounding panes (≤ 40 pt) don't count as black.
// Prints "<ms until first seen> <ms until fully lit after that> <ms partly black once lit>".
let args = CommandLine.arguments
let secs = Double(args[1])!
let owners = Set(args.dropFirst(2))
let t0 = Date(); var seen = -1, lit = -1, black = 0
func ms() -> Int { Int(Date().timeIntervalSince(t0) * 1000) }
while Date().timeIntervalSince(t0) < secs {
    let ws = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
    let rect = { (w: [String: Any]) in CGRect(dictionaryRepresentation: w[kCGWindowBounds as String] as! CFDictionary)! }
    let panes = ws.filter { ($0[kCGWindowOwnerName as String] as? String) == "PixelFocus" }.map(rect).filter { $0.width > 40 && $0.height > 40 }
    let targets = ws.filter { owners.contains($0[kCGWindowOwnerName as String] as? String ?? "") && ($0[kCGWindowLayer as String] as? Int ?? 0) > 0 }
        .map(rect).filter { $0.width > 60 && $0.height > 40 }
    if !targets.isEmpty {
        if seen < 0 { seen = ms() }
        let covered = targets.contains { t in
            let r = t.insetBy(dx: 10, dy: 10)
            return [0.0, 0.5, 1.0].contains { fx in [0.0, 0.5, 1.0].contains { fy in
                panes.contains { $0.contains(CGPoint(x: r.minX + r.width * fx, y: r.minY + r.height * fy)) } } }
        }
        if !covered, lit < 0 { lit = ms() }
        if covered, lit >= 0 { black += 20 }
    }
    usleep(20_000)
}
print(seen, lit < 0 ? -1 : lit - seen, black)
