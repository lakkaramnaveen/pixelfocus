// display-check <x> <y> <w> <h> [cover]: samples a grid (every 30 pt) across every display and
// judges each point against the expected lit window (window-server coordinates, top-left origin).
//   inside the window (inset 14 pt, clear of corner rounding)    → must be lit
//   outside it (by more than 14 pt), on a display being covered → must be black
// Skipped: each display's top 40 pt (menu bar, possibly kept) and bottom 8 pt (the Dock's reveal
// strip), and anything under another app's floating window (pop-ups, picture in picture: lit on
// purpose). cover: "all" (default), "builtin" (only the built-in display is blacked out; the
// others must be untouched, no PixelFocus pane at all) or "except:<n>[,<n>…]" (those displays,
// numbered from 1 in NSScreen order as `pixelfocus displays` lists them, untouched).
// Prints one line per display: "<name> <w>x<h>@<scale>: <wrong> wrong of <n> [first: x,y why]",
// then "TOTAL <wrong>". Exit status 0 when nothing is wrong.
import AppKit

let a = CommandLine.arguments
guard a.count >= 5, let x = Double(a[1]), let y = Double(a[2]), let w = Double(a[3]), let h = Double(a[4]) else {
    print("usage: display-check x y w h [all|builtin|except:n]"); exit(2)
}
let lit = CGRect(x: x, y: y, width: w, height: h)
let cover = a.count > 5 ? a[5] : "all"
let primaryHeight = NSScreen.screens[0].frame.height

func rect(_ d: [String: Any]) -> CGRect { CGRect(dictionaryRepresentation: d[kCGWindowBounds as String] as! CFDictionary) ?? .zero }
let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
let mine = { (d: [String: Any]) in (d[kCGWindowOwnerName as String] as? String) == "PixelFocus" }
let layer = { (d: [String: Any]) in d[kCGWindowLayer as String] as? Int ?? 0 }
// Black panes (corner patches, ≤ 40 pt, only exist next to lit corners: skipped by the margin).
let panes = list.filter { mine($0) && layer($0) == 26 && ($0[kCGWindowAlpha as String] as? Double ?? 1) > 0.5 }.map(rect)
    .filter { $0.width > 40 || $0.height > 40 }
let floating = list.filter { !mine($0) && (1...25).contains(layer($0)) && rect($0).width < 1500 }.map(rect)

var total = 0
let except = cover.hasPrefix("except:") ? Set(cover.dropFirst(7).split(separator: ",").compactMap { Int($0) }) : []
for (index, s) in NSScreen.screens.enumerated() {
    let f = s.frame
    let cg = CGRect(x: f.minX, y: primaryHeight - f.maxY, width: f.width, height: f.height)
    let builtIn = CGDisplayIsBuiltin((s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0) != 0
    let covered = cover == "builtin" ? builtIn : !except.contains(index + 1)
    var n = 0, wrong = 0, first = ""
    for py in stride(from: cg.minY + 40, to: cg.maxY - 8, by: 30) {
        for px in stride(from: cg.minX + 4, to: cg.maxX - 4, by: 30) {
            let p = CGPoint(x: px, y: py)
            if floating.contains(where: { $0.insetBy(dx: -14, dy: -14).contains(p) }) { continue }
            let black = panes.contains { $0.contains(p) }
            var why: String?
            if lit.insetBy(dx: 14, dy: 14).contains(p) {
                if black { why = "black inside the window" }
            } else if !lit.insetBy(dx: -14, dy: -14).contains(p) {
                if covered && !black { why = "lit outside the window" }
                if !covered && black { why = "black on a display that isn't covered" }
            } else { continue }
            n += 1
            if let why { wrong += 1; if first.isEmpty { first = " [first: \(Int(px)),\(Int(py)) \(why)]" } }
        }
    }
    total += wrong
    print("\(s.localizedName) \(Int(f.width))x\(Int(f.height))@\(Int(s.backingScaleFactor))x: \(wrong) wrong of \(n)\(first)")
}
print("TOTAL \(total)")
exit(total == 0 ? 0 : 1)
