import XCTest
@testable import PixelFocusCore

/// Randomized invariants (fixed seed, so failures reproduce) for the parts where a mistake shows
/// up as a visible glitch: black over something that should be lit, or a lit gap that shouldn't.
final class PropertyTests: XCTestCase {
    /// Deterministic xorshift generator.
    /// `PF_SEED=<n> swift test --filter PropertyTests` explores other inputs (scripts/soak.sh).
    static let seedOffset = UInt64(ProcessInfo.processInfo.environment["PF_SEED"] ?? "") ?? 0

    struct RNG: RandomNumberGenerator {
        var state: UInt64
        init(state: UInt64) { self.state = (state ^ (PropertyTests.seedOffset &* 0x9E3779B97F4A7C15)) | 1 }
        mutating func next() -> UInt64 { state ^= state << 13; state ^= state >> 7; state ^= state << 17; return state }
    }

    private func randomRect(_ g: inout RNG, in bounds: CGRect) -> CGRect {
        let x = CGFloat.random(in: bounds.minX - 200...bounds.maxX, using: &g)
        let y = CGFloat.random(in: bounds.minY - 200...bounds.maxY, using: &g)
        return CGRect(x: x, y: y, width: .random(in: 1...900, using: &g), height: .random(in: 1...700, using: &g))
    }

    /// Black panes never cover a lit area, never overlap each other, and cover every other point.
    func testMaskCoversExactlyTheComplementOfTheHoles() {
        var g = RNG(state: 0x9E3779B97F4A7C15)
        let screens = [ScreenInfo(frame: CGRect(x: 0, y: 0, width: 1728, height: 1117), menuBarHeight: 33),
                       ScreenInfo(frame: CGRect(x: 1728, y: -200, width: 1920, height: 1080), menuBarHeight: 0)]
        let all = screens.map(\.frame).reduce(CGRect.null) { $0.union($1) }
        for round in 0..<400 {
            let holes = (0..<Int.random(in: 0...5, using: &g)).map { _ in randomRect(&g, in: all) }
            let keepMenuBar = Bool.random(using: &g)
            let panes = MaskLayout.rects(screens: screens, holes: holes, keepMenuBar: keepMenuBar)
            for (i, a) in panes.enumerated() {
                for b in panes[(i + 1)...] {
                    XCTAssertTrue(a.intersection(b).isEmpty || a.intersection(b).width * a.intersection(b).height < 0.01,
                                  "round \(round): panes overlap")
                }
            }
            for _ in 0..<200 {
                let s = screens.randomElement(using: &g)!
                let p = CGPoint(x: .random(in: s.frame.minX..<s.frame.maxX, using: &g),
                                y: .random(in: s.frame.minY..<s.frame.maxY, using: &g))
                let inMenuBar = keepMenuBar && p.y >= s.frame.maxY - s.menuBarHeight
                let lit = holes.contains { $0.integral.contains(p) }
                let black = panes.contains { $0.contains(p) }
                if inMenuBar || lit {
                    XCTAssertFalse(black, "round \(round): \(p) should be visible")
                } else {
                    XCTAssertTrue(black, "round \(round): \(p) should be black")
                }
            }
        }
    }

    /// Corner patches never black out any part of a lit area other than the corner they round.
    func testCornerPatchesStayOutsideOtherHoles() {
        var g = RNG(state: 0xD1B54A32D192ED03)
        let screen = ScreenInfo(frame: CGRect(x: 0, y: 0, width: 1728, height: 1117), menuBarHeight: 33)
        for _ in 0..<400 {
            let holes = (0..<Int.random(in: 1...4, using: &g)).map { _ in
                Hole(rect: randomRect(&g, in: screen.frame), isWindow: Bool.random(using: &g))
            }
            let patches = MaskLayout.cornerPatches(screens: [screen], holes: holes, radius: 16, keepMenuBar: true)
            for p in patches {
                let centre = CGPoint(x: p.rect.midX, y: p.rect.midY)
                let inside = holes.filter { $0.rect.integral.contains(centre) }
                XCTAssertLessThanOrEqual(inside.count, 1, "a corner patch sits inside two lit areas")
            }
        }
    }

    /// The resolver never crashes and never yields a non-finite area, whatever the windows.
    func testResolverWithRandomWindows() {
        var g = RNG(state: 0xA5A5A5A5DEADBEEF)
        let bounds = CGRect(x: 0, y: 0, width: 1728, height: 1117)
        let modes: [FocusMode] = [.follow, .pin(3), .video(window: 3, rect: nil),
                                  .video(window: 3, rect: CGRect(x: 0.2, y: 0.2, width: 0.5, height: 0.5)),
                                  .crop(anchor: 3, rect: CGRect(x: 0.1, y: 0.1, width: 0.3, height: 0.3)),
                                  .multi([.window(3), .window(4), .crop(anchor: nil, rect: bounds.insetBy(dx: 500, dy: 400))])]
        for _ in 0..<2000 {
            let src = FakeSource()
            src.windows = (0..<Int.random(in: 0...6, using: &g)).map {
                WindowInfo(id: UInt32($0 + 1), pid: Int32.random(in: 1...4, using: &g), frame: randomRect(&g, in: bounds))
            }
            src.pip = Bool.random(using: &g) ? [WindowInfo(id: 99, pid: 4, frame: randomRect(&g, in: bounds))] : []
            src.frontmostPID = Int32.random(in: 1...4, using: &g)
            let mode = modes.randomElement(using: &g)!
            let r = HoleResolver(selfPID: 1, padding: .random(in: 0...40, using: &g))
                .resolve(mode: mode, source: src, previous: Bool.random(using: &g) ? bounds : nil)
            XCTAssertTrue(r.holes.allSatisfy { $0.rect.minX.isFinite && $0.rect.width.isFinite && $0.rect.height >= 0 })
            XCTAssertLessThanOrEqual(r.pictureInPictureCount, r.holes.count)
            if let pip = src.pip.first, let hole = r.hole {
                // A mode window can match the PiP rect only by chance; the random sizes make that ~impossible.
                XCTAssertNotEqual(hole, pip.frame, "PiP never becomes the mode's own area")
            }
        }
    }

    /// PiP recognition never traps on degenerate frames.
    func testPiPClassifierWithDegenerateFrames() {
        let values: [CGFloat] = [0, -1, .nan, .infinity, -.infinity, 1e300, 120, 480]
        for w in values { for h in values { for layer in [-1, 0, 3, 23, 24, Int.max] {
            _ = PictureInPicture.isPiP(layer: layer, bundleID: "com.google.Chrome", title: nil,
                                       frame: CGRect(x: 0, y: 0, width: w, height: h), alpha: .nan)
        }}}
    }

    func testBuiltInOnlyLeavesExternalDisplaysAlone() {
        let laptop = ScreenInfo(frame: CGRect(x: 0, y: 0, width: 1728, height: 1117), menuBarHeight: 33, isBuiltIn: true)
        let monitor = ScreenInfo(frame: CGRect(x: 1728, y: 0, width: 2560, height: 1440), menuBarHeight: 0)
        XCTAssertEqual(ScreenInfo.toCover([laptop, monitor], builtInOnly: false).count, 2)
        XCTAssertEqual(ScreenInfo.toCover([laptop, monitor], builtInOnly: true), [laptop])
        XCTAssertEqual(ScreenInfo.toCover([monitor], builtInOnly: true), [], "lid closed: nothing to black out")
        let panes = MaskLayout.rects(screens: ScreenInfo.toCover([laptop, monitor], builtInOnly: true),
                                     holes: [CGRect(x: 100, y: 100, width: 400, height: 300)], keepMenuBar: false)
        XCTAssertFalse(panes.contains { $0.intersects(monitor.frame.insetBy(dx: 1, dy: 1)) })
    }
}
