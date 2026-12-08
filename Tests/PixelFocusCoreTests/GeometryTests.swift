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

/// The menu bar stays black above a zoomed window (double-clicking the title bar), unless
/// "keep menu bar visible" is on. Numbers from a 16" MacBook Pro: 1728×1117 pt, 33-pt menu bar.
final class MenuBarTests: XCTestCase {
    let mbp = ScreenInfo(frame: CGRect(x: 0, y: 0, width: 1728, height: 1117), menuBarHeight: 33, isBuiltIn: true)
    let zoomed = CGRect(x: 0, y: 0, width: 1728, height: 1084)

    func testZoomedWindowLeavesTheMenuBarBlack() {
        XCTAssertEqual(MaskLayout.rects(screens: [mbp], holes: [zoomed], keepMenuBar: false),
                       [CGRect(x: 0, y: 1084, width: 1728, height: 33)])
    }

    func testKeepMenuBarVisibleStillLightsIt() {
        XCTAssertEqual(MaskLayout.rects(screens: [mbp], holes: [zoomed], keepMenuBar: true), [])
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
        // Full-screen Space (menu bar hidden): only the band above Chrome's toolbar is black,
        // so the menu bar sliding into it stays dark too.
        let screen = ScreenInfo(frame: CGRect(x: 0, y: 0, width: 1728, height: 1117), menuBarHeight: 0)
        XCTAssertEqual(MaskLayout.rects(screens: [screen], holes: [main!.frame], keepMenuBar: false),
                       [CGRect(x: 0, y: 1084, width: 1728, height: 33)])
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
