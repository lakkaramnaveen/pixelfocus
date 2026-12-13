// menubar-check <kept|covered>: each display's menu bar against PixelFocus's black panes.
//   kept    → no point of any menu bar black, and the black starts right under it (within 1 pt)
//   covered → every point of every menu bar black
// Prints one line per menu bar; exit status 0 when all are as expected. For scripts/displays.sh.
import CoreGraphics

let kept = CommandLine.arguments.dropFirst().first != "covered"
let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
func rect(_ d: [String: Any]) -> CGRect { CGRect(dictionaryRepresentation: d[kCGWindowBounds as String] as! CFDictionary) ?? .zero }
let panes = list.filter { ($0[kCGWindowOwnerName as String] as? String) == "PixelFocus" && ($0[kCGWindowLayer as String] as? Int) == 26 }.map(rect)
let bars = list.filter { ($0[kCGWindowName as String] as? String) == "Menubar" }.map(rect)
var bad = 0
for b in bars {
    let xs = Array(stride(from: b.minX + 20, to: b.maxX - 20, by: 50))
    let black = xs.filter { x in panes.contains { $0.contains(CGPoint(x: x, y: b.midY)) } }.count
    // Just under the bar: black where nothing else is lit (most of it, with a window elsewhere).
    let under = xs.filter { x in panes.contains { $0.contains(CGPoint(x: x, y: b.maxY + 1)) } }.count
    let ok = kept ? black == 0 && under * 2 > xs.count : black == xs.count
    if !ok { bad += 1 }
    print("menu bar \(Int(b.minX)),\(Int(b.minY)) \(Int(b.width))x\(Int(b.height)): \(black) of \(xs.count) black, \(under) black just under it\(ok ? "" : "  ✗")")
}
if bars.isEmpty { print("no menu bars found"); bad = 1 }
exit(bad == 0 ? 0 : 1)
