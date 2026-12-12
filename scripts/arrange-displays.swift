import AppKit
// arrange-displays mode <width> <height> <scale> <seconds>: the second display in that mode (points,
//   and 1 or 2 pixels a point), the same way; exits 2 if it has no such mode.
// arrange-displays mirror <seconds>: the second display mirrors the built-in one (as good as
//   unplugged: one display left), the same way.
// arrange-displays <left|above|right-low|below|right> <seconds>: moves the second display there with
// an app-only configuration (macOS undoes it when this process exits, so a test that dies can't
// leave your displays rearranged), holds it that long, then exits. For scripts/displays.sh.
let a = CommandLine.arguments
var ids = [CGDirectDisplayID](repeating: 0, count: 8); var n: UInt32 = 0
CGGetActiveDisplayList(8, &ids, &n)
let main = CGMainDisplayID()
guard let other = ids.prefix(Int(n)).first(where: { $0 != main }) else { print("one display"); exit(1) }
if a[1] == "mode", a.count > 5, let w = Int(a[2]), let h = Int(a[3]), let sc = Int(a[4]) {
    let opts = [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary
    let modes = CGDisplayCopyAllDisplayModes(other, opts) as? [CGDisplayMode] ?? []
    guard let m = modes.first(where: { $0.width == w && $0.height == h && $0.pixelWidth == w * sc && $0.isUsableForDesktopGUI() })
    else { print("no \(w)x\(h)@\(sc)x mode"); exit(2) }
    var cfg: CGDisplayConfigRef?
    CGBeginDisplayConfiguration(&cfg)
    CGConfigureDisplayWithDisplayMode(cfg, other, m, nil)
    let err = CGCompleteDisplayConfiguration(cfg, .forAppOnly)
    print("mode \(w)x\(h)@\(sc)x: err \(err.rawValue), other at \(CGDisplayBounds(other))"); fflush(stdout)
    Thread.sleep(forTimeInterval: Double(a[5]) ?? 5)
    exit(0)
}
if a[1] == "mirror" {
    var cfg: CGDisplayConfigRef?
    CGBeginDisplayConfiguration(&cfg)
    CGConfigureDisplayMirrorOfDisplay(cfg, other, main)
    let err = CGCompleteDisplayConfiguration(cfg, .forAppOnly)
    print("mirror: err \(err.rawValue)"); fflush(stdout)
    Thread.sleep(forTimeInterval: Double(a.count > 2 ? a[2] : "5") ?? 5)
    exit(0)
}
let mb = CGDisplayBounds(main), ob = CGDisplayBounds(other)
let origin: CGPoint
switch a[1] {
case "left": origin = CGPoint(x: -ob.width, y: 0)
case "above": origin = CGPoint(x: (mb.width - ob.width) / 2, y: -ob.height)
case "right-low": origin = CGPoint(x: mb.width, y: mb.height - 300)
case "below": origin = CGPoint(x: 0, y: mb.height)
default: origin = CGPoint(x: mb.width, y: 0)
}
var cfg: CGDisplayConfigRef?
CGBeginDisplayConfiguration(&cfg)
CGConfigureDisplayOrigin(cfg, other, Int32(origin.x), Int32(origin.y))
let err = CGCompleteDisplayConfiguration(cfg, .forAppOnly)
print("arranged \(a[1]): err \(err.rawValue), other at \(CGDisplayBounds(other))"); fflush(stdout)
Thread.sleep(forTimeInterval: Double(a.count > 2 ? a[2] : "5") ?? 5)
