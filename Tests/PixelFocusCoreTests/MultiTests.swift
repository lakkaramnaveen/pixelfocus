import XCTest
@testable import PixelFocusCore

final class MultiAreaTests: XCTestCase {
    let screen = ScreenInfo(frame: CGRect(x: 0, y: 0, width: 1000, height: 800), menuBarHeight: 0)

    func area(_ rs: [CGRect]) -> CGFloat { rs.reduce(0) { $0 + $1.width * $1.height } }

    func testTwoHolesTileWithoutOverlap() {
        let a = CGRect(x: 100, y: 100, width: 300, height: 200)
        let b = CGRect(x: 600, y: 400, width: 200, height: 300)
        let rects = MaskLayout.rects(screens: [screen], holes: [a, b], keepMenuBar: false)
        // Black area = screen − both holes, and no pane overlaps a hole or another pane.
        let screenArea: CGFloat = 1000 * 800, holesArea: CGFloat = 300 * 200 + 200 * 300
        XCTAssertEqual(area(rects), screenArea - holesArea)
        for r in rects { XCTAssertFalse(r.intersects(a)); XCTAssertFalse(r.intersects(b)) }
        for (i, r) in rects.enumerated() { for s in rects[(i + 1)...] { XCTAssertTrue(r.intersection(s).isEmpty) } }
    }

    func testOverlappingHoles() {
        let a = CGRect(x: 100, y: 100, width: 400, height: 400)
        let b = CGRect(x: 300, y: 300, width: 400, height: 400)
        let rects = MaskLayout.rects(screens: [screen], holes: [a, b], keepMenuBar: false)
        let union: CGFloat = 400 * 400 * 2 - 200 * 200
        let screenArea: CGFloat = 1000 * 800
        XCTAssertEqual(area(rects), screenArea - union)
    }

    func testSingleHoleMatchesOldBehavior() {
        let h = CGRect(x: 100, y: 100, width: 300, height: 200)
        XCTAssertEqual(MaskLayout.rects(screens: [screen], holes: [h], keepMenuBar: false),
                       MaskLayout.rects(screens: [screen], hole: h, keepMenuBar: false))
        XCTAssertEqual(MaskLayout.rects(screens: [screen], holes: [], keepMenuBar: false), [screen.frame])
    }

    func testCornerPatchesSkipOtherHoles() {
        // Window b overlaps a's bottom-right corner: that corner patch would black out part of b.
        let a = Hole(rect: CGRect(x: 100, y: 300, width: 400, height: 300), isWindow: true)
        let b = Hole(rect: CGRect(x: 480, y: 100, width: 300, height: 220), isWindow: false)
        let p = MaskLayout.cornerPatches(screens: [screen], holes: [a, b], radius: 16, keepMenuBar: false)
        XCTAssertEqual(p.count, 3)
        XCTAssertFalse(p.contains { $0.corner == .bottomRight })
    }

    func testResolverMulti() {
        let src = FakeSource()
        let w1 = WindowInfo(id: 1, pid: 10, frame: CGRect(x: 0, y: 0, width: 500, height: 400))
        let w2 = WindowInfo(id: 2, pid: 20, frame: CGRect(x: 520, y: 0, width: 400, height: 300))
        src.windows = [w1, w2]; src.frontmostPID = 10
        let r = HoleResolver(selfPID: 99)
        let crop = CGRect(x: 10, y: 10, width: 100, height: 50)   // relative to w2's top-left
        let mode = FocusMode.multi([.window(1), .crop(anchor: 2, rect: crop), .crop(anchor: nil, rect: CGRect(x: 0, y: 700, width: 50, height: 50))])
        let res = r.resolve(mode: mode, source: src, previous: nil)
        XCTAssertEqual(res.mode, mode)
        XCTAssertEqual(res.holes, [Hole(rect: w1.frame, isWindow: true),
                                   Hole(rect: Geometry.absolute(crop, in: w2.frame), isWindow: false),
                                   Hole(rect: CGRect(x: 0, y: 700, width: 50, height: 50), isWindow: false)])

        // Window 2 closes: its crop drops out, the rest stays (no "closed" event while parts remain).
        src.windows = [w1]
        let res2 = r.resolve(mode: mode, source: src, previous: nil)
        XCTAssertEqual(res2.mode, .multi([.window(1), .crop(anchor: nil, rect: CGRect(x: 0, y: 700, width: 50, height: 50))]))
        XCTAssertNil(res2.event)

        // Window 1 minimized (still exists): skipped for now but kept in the selection.
        src.windows = []; src.hidden = [1]
        let only1 = FocusMode.multi([.window(1)])
        let res3 = r.resolve(mode: only1, source: src, previous: nil)
        XCTAssertEqual(res3.mode, only1)

        // Everything closed: back to follow.
        src.hidden = []
        let res4 = r.resolve(mode: only1, source: src, previous: nil)
        XCTAssertEqual(res4.mode, FocusMode.follow)
        XCTAssertEqual(res4.event, ResolutionEvent.targetClosed)
    }

    func testAddCommandAndHotKey() {
        XCTAssertEqual(Command(arguments: ["add"]), .add)
        XCTAssertEqual(Command(url: URL(string: "pixelfocus://add")!), .add)
        XCTAssertEqual(HotKeyAction.from(id: 7), .addWindow)
        XCTAssertEqual(Set(HotKeyAction.allCases.map(\.defaultKey.keyCode)).count, HotKeyAction.allCases.count)
    }

    func testMultiModeProperties() {
        XCTAssertFalse(FocusMode.multi([.crop(anchor: nil, rect: .zero)]).needsTracking)
        XCTAssertTrue(FocusMode.multi([.crop(anchor: nil, rect: .zero), .window(3)]).needsTracking)
        XCTAssertEqual(FocusMode.multi([.window(1), .window(2)]).name, "multi 2")
    }

    func testToggleWindowAddsAndRemoves() {
        let area = CGRect(x: 10, y: 20, width: 300, height: 200)
        // follow → pin → multi → back down.
        var r = FocusMode.follow.togglingWindow(1)
        XCTAssertEqual(r.mode, .pin(1)); XCTAssertTrue(r.added)
        r = r.mode.togglingWindow(2)
        XCTAssertEqual(r.mode, .multi([.window(1), .window(2)])); XCTAssertTrue(r.added)
        r = r.mode.togglingWindow(1)
        XCTAssertEqual(r.mode, .pin(2)); XCTAssertFalse(r.added)
        r = r.mode.togglingWindow(2)
        XCTAssertEqual(r.mode, .follow); XCTAssertFalse(r.added)
        // A crop stays a crop when its window is toggled off again.
        let crop = FocusMode.crop(anchor: 5, rect: area)
        r = crop.togglingWindow(5)
        XCTAssertEqual(r.mode, .multi([.crop(anchor: 5, rect: area), .window(5)]))
        XCTAssertEqual(r.mode.togglingWindow(5).mode, crop)
        // A video with a found player becomes an anchored crop part.
        XCTAssertEqual(FocusMode.video(window: 3, rect: area).targets, [.crop(anchor: 3, rect: area)])
        XCTAssertEqual(FocusMode.video(window: 3, rect: nil).togglingWindow(3).mode, .follow)
    }

    func testLightingPicksSmallestMode() {
        let area = CGRect(x: 0, y: 0, width: 50, height: 50)
        XCTAssertEqual(FocusMode.lighting([]), .follow)
        XCTAssertEqual(FocusMode.lighting([.window(4)]), .pin(4))
        XCTAssertEqual(FocusMode.lighting([.crop(anchor: nil, rect: area)]), .crop(anchor: nil, rect: area))
        XCTAssertEqual(FocusMode.lighting([.window(4), .window(5)]), .multi([.window(4), .window(5)]))
    }
}
