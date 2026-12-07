import XCTest
@testable import PixelFocusCore

final class FocusPacerTests: XCTestCase {
    let t0 = Date(timeIntervalSinceReferenceDate: 800_000_000)
    func at(_ minutes: Double) -> Date { t0.addingTimeInterval(minutes * 60) }

    func testRecordsOnStop() {
        var p = FocusPacer()
        XCTAssertEqual(p.start(at: at(0)), [])
        XCTAssertEqual(p.stop(at: at(30)), [.record(from: at(0), to: at(30))])
        XCTAssertEqual(p.stop(at: at(31)), [])   // already off
    }

    func testWalkingAwayIsNotCounted() {
        var p = FocusPacer()
        _ = p.start(at: at(0))
        XCTAssertEqual(p.tick(at: at(10), idle: 60, watching: false), [])       // short pause: still counting
        // 7 min without input at minute 20: count up to minute 13 only.
        XCTAssertEqual(p.tick(at: at(20), idle: 7 * 60, watching: false), [.record(from: at(0), to: at(13))])
        XCTAssertNil(p.countingSince)
        XCTAssertEqual(p.tick(at: at(25), idle: 12 * 60, watching: false), [])   // still away
        XCTAssertEqual(p.tick(at: at(30), idle: 2, watching: false), [])          // back
        XCTAssertEqual(p.countingSince, at(30))
        XCTAssertEqual(p.stop(at: at(40)), [.record(from: at(30), to: at(40))])
    }

    func testWatchingAVideoCountsWithoutInput() {
        var p = FocusPacer()
        _ = p.start(at: at(0))
        XCTAssertEqual(p.tick(at: at(20), idle: 15 * 60, watching: true), [])
        XCTAssertEqual(p.stop(at: at(40)), [.record(from: at(0), to: at(40))])
    }

    func testBreakReminderOnceAfter50Minutes() {
        var p = FocusPacer()
        _ = p.start(at: at(0))
        XCTAssertEqual(p.tick(at: at(49), idle: 1, watching: false), [])
        XCTAssertEqual(p.tick(at: at(50), idle: 1, watching: false), [.suggestBreak(minutes: 50)])
        XCTAssertEqual(p.tick(at: at(51), idle: 1, watching: false), [])   // only once
    }

    func testShortPauseDoesNotResetTheBreakClockLongOneDoes() {
        var p = FocusPacer()
        _ = p.start(at: at(0))
        _ = p.stop(at: at(30))
        _ = p.start(at: at(32))                     // 2-min pause: same stretch
        XCTAssertEqual(p.unbrokenSince, at(0))
        XCTAssertEqual(p.tick(at: at(50), idle: 1, watching: false), [.suggestBreak(minutes: 50)])
        _ = p.stop(at: at(55))
        _ = p.start(at: at(62))                     // 7-min pause: a real break
        XCTAssertEqual(p.unbrokenSince, at(62))
        XCTAssertEqual(p.tick(at: at(100), idle: 1, watching: false), [])
        XCTAssertEqual(p.tick(at: at(112), idle: 1, watching: false), [.suggestBreak(minutes: 50)])
    }

    func testIdleBreakResetsTheReminder() {
        var p = FocusPacer()
        _ = p.start(at: at(0))
        _ = p.tick(at: at(45), idle: 6 * 60, watching: false)    // away since minute 39
        _ = p.tick(at: at(46), idle: 1, watching: false)          // 7 min later: back after a break
        XCTAssertEqual(p.unbrokenSince, at(46))
    }

    func testRemindersOff() {
        var p = FocusPacer()
        p.breakAfter = 0
        _ = p.start(at: at(0))
        XCTAssertEqual(p.tick(at: at(120), idle: 1, watching: false), [])
    }
}

final class FocusStatsReportTests: XCTestCase {
    var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
    func date(_ d: Int, _ h: Int, _ m: Int = 0) -> Date {
        cal.date(from: DateComponents(year: 2026, month: 12, day: d, hour: h, minute: m))!
    }

    func testBestStreakAndReport() {
        var s = FocusStats()
        for d in [1, 2, 3, 5, 6] { s.record(from: date(d, 9), to: date(d, 10), calendar: cal) }
        s.record(from: date(7, 9), to: date(7, 9, 10), calendar: cal)
        XCTAssertEqual(s.bestStreak(calendar: cal), 3)
        XCTAssertEqual(s.reportLines(now: date(7, 12), calendar: cal), [
            "Today:        10 min (15 min to the daily goal)",
            "Streak:       2 days (best 3)",
            "Last 7 days:  5 h 10 min (about 44 min a day)",
            "Last 30 days: 5 h 10 min",
        ])
    }

    func testStatsCommand() {
        XCTAssertEqual(Command(arguments: ["stats"]), .stats)
        XCTAssertEqual(Command(arguments: ["streak"]), .stats)
        XCTAssertEqual(Command(url: URL(string: "pixelfocus://stats")!), .stats)
        XCTAssertEqual(Command(arguments: [Command.stats.wireValue]), .stats)
    }
}
