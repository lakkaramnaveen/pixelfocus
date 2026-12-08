import XCTest
@testable import PixelFocusCore

final class FocusStatsTests: XCTestCase {
    var cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/Berlin")!
        return c
    }()
    func date(_ d: Int, _ h: Int, _ m: Int = 0) -> Date {
        cal.date(from: DateComponents(year: 2026, month: 12, day: d, hour: h, minute: m))!
    }

    func testSplitsAcrossMidnight() {
        var s = FocusStats()
        s.record(from: date(6, 23, 30), to: date(7, 0, 45), calendar: cal)
        XCTAssertEqual(s.seconds(on: date(6, 12), calendar: cal), 30 * 60)
        XCTAssertEqual(s.seconds(on: date(7, 12), calendar: cal), 45 * 60)
    }

    func testIgnoresBackwardsAndHugeSessions() {
        var s = FocusStats()
        s.record(from: date(7, 10), to: date(7, 9), calendar: cal)
        s.record(from: date(1, 0), to: date(7, 0), calendar: cal)   // 6 days: a clock jump
        XCTAssertTrue(s.days.isEmpty)
    }

    func testStreakSurvivesUntilTheDayIsOver() {
        var s = FocusStats()
        for d in 4...6 { s.record(from: date(d, 9), to: date(d, 9, 30), calendar: cal) }
        // Today (7th) only 10 min so far: the streak is still 3, not broken.
        s.record(from: date(7, 8), to: date(7, 8, 10), calendar: cal)
        XCTAssertEqual(s.streak(asOf: date(7, 12), calendar: cal), 3)
        s.record(from: date(7, 10), to: date(7, 10, 20), calendar: cal)   // 30 min today
        XCTAssertEqual(s.streak(asOf: date(7, 12), calendar: cal), 4)
        // A missed day breaks it.
        XCTAssertEqual(s.streak(asOf: date(9, 12), calendar: cal), 0)
    }

    func testShortDayDoesNotCount() {
        var s = FocusStats()
        s.record(from: date(6, 9), to: date(6, 9, 24), calendar: cal)
        XCTAssertEqual(s.streak(asOf: date(7, 12), calendar: cal), 0)
    }

    func testIncludingRunningSessionDoesNotChangeStored() {
        let s = FocusStats()
        let live = s.including(sessionFrom: date(7, 9), now: date(7, 10), calendar: cal)
        XCTAssertEqual(live.seconds(on: date(7, 12), calendar: cal), 3600)
        XCTAssertTrue(s.days.isEmpty)
    }

    func testSummaryAndFormat() {
        XCTAssertEqual(FocusStats.format(0), "0 min")
        XCTAssertEqual(FocusStats.format(30), "< 1 min")
        XCTAssertEqual(FocusStats.format(45 * 60), "45 min")
        XCTAssertEqual(FocusStats.format(3600), "1 h")
        XCTAssertEqual(FocusStats.format(3600 + 5 * 60), "1 h 5 min")
        var s = FocusStats()
        s.record(from: date(6, 9), to: date(6, 10), calendar: cal)
        s.record(from: date(7, 9), to: date(7, 9, 10), calendar: cal)
        XCTAssertEqual(s.summary(now: date(7, 12), calendar: cal),
                       "Focused today: 10 min · 1-day streak · 15 min to keep it")
        XCTAssertEqual(s.seconds(lastDays: 7, now: date(7, 12), calendar: cal), 70 * 60)
    }

    func testCodableRoundTrip() throws {
        var s = FocusStats()
        s.record(from: date(7, 9), to: date(7, 10), calendar: cal)
        XCTAssertEqual(try JSONDecoder().decode(FocusStats.self, from: JSONEncoder().encode(s)), s)
    }
}

final class PlayingVideoTests: XCTestCase {
    let window = CGRect(x: 0, y: 0, width: 1600, height: 1000)

    func testPauseLabels() {
        for l in ["Pause (k)", "pause", "Pausa", "Pausieren", "Mettre en pause", "一時停止"] {
            XCTAssertTrue(VideoCandidate.isPauseLabel(l), l)
        }
        for l in ["Play (k)", "play", "", "Paused", "Pause all downloads", "Mute"] {
            XCTAssertFalse(VideoCandidate.isPauseLabel(l), l)
        }
    }

    func testPlayingPlayerBeatsBiggerPausedOne() {
        let big = VideoCandidate(frame: CGRect(x: 0, y: 300, width: 1100, height: 620), kind: .video)
        let small = VideoCandidate(frame: CGRect(x: 1120, y: 300, width: 460, height: 260), kind: .video)
        XCTAssertEqual(VideoRegionFinder.best([big, small], in: window), big.frame)   // no signal: biggest
        let pause = CGRect(x: 1130, y: 310, width: 30, height: 30)   // inside the small player
        XCTAssertEqual(VideoRegionFinder.best([big, small], in: window, pauseButtons: [pause]), small.frame)
    }

    func testPauseButtonOutsidePlayersChangesNothing() {
        let big = VideoCandidate(frame: CGRect(x: 0, y: 300, width: 1100, height: 620), kind: .video)
        let small = VideoCandidate(frame: CGRect(x: 1120, y: 300, width: 460, height: 260), kind: .video)
        let elsewhere = CGRect(x: 10, y: 10, width: 30, height: 30)   // e.g. an audio player's button
        XCTAssertEqual(VideoRegionFinder.best([big, small], in: window, pauseButtons: [elsewhere]), big.frame)
    }
}

final class DockRevealTests: XCTestCase {
    let screen = CGRect(x: 0, y: 0, width: 1728, height: 1117)

    func testAreaFromVisibleFrameWhenDockIsShown() {
        // A big Dock: its band is the area.
        let visible = CGRect(x: 0, y: 140, width: 1728, height: 944)
        XCTAssertEqual(DockReveal.area(screen: screen, visible: visible, edge: .bottom, tileSize: 64, magnifiedSize: nil),
                       CGRect(x: 0, y: 0, width: 1728, height: 140))
    }

    func testAreaReachesMagnifiedIconsAndTheirLabel() {
        // Measured: a shown Dock, 34-pt icons magnifying to 54. Its 44-pt band would cut the
        // magnified icons and the name label above them off.
        let visible = CGRect(x: 0, y: 44, width: 1728, height: 1040)
        XCTAssertEqual(DockReveal.area(screen: screen, visible: visible, edge: .bottom, tileSize: 34, magnifiedSize: 54).height,
                       54 + 22 + DockReveal.labelRoom)
        XCTAssertEqual(DockReveal.area(screen: screen, visible: visible, edge: .bottom, tileSize: 34, magnifiedSize: nil).height,
                       34 + 22 + DockReveal.labelRoom)
    }

    func testAreaEstimatedWhenDockHides() {
        let visible = CGRect(x: 0, y: 0, width: 1728, height: 1084)   // auto-hide: no band
        XCTAssertEqual(DockReveal.area(screen: screen, visible: visible, edge: .bottom, tileSize: 34, magnifiedSize: nil).height, 92)
        XCTAssertEqual(DockReveal.area(screen: screen, visible: visible, edge: .bottom, tileSize: 34, magnifiedSize: 90).height, 148)
        let left = DockReveal.area(screen: screen, visible: visible, edge: .left, tileSize: 48, magnifiedSize: nil)
        XCTAssertEqual(left, CGRect(x: 0, y: 0, width: 106, height: 1117))
        let right = DockReveal.area(screen: screen, visible: visible, edge: .right, tileSize: 48, magnifiedSize: nil)
        XCTAssertEqual(right.maxX, screen.maxX)
    }

    func testCorruptedDockSizesAreIgnored() {
        let visible = CGRect(x: 0, y: 0, width: 1728, height: 1084)
        XCTAssertEqual(DockReveal.area(screen: screen, visible: visible, edge: .bottom, tileSize: .nan, magnifiedSize: .infinity).height, 22 + DockReveal.labelRoom)
        XCTAssertEqual(DockReveal.area(screen: screen, visible: visible, edge: .bottom, tileSize: 1e9, magnifiedSize: nil).height, 200)
    }

    func testBlackUnderTheDockLeavesTheLitWindowsAlone() {
        // The Dock's band is black under the Dock (only the Dock shows), except where a lit
        // window reaches into it.
        let area = CGRect(x: 0, y: 0, width: 1728, height: 112)
        XCTAssertEqual(DockReveal.underDock(area: area, holes: []), [area])
        let window = CGRect(x: 100, y: 60, width: 800, height: 900)
        let under = DockReveal.underDock(area: area, holes: [window])
        XCTAssertFalse(under.contains { $0.intersects(window) })
        XCTAssertEqual(under.reduce(0) { $0 + $1.width * $1.height }, 1728 * 112 - 800 * 52)
        XCTAssertTrue(under.allSatisfy { area.contains($0) })
    }

    func testNoStripOnEdgesSharedWithAnotherDisplay() {
        let below = CGRect(x: 0, y: -1080, width: 1920, height: 1080)    // monitor under the laptop
        let strips = DockReveal.hotStrips(screens: [screen, below], edge: .bottom)
        XCTAssertEqual(strips, [CGRect(x: 0, y: -1080, width: 1920, height: 2)])
        let side = CGRect(x: 1728, y: 0, width: 1920, height: 1080)     // monitor to the right
        XCTAssertEqual(DockReveal.hotStrips(screens: [screen, side], edge: .bottom).count, 2)
        XCTAssertEqual(DockReveal.hotStrips(screens: [screen, side], edge: .right), [CGRect(x: 3646, y: 0, width: 2, height: 1080)])
    }

    func testPointerLeftWithSlack() {
        let area = CGRect(x: 0, y: 0, width: 1728, height: 56)
        XCTAssertFalse(DockReveal.pointerLeft(CGPoint(x: 500, y: 60), area: area))
        XCTAssertTrue(DockReveal.pointerLeft(CGPoint(x: 500, y: 120), area: area))
    }
}

final class MaskTransitionTests: XCTestCase {
    let a = CGRect(x: 0, y: 0, width: 1728, height: 1117)
    let b = CGRect(x: 1728, y: 0, width: 1920, height: 1080)

    func testSlidesWhenPanesKeepTheirRole() {
        let old = MaskLayout.rects(screens: [ScreenInfo(frame: a, menuBarHeight: 0, isBuiltIn: true)],
                                   hole: CGRect(x: 100, y: 100, width: 600, height: 400), keepMenuBar: false)
        let new = MaskLayout.rects(screens: [ScreenInfo(frame: a, menuBarHeight: 0, isBuiltIn: true)],
                                   hole: CGRect(x: 900, y: 300, width: 700, height: 500), keepMenuBar: false)
        XCTAssertEqual(old.count, new.count)
        XCTAssertTrue(MaskTransition.canSlide(from: old, to: new, screens: [a]))
    }

    func testJumpsAcrossDisplays() {
        // Window moves from display A to B: A goes from two panes to one, B from one to two,
        // so the second pane would have to fly from A to B.
        let old = [CGRect(x: 0, y: 0, width: 100, height: 1117), CGRect(x: 1600, y: 0, width: 128, height: 1117), b]
        let new = [a, CGRect(x: 1728, y: 0, width: 100, height: 1080), CGRect(x: 3500, y: 0, width: 148, height: 1080)]
        XCTAssertFalse(MaskTransition.canSlide(from: old, to: new, screens: [a, b]))
    }

    func testJumpsWhenAPaneChangesRole() {
        let top = CGRect(x: 0, y: 900, width: 1728, height: 217)
        let bottom = CGRect(x: 0, y: 0, width: 1728, height: 200)
        XCTAssertFalse(MaskTransition.canSlide(from: [top], to: [bottom], screens: [a]))
        XCTAssertFalse(MaskTransition.canSlide(from: [], to: [], screens: [a]))
    }
}
