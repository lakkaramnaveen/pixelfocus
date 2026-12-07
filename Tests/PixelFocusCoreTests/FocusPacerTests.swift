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

    /// Total seconds recorded by these events.
    func recorded(_ events: [FocusPacer.Event]) -> TimeInterval {
        events.reduce(0) { if case .record(let f, let t) = $1 { return $0 + t.timeIntervalSince(f) }; return $0 }
    }
    func breaks(_ events: [FocusPacer.Event]) -> [FocusPacer.Event] {
        events.filter { if case .suggestBreak = $0 { return true }; return false }
    }

    func testWalkingAwayIsNotCounted() {
        var p = FocusPacer()
        _ = p.start(at: at(0))
        // Short pause: still counting; checkpointed up to the last input (minute 9).
        XCTAssertEqual(p.tick(at: at(10), idle: 60, watching: false), [.record(from: at(0), to: at(9))])
        // 7 min without input at minute 20: count up to minute 13 only.
        XCTAssertEqual(p.tick(at: at(20), idle: 7 * 60, watching: false), [.record(from: at(9), to: at(13))])
        XCTAssertNil(p.countingSince)
        XCTAssertEqual(p.tick(at: at(25), idle: 12 * 60, watching: false), [])   // still away
        XCTAssertEqual(p.tick(at: at(30), idle: 2, watching: false), [])          // back
        XCTAssertEqual(p.countingSince, at(30))
        XCTAssertEqual(p.stop(at: at(40)), [.record(from: at(30), to: at(40))])
    }

    func testWatchingAVideoCountsWithoutInput() {
        var p = FocusPacer()
        _ = p.start(at: at(0))
        XCTAssertEqual(p.tick(at: at(20), idle: 15 * 60, watching: true), [.record(from: at(0), to: at(20))])
        XCTAssertEqual(p.stop(at: at(40)), [.record(from: at(20), to: at(40))])
    }

    /// A crash loses at most one tick: every tick saves the stretch so far, never twice.
    func testTicksCheckpointWithoutDoubleCounting() {
        var p = FocusPacer()
        _ = p.start(at: at(0))
        var total: TimeInterval = 0
        for m in stride(from: 0.5, through: 60, by: 0.5) { total += recorded(p.tick(at: at(m), idle: 3, watching: false)) }
        XCTAssertEqual(total, 60 * 60 - 3, accuracy: 0.001)
        XCTAssertEqual(p.countingSince, at(60).addingTimeInterval(-3))
        total += recorded(p.stop(at: at(61)))
        XCTAssertEqual(total, 61 * 60, accuracy: 0.001)
    }

    /// Stopping at the last input (display slept) before the last checkpoint records nothing more.
    func testStopBeforeCheckpointRecordsNothing() {
        var p = FocusPacer()
        _ = p.start(at: at(0))
        _ = p.tick(at: at(10), idle: 1, watching: true)
        XCTAssertEqual(p.stop(at: at(8)), [])
        XCTAssertFalse(p.isOn)
    }

    func testBreakReminderOnceAfter50Minutes() {
        var p = FocusPacer()
        _ = p.start(at: at(0))
        XCTAssertEqual(breaks(p.tick(at: at(49), idle: 1, watching: false)), [])
        XCTAssertEqual(breaks(p.tick(at: at(50), idle: 1, watching: false)), [.suggestBreak(minutes: 50)])
        XCTAssertEqual(breaks(p.tick(at: at(51), idle: 1, watching: false)), [])   // only once
    }

    func testShortPauseDoesNotResetTheBreakClockLongOneDoes() {
        var p = FocusPacer()
        _ = p.start(at: at(0))
        _ = p.stop(at: at(30))
        _ = p.start(at: at(32))                     // 2-min pause: same stretch
        XCTAssertEqual(p.unbrokenSince, at(0))
        XCTAssertEqual(breaks(p.tick(at: at(50), idle: 1, watching: false)), [.suggestBreak(minutes: 50)])
        _ = p.stop(at: at(55))
        _ = p.start(at: at(62))                     // 7-min pause: a real break
        XCTAssertEqual(p.unbrokenSince, at(62))
        XCTAssertEqual(breaks(p.tick(at: at(100), idle: 1, watching: false)), [])
        XCTAssertEqual(breaks(p.tick(at: at(112), idle: 1, watching: false)), [.suggestBreak(minutes: 50)])
    }

    func testIdleBreakResetsTheReminder() {
        var p = FocusPacer()
        _ = p.start(at: at(0))
        _ = p.tick(at: at(45), idle: 6 * 60, watching: false)    // away since minute 39
        _ = p.tick(at: at(46), idle: 1, watching: false)          // 7 min later: back after a break
        XCTAssertEqual(p.unbrokenSince, at(46))
    }

    func testBreakReminderWaitsUntilTheFilmIsOver() {
        var p = FocusPacer()
        _ = p.start(at: at(0))
        XCTAssertEqual(breaks(p.tick(at: at(50), idle: 30 * 60, watching: true)), [])   // watching, no input
        XCTAssertEqual(breaks(p.tick(at: at(90), idle: 70 * 60, watching: true)), [])
        XCTAssertEqual(breaks(p.tick(at: at(120), idle: 2, watching: true)), [.suggestBreak(minutes: 120)])   // back
    }

    func testRemindersOff() {
        var p = FocusPacer()
        p.breakAfter = 0
        _ = p.start(at: at(0))
        XCTAssertEqual(breaks(p.tick(at: at(120), idle: 1, watching: false)), [])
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

    func testSessionSummary() {
        var s = FocusStats()
        s.record(from: date(6, 9), to: date(6, 10), calendar: cal)          // yesterday: goal day
        XCTAssertNil(s.sessionSummary(seconds: 4 * 60, now: date(7, 9, 4), calendar: cal))   // too short
        s.record(from: date(7, 9), to: date(7, 9, 20), calendar: cal)
        XCTAssertEqual(s.sessionSummary(seconds: 20 * 60, now: date(7, 9, 20), calendar: cal),
                       "Focused 20 min · 1-day streak")
        s.record(from: date(7, 10), to: date(7, 10, 10), calendar: cal)     // crosses 25 min today
        XCTAssertEqual(s.sessionSummary(seconds: 10 * 60, now: date(7, 10, 10), calendar: cal),
                       "Focused 10 min · daily goal reached · 2-day streak")
        s.record(from: date(7, 11), to: date(7, 11, 10), calendar: cal)     // already reached: not again
        XCTAssertEqual(s.sessionSummary(seconds: 10 * 60, now: date(7, 11, 10), calendar: cal),
                       "Focused 10 min · 2-day streak")
    }

    func testUninstallIsNotALink() {
        XCTAssertNil(Command(url: URL(string: "pixelfocus://uninstall")!))
        XCTAssertNil(Command(url: URL(string: "pixelfocus:uninstall")!))
        XCTAssertEqual(Command(arguments: ["uninstall"]), .uninstall)   // the CLI keeps it
        XCTAssertEqual(Command(url: URL(string: "pixelfocus://quit")!), .quit)
    }

    func testStatsCommand() {
        XCTAssertEqual(Command(arguments: ["stats"]), .stats)
        XCTAssertEqual(Command(arguments: ["streak"]), .stats)
        XCTAssertEqual(Command(url: URL(string: "pixelfocus://stats")!), .stats)
        XCTAssertEqual(Command(arguments: [Command.stats.wireValue]), .stats)
    }
}
