import XCTest
@testable import PixelFocusCore

/// Scriptable window server for tests.
final class FakeSource: WindowSource {
    var windows: [WindowInfo] = []
    var hidden: Set<UInt32> = []          // exist but not on screen
    var frontmostPID: Int32?
    private(set) var listCalls = 0

    func onScreenWindows() -> [WindowInfo] { listCalls += 1; return windows }
    func windowExists(_ id: UInt32) -> Bool { hidden.contains(id) || windows.contains { $0.id == id } }
    var pip: [WindowInfo] = []
    func pictureInPictureWindows() -> [WindowInfo] { pip }
    var floating: [WindowInfo] = []
    func floatingWindows() -> [WindowInfo] { floating }
    var dialogs: [WindowInfo] = []
    func systemDialogWindows() -> [WindowInfo] { dialogs }
    var focused: [Int32: CGRect] = [:]
    private(set) var focusCalls = 0
    func focusedWindowFrame(of pid: Int32) -> CGRect? { focusCalls += 1; return focused[pid] }
    var activationClick: CGPoint?
    var banners: [WindowInfo] = []
    var bannerRadius: CGFloat?
    func notificationBanners() -> [(window: WindowInfo, cornerRadius: CGFloat?)] { banners.map { ($0, bannerRadius) } }
}

final class ResolverTests: XCTestCase {
    let me: Int32 = 1
    let chrome: Int32 = 100
    let finder: Int32 = 200
    var src: FakeSource!
    var resolver: HoleResolver!

    let chromeWin = WindowInfo(id: 10, pid: 100, frame: CGRect(x: 0, y: 0, width: 800, height: 600))
    let finderWin = WindowInfo(id: 20, pid: 200, frame: CGRect(x: 900, y: 0, width: 400, height: 300))

    override func setUp() {
        src = FakeSource()
        src.windows = [chromeWin, finderWin]
        src.frontmostPID = chrome
        resolver = HoleResolver(selfPID: me)
    }

    func testFollowUsesFrontmostAppWindow() {
        XCTAssertEqual(resolver.resolve(mode: .follow, source: src, previous: nil).hole, chromeWin.frame)
        src.frontmostPID = finder
        XCTAssertEqual(resolver.resolve(mode: .follow, source: src, previous: nil).hole, finderWin.frame)
    }

    func testFollowWithNoWindowsIsFullyBlack() {
        src.frontmostPID = 999
        XCTAssertNil(resolver.resolve(mode: .follow, source: src, previous: nil).hole)
    }

    func testFollowKeepsPreviousHoleWhenWeAreFrontmost() {
        src.frontmostPID = me
        let prev = CGRect(x: 1, y: 2, width: 3, height: 4)
        XCTAssertEqual(resolver.resolve(mode: .follow, source: src, previous: prev).hole, prev)
    }

    func testPaddingExpandsHole() {
        resolver.padding = 10
        XCTAssertEqual(resolver.resolve(mode: .follow, source: src, previous: nil).hole,
                       chromeWin.frame.insetBy(dx: -10, dy: -10))
    }

    func testPinIgnoresFocus() {
        src.frontmostPID = finder
        let r = resolver.resolve(mode: .pin(10), source: src, previous: nil)
        XCTAssertEqual(r.hole, chromeWin.frame)
        XCTAssertEqual(r.mode, .pin(10))
    }

    func testPinnedWindowHiddenFollowsFocusTemporarily() {
        src.windows = [finderWin]
        src.hidden = [10]
        src.frontmostPID = finder
        let r = resolver.resolve(mode: .pin(10), source: src, previous: nil)
        XCTAssertEqual(r.hole, finderWin.frame)
        XCTAssertEqual(r.mode, .pin(10), "mode must survive a temporary hide")
        XCTAssertNil(r.event)
    }

    func testPinnedWindowClosedFallsBackToFollow() {
        src.windows = [finderWin]
        src.frontmostPID = finder
        let r = resolver.resolve(mode: .pin(10), source: src, previous: nil)
        XCTAssertEqual(r.mode, .follow)
        XCTAssertEqual(r.event, .targetClosed)
        XCTAssertEqual(r.hole, finderWin.frame)
    }

    func testAnchoredCropMovesWithWindow() {
        let crop = CGRect(x: 100, y: 300, width: 400, height: 225)
        let rel = Geometry.relative(crop, to: chromeWin.frame)
        XCTAssertEqual(resolver.resolve(mode: .crop(anchor: 10, rect: rel), source: src, previous: nil).hole, crop)

        let moved = WindowInfo(id: 10, pid: chrome, frame: chromeWin.frame.offsetBy(dx: 50, dy: 20))
        src.windows = [moved]
        XCTAssertEqual(resolver.resolve(mode: .crop(anchor: 10, rect: rel), source: src, previous: nil).hole,
                       crop.offsetBy(dx: 50, dy: 20))
    }

    func testCropIgnoresPadding() {
        resolver.padding = 20
        let rel = CGRect(x: 0, y: 0, width: 100, height: 100)
        let hole = resolver.resolve(mode: .crop(anchor: 10, rect: rel), source: src, previous: nil).hole
        XCTAssertEqual(hole?.size, CGSize(width: 100, height: 100))
    }

    func testFixedCropDoesNotQueryWindowServer() {
        let rect = CGRect(x: 5, y: 5, width: 50, height: 50)
        XCTAssertEqual(resolver.resolve(mode: .crop(anchor: nil, rect: rect), source: src, previous: nil).hole, rect)
        XCTAssertEqual(src.listCalls, 0)
    }

    func testCroppedWindowClosed() {
        src.windows = [finderWin]
        src.frontmostPID = finder
        let r = resolver.resolve(mode: .crop(anchor: 10, rect: .zero), source: src, previous: nil)
        XCTAssertEqual(r.mode, .follow)
        XCTAssertEqual(r.event, .targetClosed)
    }
}

final class WindowSelectorTests: XCTestCase {
    let screen = CGRect(x: 0, y: 0, width: 1728, height: 1117)

    func testSkipsOffscreenHelperStrips() {
        // Chrome-style helper windows parked above the top edge.
        let strip = WindowInfo(id: 1, pid: 5, frame: CGRect(x: 0, y: 1149, width: 1728, height: 41))
        let main = WindowInfo(id: 2, pid: 5, frame: CGRect(x: 0, y: 0, width: 1728, height: 1084))
        XCTAssertEqual(WindowSelector.visible([strip, main], screens: [screen]), [main])
    }

    func testMainWindowSkipsSmallToolbarAndMergesPopups() {
        let main = WindowInfo(id: 2, pid: 5, frame: CGRect(x: 100, y: 100, width: 800, height: 600))
        let toolbar = WindowInfo(id: 1, pid: 5, frame: CGRect(x: 100, y: 600, width: 800, height: 100))
        let popup = WindowInfo(id: 3, pid: 5, frame: CGRect(x: 850, y: 500, width: 150, height: 120))
        let picked = WindowSelector.mainWindow(of: 5, in: [popup, toolbar, main])
        XCTAssertEqual(picked?.id, 2)
        XCTAssertEqual(picked?.frame, main.frame.union(popup.frame))
    }

    func testDoesNotMergeOverlappingMainWindows() {
        let front = WindowInfo(id: 1, pid: 5, frame: CGRect(x: 0, y: 0, width: 500, height: 400))
        let back = WindowInfo(id: 2, pid: 5, frame: CGRect(x: 100, y: 100, width: 800, height: 600))
        XCTAssertEqual(WindowSelector.attachedFrame(of: back, in: [front, back]), back.frame)
    }

    func testBigPopupInsideWindowKeepsThePageLit() {
        // Chrome's address-bar suggestions / an extension popup: main-sized, but inside the window.
        let page = WindowInfo(id: 2, pid: 5, frame: CGRect(x: 0, y: 0, width: 1728, height: 1084))
        let suggestions = WindowInfo(id: 7, pid: 5, frame: CGRect(x: 200, y: 600, width: 900, height: 420))
        let picked = WindowSelector.mainWindow(of: 5, in: [suggestions, page])
        XCTAssertEqual(picked?.id, 2)
        XCTAssertEqual(picked?.frame, page.frame)
        XCTAssertEqual(WindowSelector.attachedFrame(of: page, in: [suggestions, page]), page.frame)
    }

    func testPopupOnPopupWalksDownToTheWindow() {
        let page = WindowInfo(id: 2, pid: 5, frame: CGRect(x: 0, y: 0, width: 1728, height: 1084))
        let signIn = WindowInfo(id: 8, pid: 5, frame: CGRect(x: 600, y: 200, width: 500, height: 640))
        let dialog = WindowInfo(id: 9, pid: 5, frame: CGRect(x: 650, y: 400, width: 400, height: 220))
        XCTAssertEqual(WindowSelector.mainWindow(of: 5, in: [dialog, signIn, page])?.id, 2)
    }

    func testPopupStickingOutIsLitWithTheWindow() {
        // Mostly inside (≥ 90 %), a little past the edge: lit together, nothing cut off.
        let page = WindowInfo(id: 2, pid: 5, frame: CGRect(x: 100, y: 100, width: 1000, height: 700))
        let popup = WindowInfo(id: 3, pid: 5, frame: CGRect(x: 820, y: 400, width: 300, height: 300))
        let picked = WindowSelector.mainWindow(of: 5, in: [popup, page])
        XCTAssertEqual(picked?.id, 2)
        XCTAssertEqual(picked?.frame, page.frame.union(popup.frame))
    }

    func testOtherAppsWindowIsNeverAPopup() {
        let page = WindowInfo(id: 2, pid: 5, frame: CGRect(x: 0, y: 0, width: 1728, height: 1084))
        let other = WindowInfo(id: 3, pid: 6, frame: CGRect(x: 200, y: 200, width: 600, height: 400))
        XCTAssertFalse(WindowSelector.isContainedPopup(other, of: page))
        XCTAssertEqual(WindowSelector.mainWindow(of: 6, in: [other, page])?.id, 3)
    }

    func testSmallOnlyAppFallsBackToTopmost() {
        let tiny = WindowInfo(id: 1, pid: 5, frame: CGRect(x: 0, y: 0, width: 120, height: 80))
        XCTAssertEqual(WindowSelector.mainWindow(of: 5, in: [tiny]), tiny)
    }

    func testWindowAtPointExcludesSelfAndPrefersMain() {
        let mine = WindowInfo(id: 1, pid: 1, frame: screen)
        let popup = WindowInfo(id: 2, pid: 5, frame: CGRect(x: 0, y: 0, width: 100, height: 100))
        let main = WindowInfo(id: 3, pid: 5, frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        XCTAssertEqual(WindowSelector.window(at: CGPoint(x: 50, y: 50), in: [mine, popup, main], excluding: 1)?.id, 3)
    }
}

final class LayoutAndPollingTests: XCTestCase {
    func testKeepMenuBarLeavesTopStripUncovered() {
        let s = ScreenInfo(frame: CGRect(x: 0, y: 0, width: 1000, height: 800), menuBarHeight: 33)
        let rects = MaskLayout.rects(screens: [s], hole: nil, keepMenuBar: true)
        XCTAssertEqual(rects, [CGRect(x: 0, y: 0, width: 1000, height: 767)])
        XCTAssertEqual(MaskLayout.rects(screens: [s], hole: nil, keepMenuBar: false), [s.frame])
    }

    func testMultipleScreens() {
        let a = ScreenInfo(frame: CGRect(x: 0, y: 0, width: 1000, height: 800), menuBarHeight: 0)
        let b = ScreenInfo(frame: CGRect(x: 1000, y: 0, width: 1000, height: 800), menuBarHeight: 0)
        let hole = CGRect(x: 100, y: 100, width: 200, height: 200)
        let rects = MaskLayout.rects(screens: [a, b], hole: hole, keepMenuBar: false)
        XCTAssertEqual(rects.count, 5, "4 around the hole + the whole second screen")
        XCTAssertTrue(rects.contains(b.frame))
    }

    func testHoleSnappedToWholePoints() {
        let s = ScreenInfo(frame: CGRect(x: 0, y: 0, width: 100, height: 100), menuBarHeight: 0)
        let rects = MaskLayout.rects(screens: [s], hole: CGRect(x: 10.4, y: 10.6, width: 20.2, height: 20.2), keepMenuBar: false)
        for r in rects { XCTAssertEqual(r, r.integral) }
    }

    func testPollingRates() {
        let p = PollingPolicy()
        XCTAssertEqual(p.interval(now: 100, lastInteraction: 99.9, lastChange: nil, mode: .follow), p.interactive)
        XCTAssertEqual(p.interval(now: 100, lastInteraction: 90, lastChange: 99, mode: .follow), p.active)
        XCTAssertEqual(p.interval(now: 100, lastInteraction: 50, lastChange: 50, mode: .follow), p.idle)
        XCTAssertEqual(p.interval(now: 100, lastInteraction: nil, lastChange: nil, mode: .pin(1)), p.idle)
        // A minute without changes or clicks: deep idle. A recent click keeps the normal idle rate.
        XCTAssertEqual(p.interval(now: 200, lastInteraction: nil, lastChange: 100, mode: .follow), p.deepIdle)
        XCTAssertEqual(p.interval(now: 200, lastInteraction: 130, lastChange: 100, mode: .follow), p.deepIdle)
        XCTAssertEqual(p.interval(now: 200, lastInteraction: 170, lastChange: 100, mode: .follow), p.idle)
        XCTAssertEqual(p.interval(now: 200, lastInteraction: 199.9, lastChange: 100, mode: .follow), p.interactive)
        // A fixed crop never moves: only a slow check for picture-in-picture, even mid-drag.
        XCTAssertEqual(p.interval(now: 100, lastInteraction: 99.9, lastChange: 99.9, mode: .crop(anchor: nil, rect: .zero)), p.fixedArea)
        XCTAssertEqual(p.interval(now: 100, lastInteraction: nil, lastChange: nil,
                                  mode: .multi([.crop(anchor: nil, rect: .zero)])), p.fixedArea)
        XCTAssertNotNil(p.interval(now: 100, lastInteraction: nil, lastChange: nil, mode: .crop(anchor: 3, rect: .zero)))
    }

    func testWatchedWindowEventsHalveIdlePolling() {
        // The front app reports its window changes itself: idle polls only look for other apps'
        // pop-ups and PiPs. Busy rates, and modes tracking other windows, are unchanged.
        let p = PollingPolicy()
        XCTAssertEqual(p.interval(now: 100, lastInteraction: 50, lastChange: 50, mode: .follow, windowEvents: true), p.idle * 2)
        XCTAssertEqual(p.interval(now: 200, lastInteraction: nil, lastChange: 100, mode: .follow, windowEvents: true), p.deepIdle * 2)
        XCTAssertEqual(p.interval(now: 100, lastInteraction: 90, lastChange: 99, mode: .follow, windowEvents: true), p.active)
        XCTAssertEqual(p.interval(now: 100, lastInteraction: 99.9, lastChange: nil, mode: .follow, windowEvents: true), p.interactive)
        XCTAssertEqual(p.interval(now: 100, lastInteraction: nil, lastChange: nil, mode: .pin(1), windowEvents: true), p.idle)
        XCTAssertEqual(p.interval(now: 100, lastInteraction: 50, lastChange: 50, mode: .follow, windowEvents: false), p.idle)
    }

    /// The margin stays on the displays a window is on (a 1728-wide built-in display with a
    /// monitor to its right).
    func testMarginKeptToTheWindowsDisplays() {
        var r = HoleResolver(selfPID: 1, padding: 30)
        r.displays = [CGRect(x: 0, y: 0, width: 1728, height: 1117), CGRect(x: 1728, y: 37, width: 1920, height: 1080)]
        // Against the edge, on the monitor: nothing of the built-in display.
        XCTAssertEqual(r.pad(CGRect(x: 1728, y: 300, width: 586, height: 488)), CGRect(x: 1728, y: 270, width: 616, height: 548))
        // Away from edges: all around, as before.
        XCTAssertEqual(r.pad(CGRect(x: 300, y: 300, width: 600, height: 400)), CGRect(x: 270, y: 270, width: 660, height: 460))
        // Across both displays: the margin of each part stays on.
        XCTAssertEqual(r.pad(CGRect(x: 1500, y: 300, width: 600, height: 400)), CGRect(x: 1470, y: 270, width: 660, height: 460))
        // Against the top of the built-in display: not above it.
        XCTAssertEqual(r.pad(CGRect(x: 300, y: 900, width: 600, height: 217)).maxY, 1117)
        // No displays known, or no margin: unchanged behaviour.
        XCTAssertEqual(HoleResolver(selfPID: 1, padding: 30).pad(CGRect(x: 1728, y: 300, width: 10, height: 10)), CGRect(x: 1698, y: 270, width: 70, height: 70))
    }
}
