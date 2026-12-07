import XCTest
@testable import PixelFocusCore

final class GeometryTests: XCTestCase {
    let screen = CGRect(x: 0, y: 0, width: 1000, height: 800)

    func testNoHoleCoversScreen() {
        XCTAssertEqual(Geometry.maskRects(screen: screen, hole: nil), [screen])
    }

    func testHoleProducesFourRectsCoveringComplement() {
        let hole = CGRect(x: 100, y: 200, width: 300, height: 400)
        let rects = Geometry.maskRects(screen: screen, hole: hole)
        XCTAssertEqual(rects.count, 4)
        let area = rects.reduce(0) { $0 + $1.width * $1.height }
        XCTAssertEqual(area, screen.width * screen.height - hole.width * hole.height)
        for r in rects { XCTAssertTrue(r.intersection(hole).isEmpty || r.intersection(hole).width * r.intersection(hole).height == 0) }
    }

    func testFullScreenHoleLeavesNothing() {
        XCTAssertTrue(Geometry.maskRects(screen: screen, hole: screen).isEmpty)
    }

    func testHoleOnOtherScreenBlacksWholeScreen() {
        let hole = CGRect(x: 2000, y: 0, width: 100, height: 100)
        XCTAssertEqual(Geometry.maskRects(screen: screen, hole: hole), [screen])
    }

    func testHoleClippedToScreen() {
        let hole = CGRect(x: -50, y: -50, width: 200, height: 200)
        let rects = Geometry.maskRects(screen: screen, hole: hole)
        XCTAssertEqual(rects.count, 2)
    }

    func testCGToAppKit() {
        let r = Geometry.cgToAppKit(CGRect(x: 10, y: 20, width: 100, height: 50), primaryHeight: 800)
        XCTAssertEqual(r, CGRect(x: 10, y: 730, width: 100, height: 50))
    }

    func testRelativeRoundTripAndTopAnchoring() {
        let win = CGRect(x: 100, y: 100, width: 800, height: 600)
        let crop = CGRect(x: 150, y: 400, width: 400, height: 225)
        let rel = Geometry.relative(crop, to: win)
        XCTAssertEqual(Geometry.absolute(rel, in: win), crop)
        // Window moves and grows downward: crop stays same distance from top-left.
        let moved = CGRect(x: 300, y: 0, width: 900, height: 800)
        let abs2 = Geometry.absolute(rel, in: moved)
        XCTAssertEqual(abs2.minX, 350)
        XCTAssertEqual(moved.maxY - abs2.maxY, win.maxY - crop.maxY)
    }

    func testCoverage() {
        XCTAssertEqual(Geometry.coverage(of: CGRect(x: 0, y: 0, width: 10, height: 10),
                                         in: CGRect(x: 5, y: 0, width: 10, height: 10)), 0.5)
    }

    func testHotKeyDisplayAndValidity() {
        let k = HotKeyAction.toggle.defaultKey
        XCTAssertEqual(k.display, "⌃⌥⌘B")
        XCTAssertTrue(k.isValid)
        XCTAssertFalse(HotKey(keyCode: 11, modifiers: CarbonMods.shift, key: "B").isValid)
        XCTAssertEqual(Set(HotKeyAction.allCases.map(\.id)).count, HotKeyAction.allCases.count)
    }
}

final class HotKeyClashTests: XCTestCase {
    func testSameKeyWithAnotherLayoutsLabelClashes() {
        let qwerty = HotKey(keyCode: 12, modifiers: CarbonMods.cmd | CarbonMods.option, key: "Q")
        let azerty = HotKey(keyCode: 12, modifiers: CarbonMods.cmd | CarbonMods.option, key: "A")
        XCTAssertNotEqual(qwerty, azerty)
        XCTAssertTrue(qwerty.triggersSame(as: azerty))
        XCTAssertFalse(qwerty.triggersSame(as: HotKey(keyCode: 12, modifiers: CarbonMods.cmd, key: "Q")))
        XCTAssertFalse(qwerty.triggersSame(as: HotKey(keyCode: 13, modifiers: qwerty.modifiers, key: "Q")))
    }
}

/// A zoomed or full-screen window keeps the menu bar (or notch band) above it lit.
/// Numbers from a 16" MacBook Pro: 1728×1117 pt, 33-pt menu bar, 32-pt notch band.
final class TopStripTests: XCTestCase {
    let mbp = ScreenInfo(frame: CGRect(x: 0, y: 0, width: 1728, height: 1117), menuBarHeight: 33, isBuiltIn: true, notchHeight: 32)
    var total: CGFloat { mbp.frame.width * mbp.frame.height }
    func area(_ rects: [CGRect]) -> CGFloat { rects.reduce(0) { $0 + $1.width * $1.height } }

    func testZoomedWindowKeepsTheMenuBarLit() {
        // Double-clicking Chrome's title bar: it fills everything under the menu bar.
        let zoomed = CGRect(x: 0, y: 0, width: 1728, height: 1084)
        XCTAssertEqual(MaskLayout.rects(screens: [mbp], holes: [zoomed], keepMenuBar: false), [])
    }

    func testFullScreenOnANotchedDisplayKeepsTheBandLit() {
        // In a full-screen Space the menu bar hides (no menu bar inset); the app stays below the notch.
        var fs = mbp; fs.menuBarHeight = 0
        let window = CGRect(x: 0, y: 0, width: 1728, height: 1085)
        XCTAssertEqual(MaskLayout.rects(screens: [fs], holes: [window], keepMenuBar: false), [])
    }

    func testOrdinaryWindowStillBlacksOutTheMenuBar() {
        let window = CGRect(x: 200, y: 100, width: 1000, height: 800)
        let rects = MaskLayout.rects(screens: [mbp], holes: [window], keepMenuBar: false)
        XCTAssertEqual(area(rects), total - 1000 * 800, accuracy: 0.5)
        XCTAssertTrue(rects.contains { $0.maxY == 1117 && $0.width == 1728 })   // the menu bar strip is black
        // A full-width window that doesn't reach the top doesn't light it either.
        let low = CGRect(x: 0, y: 0, width: 1728, height: 900)
        XCTAssertEqual(area(MaskLayout.rects(screens: [mbp], holes: [low], keepMenuBar: false)), total - 1728 * 900, accuracy: 0.5)
        // Nor a narrow window touching the menu bar.
        let half = CGRect(x: 0, y: 0, width: 864, height: 1084)
        XCTAssertEqual(MaskLayout.litTop(of: mbp, holes: [half], keepMenuBar: false), 0)
    }

    func testPaddedZoomedWindowStillCounts() {
        let padded = CGRect(x: -8, y: -8, width: 1744, height: 1100)   // 8-pt padding reaches into the menu bar
        XCTAssertEqual(MaskLayout.litTop(of: mbp, holes: [padded], keepMenuBar: false), 33)
    }

    func testOnlyTheScreenWithTheZoomedWindow() {
        let external = ScreenInfo(frame: CGRect(x: 1728, y: 0, width: 2560, height: 1440), menuBarHeight: 25)
        let zoomed = CGRect(x: 0, y: 0, width: 1728, height: 1084)
        XCTAssertEqual(MaskLayout.litTop(of: mbp, holes: [zoomed], keepMenuBar: false), 33)
        XCTAssertEqual(MaskLayout.litTop(of: external, holes: [zoomed], keepMenuBar: false), 0)
        XCTAssertEqual(MaskLayout.litTop(of: external, holes: [zoomed], keepMenuBar: true), 25)
    }

    func testZoomedWindowGetsNoCornerPatchesUnderTheLitMenuBar() {
        let zoomed = CGRect(x: 0, y: 0, width: 1728, height: 1084)
        XCTAssertEqual(MaskLayout.cornerPatches(screens: [mbp], hole: zoomed, radius: 16, keepMenuBar: false), [])
        // A window in the middle keeps all four.
        let mid = CGRect(x: 200, y: 100, width: 1000, height: 800)
        XCTAssertEqual(MaskLayout.cornerPatches(screens: [mbp], hole: mid, radius: 16, keepMenuBar: false).count, 4)
    }

    func testCorruptedNotchHeightIsIgnored() {
        XCTAssertEqual(ScreenInfo(frame: mbp.frame, menuBarHeight: 0, notchHeight: .nan).notchHeight, 0)
        XCTAssertEqual(ScreenInfo(frame: mbp.frame, menuBarHeight: 0, notchHeight: 5000).notchHeight, 100)
    }
}

/// Chrome in full screen on a 16" MacBook Pro (frames from a live log, converted to AppKit):
/// the tabs and address bar are a separate 1728×158 window docked on top of the page window.
final class FullScreenToolbarTests: XCTestCase {
    let toolbar = WindowInfo(id: 54261, pid: 7, frame: CGRect(x: 0, y: 926, width: 1728, height: 158))
    let page = WindowInfo(id: 25227, pid: 7, frame: CGRect(x: 0, y: 0, width: 1728, height: 962))

    func testToolbarIsLitWithThePage() {
        let main = WindowSelector.mainWindow(of: 7, in: [toolbar, page])
        XCTAssertEqual(main?.id, 25227)
        XCTAssertEqual(main?.frame, CGRect(x: 0, y: 0, width: 1728, height: 1084))
        // Full-screen Space: no menu bar inset, 32-pt notch band. Nothing at the top is black.
        let screen = ScreenInfo(frame: CGRect(x: 0, y: 0, width: 1728, height: 1117), menuBarHeight: 0, notchHeight: 32)
        XCTAssertEqual(MaskLayout.rects(screens: [screen], holes: [main!.frame], keepMenuBar: false), [])
    }

    func testFollowModeLightsTheToolbar() {
        let source = FakeSource()
        source.windows = [toolbar, page]
        source.frontmostPID = 7
        let r = HoleResolver(selfPID: 1).resolve(mode: .follow, source: source, previous: nil)
        XCTAssertEqual(r.hole, CGRect(x: 0, y: 0, width: 1728, height: 1084))
    }

    func testStripsThatDontLineUpStayOut() {
        // Parked on another desktop's position, or a narrower strip of the same app.
        let parked = WindowInfo(id: 1, pid: 7, frame: CGRect(x: 1779, y: 926, width: 1728, height: 158))
        let narrow = WindowInfo(id: 2, pid: 7, frame: CGRect(x: 0, y: 962, width: 900, height: 40))
        let far = WindowInfo(id: 3, pid: 7, frame: CGRect(x: 0, y: 1000, width: 1728, height: 100))   // gap above the page
        let other = WindowInfo(id: 4, pid: 8, frame: toolbar.frame)                                     // another app
        for s in [parked, narrow, far, other] {
            XCTAssertFalse(WindowSelector.isDockedToolbar(s, of: page), "\(s.id)")
            XCTAssertEqual(WindowSelector.mainWindow(of: 7, in: [s, page])?.frame, page.frame, "\(s.id)")
        }
    }
}
