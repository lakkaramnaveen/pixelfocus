import XCTest
@testable import PixelFocusCore

final class FocusTimerTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 1_000_000)

    // MARK: - Parsing

    func testOnAloneIsUntimed() {
        XCTAssertEqual(Command(arguments: ["on"]), .on)
        XCTAssertEqual(Command(arguments: ["on:"]), .on)
        XCTAssertEqual(Command(url: URL(string: "pixelfocus://on")!), .on)
        XCTAssertEqual(Command(url: URL(string: "pixelfocus://on?value=")!), .on)
        XCTAssertEqual(Command(url: URL(string: "pixelfocus:on")!), .on)
    }

    func testTimedOnFromEveryEntryPoint() {
        XCTAssertEqual(Command(arguments: ["on", "25"]), .onFor(minutes: 25))
        XCTAssertEqual(Command(arguments: ["ON", "25"]), .onFor(minutes: 25))
        XCTAssertEqual(Command(arguments: ["on:25"]), .onFor(minutes: 25))
        XCTAssertEqual(Command(url: URL(string: "pixelfocus://on?value=50")!), .onFor(minutes: 50))
        XCTAssertEqual(Command(url: URL(string: "pixelfocus:on?value=90")!), .onFor(minutes: 90))
    }

    func testLengthForms() {
        XCTAssertEqual(FocusTimer.parseMinutes("25"), 25)
        XCTAssertEqual(FocusTimer.parseMinutes("25m"), 25)
        XCTAssertEqual(FocusTimer.parseMinutes("25min"), 25)
        XCTAssertEqual(FocusTimer.parseMinutes("25mins"), 25)
        XCTAssertEqual(FocusTimer.parseMinutes(" 25 "), 25)
        XCTAssertEqual(FocusTimer.parseMinutes("1h"), 60)
        XCTAssertEqual(FocusTimer.parseMinutes("12h"), 720)
        XCTAssertEqual(FocusTimer.parseMinutes("1"), 1)
        XCTAssertEqual(FocusTimer.parseMinutes("720"), 720)
    }

    func testRejectsBadLengthsInsteadOfClamping() {
        for bad in ["0", "721", "13h", "0h", "-5", "+5", "2.5", "abc", "m", "h", "", "25s", "1h30m",
                    "99999999999999999999", "２５", "nan", "inf"] {
            XCTAssertNil(FocusTimer.parseMinutes(bad), bad)
            if !bad.isEmpty { XCTAssertNil(Command(arguments: ["on", bad]), bad) }   // "on" + "" is plain on
        }
        XCTAssertNil(Command(url: URL(string: "pixelfocus://on?value=0")!))
        XCTAssertNil(Command(arguments: ["on:abc"]))
    }

    func testWireRoundTrip() {
        for m in [1, 25, 50, 90, 720] {
            let c = Command.onFor(minutes: m)
            XCTAssertEqual(c.wireValue, "on:\(m)")
            XCTAssertEqual(Command(arguments: [c.wireValue]), c)
        }
        XCTAssertEqual(Command(arguments: [Command.on.wireValue]), .on)
    }

    // MARK: - Timing

    func testTiming() {
        let t = FocusTimer(minutes: 25, from: t0)
        XCTAssertEqual(t.endsAt, t0.addingTimeInterval(25 * 60))
        XCTAssertFalse(t.isExpired(at: t0.addingTimeInterval(25 * 60 - 1)))
        XCTAssertTrue(t.isExpired(at: t0.addingTimeInterval(25 * 60)))
        XCTAssertEqual(t.remaining(at: t0.addingTimeInterval(60)), 24 * 60)
        XCTAssertEqual(t.remaining(at: t0.addingTimeInterval(99_999)), 0)   // never negative
    }

    func testRemainingText() {
        let t = FocusTimer(minutes: 90, from: t0)
        XCTAssertEqual(t.remainingText(at: t0), "1 h 30 min left")
        XCTAssertEqual(t.remainingText(at: t0.addingTimeInterval(78 * 60)), "12 min left")
        XCTAssertEqual(t.remainingText(at: t0.addingTimeInterval(90 * 60 - 30)), "< 1 min left")
        XCTAssertEqual(t.remainingText(at: t0.addingTimeInterval(90 * 60 - 61)), "2 min left")   // rounds up
    }

    func testPlausibility() {
        XCTAssertTrue(FocusTimer(minutes: 720, from: t0).isPlausible(at: t0))
        XCTAssertTrue(FocusTimer(minutes: 1, from: t0).isPlausible(at: t0.addingTimeInterval(3600)))   // past is fine (expired)
        XCTAssertFalse(FocusTimer(minutes: 721, from: t0).isPlausible(at: t0))
        XCTAssertFalse(FocusTimer(endsAt: .distantFuture).isPlausible(at: t0))
    }

    // MARK: - Crash restore

    func testLegacyRecordWithoutTimerStillRestores() throws {
        // Written by 1.14.0 and earlier: no timerEndsAt key.
        let old = try XCTUnwrap(FocusSessionRecord(mode: .follow).encoded())
        let json = try XCTUnwrap(String(data: old, encoding: .utf8))
        XCTAssertFalse(json.contains("timerEndsAt"))
        let rec = try XCTUnwrap(FocusSessionRecord.decode(old))
        XCTAssertNil(rec.timerEndsAt)
        XCTAssertTrue(rec.shouldRestore(now: t0))
    }

    func testTimerSurvivesRoundTrip() throws {
        let end = t0.addingTimeInterval(25 * 60)
        let rec = FocusSessionRecord(mode: .pin(42), timerEndsAt: end)
        let back = try XCTUnwrap(FocusSessionRecord.decode(rec.encoded()))
        XCTAssertEqual(back, rec)
        XCTAssertEqual(back.timerEndsAt, end)
    }

    func testRestoreSkipsSessionsThatRanOut() {
        let rec = FocusSessionRecord(mode: .follow, timerEndsAt: t0.addingTimeInterval(25 * 60))
        XCTAssertTrue(rec.shouldRestore(now: t0.addingTimeInterval(10 * 60)))     // still running → restore
        XCTAssertFalse(rec.shouldRestore(now: t0.addingTimeInterval(25 * 60)))    // ran out while down → stay off
        XCTAssertFalse(rec.shouldRestore(now: t0.addingTimeInterval(86_400)))
    }

    /// The exact records scripts/scenarios.sh writes must decode, or its checks would pass for the wrong reason.
    func testScenarioRecordsDecode() throws {
        let expired = try XCTUnwrap(FocusSessionRecord.decode(Data(#"{"mode":{"follow":{}},"timerEndsAt":0}"#.utf8)))
        XCTAssertEqual(expired.mode, .follow)
        XCTAssertEqual(expired.timerEndsAt, Date(timeIntervalSinceReferenceDate: 0))
        XCTAssertFalse(expired.shouldRestore(now: t0))
        let absurd = try XCTUnwrap(FocusSessionRecord.decode(Data(#"{"mode":{"follow":{}},"timerEndsAt":1e300}"#.utf8)))
        XCTAssertFalse(absurd.shouldRestore(now: t0))
    }

    func testRestoreRejectsImplausibleTimer() {
        let rec = FocusSessionRecord(mode: .follow, timerEndsAt: t0.addingTimeInterval(30 * 86_400))
        XCTAssertFalse(rec.shouldRestore(now: t0))
    }

    func testCrashLoopGuardStillAppliesToTimedSessions() {
        var rec = FocusSessionRecord(mode: .follow, timerEndsAt: t0.addingTimeInterval(25 * 60))
        rec.restoredAt = t0
        XCTAssertFalse(rec.shouldRestore(now: t0.addingTimeInterval(30)))
        XCTAssertTrue(rec.shouldRestore(now: t0.addingTimeInterval(61)))
    }
}
