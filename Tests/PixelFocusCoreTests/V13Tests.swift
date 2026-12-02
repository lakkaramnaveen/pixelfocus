import XCTest
@testable import PixelFocusCore

final class CommandTests: XCTestCase {
    func testCLIForms() {
        XCTAssertEqual(Command(arguments: ["on"]), .on)
        XCTAssertEqual(Command(arguments: ["TOGGLE"]), .toggle)
        XCTAssertEqual(Command(arguments: ["darkness", "80"]), .darkness(0.8))
        XCTAssertEqual(Command(arguments: ["darkness", "0.9"]), .darkness(0.9))
        XCTAssertNil(Command(arguments: ["darkness", "20"]), "out of range is rejected, not clamped")
        XCTAssertNil(Command(arguments: ["darkness"]))
        XCTAssertNil(Command(arguments: ["bogus"]))
        XCTAssertNil(Command(arguments: []))
    }

    func testURLForms() {
        XCTAssertEqual(Command(url: URL(string: "pixelfocus://on")!), .on)
        XCTAssertEqual(Command(url: URL(string: "pixelfocus://crop")!), .crop)
        XCTAssertEqual(Command(url: URL(string: "pixelfocus://darkness?value=75")!), .darkness(0.75))
        XCTAssertEqual(Command(url: URL(string: "pixelfocus:toggle")!), .toggle)
        XCTAssertEqual(Command(url: URL(string: "PixelFocus://ON")!), .on)
        XCTAssertEqual(Command(url: URL(string: "pixelfocus:darkness?value=90")!), .darkness(0.9))
        XCTAssertEqual(Command(url: URL(string: "pixelfocus://crop/")!), .crop)
        XCTAssertNil(Command(url: URL(string: "https://on")!))
        XCTAssertNil(Command(url: URL(string: "pixelfocus://nope")!))
    }

    func testAutoVideo() {
        XCTAssertEqual(Command(arguments: ["auto-video", "always"]), .autoVideo(.always))
        XCTAssertEqual(Command(arguments: ["auto-video", "battery"]), .autoVideo(.onBattery))
        XCTAssertEqual(Command(url: URL(string: "pixelfocus://auto-video?value=off")!), .autoVideo(.off))
        XCTAssertNil(Command(arguments: ["auto-video", "sometimes"]))
    }

    func testWireRoundTrip() {
        for c in [Command.on, .pin, .measure, .darkness(0.85), .autoVideo(.onBattery), .autoVideo(.always)] {
            XCTAssertEqual(Command(arguments: [c.wireValue]), c)
        }
    }
}

final class BatteryTests: XCTestCase {
    func testParsesUnsignedNegativeAmperage() {
        // Real values from a 16" MacBook Pro: -2627 mA printed as unsigned by ioreg.
        let r = BatteryReading.parse([
            "Voltage": 11504, "InstantAmperage": UInt64(18446744073709548989),
            "ExternalConnected": false, "AppleRawCurrentCapacity": 5000,
        ])!
        XCTAssertEqual(r.watts, 2627 * 11.504 / 1000, accuracy: 0.001)   // ≈ 30.2 W
        XCTAssertTrue(r.onBattery)
        XCTAssertEqual(r.remainingWh, 5000 * 11.504 / 1000, accuracy: 0.001)
    }

    func testChargingReportsZeroDraw() {
        let r = BatteryReading.parse(["Voltage": 12000, "InstantAmperage": 1500, "ExternalConnected": true])!
        XCTAssertEqual(r.watts, 0)
        XCTAssertFalse(r.onBattery)
    }

    func testNoBattery() {
        XCTAssertNil(BatteryReading.parse([:]))
    }
}

final class SavingsTests: XCTestCase {
    func testMeasureNormalizesByCoverage() {
        let w = SavingsModel.measure(onSamples: [20, 20, 20], offSamples: [24, 24, 24], coverage: 0.5)
        XCTAssertEqual(w, 8)   // 4 W saved at half coverage → 8 W at full
    }

    func testMeasureRejectsBadData() {
        XCTAssertNil(SavingsModel.measure(onSamples: [1, 2], offSamples: [3, 4, 5], coverage: 0.5))
        XCTAssertNil(SavingsModel.measure(onSamples: [1, 2, 3], offSamples: [3, 4, 5], coverage: 0.01))
        XCTAssertEqual(SavingsModel.measure(onSamples: [25, 25, 25], offSamples: [24, 24, 24], coverage: 1), 0,
                       "noise that suggests negative savings is floored at 0")
    }

    func testRunningAverageAndEstimate() {
        var m = SavingsModel()
        XCTAssertNil(m.estimatedSavings(coverage: 0.5))
        m.record(wattsPerFullCoverage: 6)
        m.record(wattsPerFullCoverage: 10)
        XCTAssertEqual(m.wattsPerFullCoverage, 8)
        XCTAssertEqual(m.estimatedSavings(coverage: 0.75), 6)
        XCTAssertEqual(m.estimatedSavings(coverage: 2), 8, "coverage clamped to 1")
    }

    var utc: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }
    func date(_ s: String) -> Date { ISO8601DateFormatter().date(from: s)! }

    func testDailyAccumulationAndCodable() throws {
        var m = SavingsModel()
        let t = date("2026-11-30T14:10:00Z")
        m.addSaved(watts: 4, seconds: 1800, at: t, calendar: utc)
        m.addSaved(watts: 4, seconds: 1800, at: t, calendar: utc)
        m.addSaved(watts: -1, seconds: 100, at: t, calendar: utc)
        XCTAssertEqual(m.savedWh(day: "2026-11-30"), 4, accuracy: 1e-9)
        XCTAssertEqual(m.savedThisHour(now: t, calendar: utc), 4, accuracy: 1e-9)
        XCTAssertEqual(m.totalSavedWh, 4, accuracy: 1e-9)
        let back = try JSONDecoder().decode(SavingsModel.self, from: JSONEncoder().encode(m))
        XCTAssertEqual(back, m)
    }

    func testTimeWindows() {
        var m = SavingsModel()
        m.addSaved(watts: 1, seconds: 3600, at: date("2025-12-31T23:30:00Z"), calendar: utc)  // last year
        m.addSaved(watts: 2, seconds: 3600, at: date("2026-11-20T10:00:00Z"), calendar: utc)  // 10 days ago
        m.addSaved(watts: 3, seconds: 3600, at: date("2026-11-28T10:00:00Z"), calendar: utc)  // 2 days ago
        m.addSaved(watts: 4, seconds: 3600, at: date("2026-11-30T09:00:00Z"), calendar: utc)  // today, earlier hour
        m.addSaved(watts: 5, seconds: 3600, at: date("2026-11-30T14:05:00Z"), calendar: utc)  // this hour
        let now = date("2026-11-30T14:50:00Z")
        XCTAssertEqual(m.savedThisHour(now: now, calendar: utc), 5, accuracy: 1e-9)
        XCTAssertEqual(m.savedWh(lastDays: 1, now: now, calendar: utc), 9, accuracy: 1e-9)
        XCTAssertEqual(m.savedWh(lastDays: 7, now: now, calendar: utc), 12, accuracy: 1e-9)
        XCTAssertEqual(m.savedWh(lastDays: 30, now: now, calendar: utc), 14, accuracy: 1e-9)
        XCTAssertEqual(m.savedThisYear(now: now, calendar: utc), 14, accuracy: 1e-9)
        XCTAssertEqual(m.totalSavedWh, 15, accuracy: 1e-9)
    }

    func testHistoryIsBoundedButLifetimeIsNot() {
        var m = SavingsModel()
        let start = date("2024-01-01T12:00:00Z")
        for d in 0..<(SavingsModel.keepDays + 20) {
            m.addSaved(watts: 1, seconds: 3600, at: start.addingTimeInterval(Double(d) * 86400), calendar: utc)
        }
        XCTAssertEqual(m.savedWhByDay.count, SavingsModel.keepDays)
        XCTAssertNil(m.savedWhByDay["2024-01-01"], "oldest days dropped first")
        XCTAssertLessThanOrEqual(m.savedWhByHour.count, SavingsModel.keepHours)
        XCTAssertEqual(m.totalSavedWh, Double(SavingsModel.keepDays + 20), accuracy: 1e-6)
    }

    func testDecodesOldFormat() throws {
        // v1.3–1.6 stored only per-day totals.
        let old = #"{"calibrations":1,"wattsPerFullCoverage":5,"savedWhByDay":{"2026-11-29":2.5,"2026-11-30":1}}"#
        let m = try JSONDecoder().decode(SavingsModel.self, from: Data(old.utf8))
        XCTAssertEqual(m.totalSavedWh, 3.5, accuracy: 1e-9)
        XCTAssertEqual(m.wattsPerFullCoverage, 5)
        XCTAssertTrue(m.savedWhByHour.isEmpty)
    }

    func testEnergyFormat() {
        XCTAssertEqual(EnergyFormat.format(0.35), "350 mWh")
        XCTAssertEqual(EnergyFormat.format(4.24), "4.2 Wh")
        XCTAssertEqual(EnergyFormat.format(38.4), "38 Wh")
        XCTAssertEqual(EnergyFormat.format(1250), "1.25 kWh")
        XCTAssertEqual(EnergyFormat.format(-1), "0 mWh")
        XCTAssertEqual(EnergyFormat.charges(7, fullChargeWh: 70), "≈ 10% of a full charge")
        XCTAssertEqual(EnergyFormat.charges(140, fullChargeWh: 70), "≈ 2.0 full charges")
        XCTAssertNil(EnergyFormat.charges(7, fullChargeWh: nil))
    }

    func testExtraMinutes() {
        // 60 Wh at 20 W = 180 min; at 24 W = 150 min → +30 min.
        XCTAssertEqual(SavingsModel.extraMinutes(remainingWh: 60, drawWatts: 20, savedWatts: 4)!, 30, accuracy: 1e-9)
        XCTAssertNil(SavingsModel.extraMinutes(remainingWh: 60, drawWatts: 0, savedWatts: 4))
    }

    func testCoverage() {
        let screen = CGRect(x: 0, y: 0, width: 100, height: 100)
        let rects = MaskLayout.rects(screens: [ScreenInfo(frame: screen, menuBarHeight: 0)],
                                     hole: CGRect(x: 0, y: 0, width: 50, height: 100), keepMenuBar: false)
        XCTAssertEqual(MaskLayout.coverage(of: rects, on: screen), 0.5, accuracy: 1e-9)
        XCTAssertEqual(MaskLayout.coverage(of: [], on: screen), 0)
    }
}

final class AutomationTests: XCTestCase {
    func testMediaAssertionFiltering() {
        let pids = MediaAssertions.displaySleepPIDs([
            10: [["AssertType": "PreventUserIdleDisplaySleep", "AssertName": "Video Wake Lock"]],
            20: [["AssertType": "PreventUserIdleSystemSleep"]],     // keeps Mac awake, not the display
            30: [["AssertType": "NoDisplaySleepAssertion"]],
        ])
        XCTAssertEqual(pids, [10, 30])
    }

    func testVideoStartsAfterDelayAndStopsAfterGrace() {
        var p = AutomationPolicy(videoMode: .onBattery, onBatteryAuto: false)
        var (a, recheck) = p.evaluate(videoPID: 7, onBattery: true, isEnabled: false, now: 0)
        XCTAssertEqual(a, AutomationAction.none)
        XCTAssertEqual(recheck, 2)
        (a, _) = p.evaluate(videoPID: 7, onBattery: true, isEnabled: false, now: 2)
        XCTAssertEqual(a, .enableForVideo(pid: 7))

        // Paused briefly (next episode loading): stays on.
        (a, recheck) = p.evaluate(videoPID: nil, onBattery: true, isEnabled: true, now: 10)
        XCTAssertEqual(a, AutomationAction.none)
        XCTAssertEqual(recheck, 30)
        (a, _) = p.evaluate(videoPID: 7, onBattery: true, isEnabled: true, now: 15)
        XCTAssertEqual(a, AutomationAction.none)

        // Stopped for good.
        _ = p.evaluate(videoPID: nil, onBattery: true, isEnabled: true, now: 100)
        (a, _) = p.evaluate(videoPID: nil, onBattery: true, isEnabled: true, now: 121)
        XCTAssertEqual(a, .disable)
    }

    func testOnBatteryModeIgnoresVideoOnAC() {
        var p = AutomationPolicy(videoMode: .onBattery, onBatteryAuto: false)
        _ = p.evaluate(videoPID: 7, onBattery: false, isEnabled: false, now: 0)
        XCTAssertEqual(p.evaluate(videoPID: 7, onBattery: false, isEnabled: false, now: 5).0, AutomationAction.none)
        var always = AutomationPolicy(videoMode: .always, onBatteryAuto: false)
        _ = always.evaluate(videoPID: 7, onBattery: false, isEnabled: false, now: 0)
        XCTAssertEqual(always.evaluate(videoPID: 7, onBattery: false, isEnabled: false, now: 5).0, .enableForVideo(pid: 7))
    }

    func testPluggingInEndsVideoSessionInBatteryMode() {
        var p = AutomationPolicy(videoMode: .onBattery, onBatteryAuto: false)
        _ = p.evaluate(videoPID: 7, onBattery: true, isEnabled: false, now: 0)
        _ = p.evaluate(videoPID: 7, onBattery: true, isEnabled: false, now: 3)
        XCTAssertEqual(p.evaluate(videoPID: 7, onBattery: false, isEnabled: true, now: 4).0, .disable)
    }

    func testUserTurningOffSnoozesUntilVideoEnds() {
        var p = AutomationPolicy(videoMode: .always, onBatteryAuto: false)
        _ = p.evaluate(videoPID: 7, onBattery: true, isEnabled: false, now: 0)
        XCTAssertEqual(p.evaluate(videoPID: 7, onBattery: true, isEnabled: false, now: 3).0, .enableForVideo(pid: 7))
        p.userSetEnabled(false, onBattery: true)
        XCTAssertEqual(p.evaluate(videoPID: 7, onBattery: true, isEnabled: false, now: 10).0, AutomationAction.none,
                       "must not fight the user")
        // Video ends (past grace), then a new one starts → automation resumes.
        _ = p.evaluate(videoPID: nil, onBattery: true, isEnabled: false, now: 20)
        _ = p.evaluate(videoPID: nil, onBattery: true, isEnabled: false, now: 41)
        _ = p.evaluate(videoPID: 9, onBattery: true, isEnabled: false, now: 50)
        XCTAssertEqual(p.evaluate(videoPID: 9, onBattery: true, isEnabled: false, now: 53).0, .enableForVideo(pid: 9))
    }

    func testSnoozeClearsForNextVideoWithoutIntermediateCheck() {
        var p = AutomationPolicy(videoMode: .always, onBatteryAuto: false)
        _ = p.evaluate(videoPID: 7, onBattery: true, isEnabled: false, now: 0)
        _ = p.evaluate(videoPID: 7, onBattery: true, isEnabled: false, now: 3)
        p.userSetEnabled(false, onBattery: true)
        _ = p.evaluate(videoPID: nil, onBattery: true, isEnabled: false, now: 20)  // video ends; nobody rechecks
        _ = p.evaluate(videoPID: 7, onBattery: true, isEnabled: false, now: 300)   // next video, much later
        XCTAssertEqual(p.evaluate(videoPID: 7, onBattery: true, isEnabled: false, now: 303).0, .enableForVideo(pid: 7))
    }

    func testSnoozeHoldsAcrossShortPause() {
        var p = AutomationPolicy(videoMode: .always, onBatteryAuto: false)
        _ = p.evaluate(videoPID: 7, onBattery: true, isEnabled: false, now: 0)
        _ = p.evaluate(videoPID: 7, onBattery: true, isEnabled: false, now: 3)
        p.userSetEnabled(false, onBattery: true)
        _ = p.evaluate(videoPID: nil, onBattery: true, isEnabled: false, now: 10)
        _ = p.evaluate(videoPID: 7, onBattery: true, isEnabled: false, now: 15)    // resumed after 5 s
        XCTAssertEqual(p.evaluate(videoPID: 7, onBattery: true, isEnabled: false, now: 20).0, AutomationAction.none)
    }

    func testManualEnableIsNeverUndone() {
        var p = AutomationPolicy(videoMode: .always, onBatteryAuto: true)
        p.userSetEnabled(true, onBattery: false)
        XCTAssertEqual(p.evaluate(videoPID: nil, onBattery: false, isEnabled: true, now: 0).0, AutomationAction.none)
        XCTAssertNil(p.reason)
    }

    func testBatteryAutoAndSnooze() {
        var p = AutomationPolicy(videoMode: .off, onBatteryAuto: true)
        XCTAssertEqual(p.evaluate(videoPID: nil, onBattery: true, isEnabled: false, now: 0).0, .enableForBattery)
        p.userSetEnabled(false, onBattery: true)
        XCTAssertEqual(p.evaluate(videoPID: nil, onBattery: true, isEnabled: false, now: 1).0, AutomationAction.none)
        _ = p.evaluate(videoPID: nil, onBattery: false, isEnabled: false, now: 2)          // plugged in: snooze clears
        XCTAssertEqual(p.evaluate(videoPID: nil, onBattery: true, isEnabled: false, now: 3).0, .enableForBattery)
        XCTAssertEqual(p.evaluate(videoPID: nil, onBattery: false, isEnabled: true, now: 4).0, .disable)
    }

    func testVideoEndingHandsOverToBatteryAuto() {
        var p = AutomationPolicy(videoMode: .always, onBatteryAuto: true)
        _ = p.evaluate(videoPID: 7, onBattery: false, isEnabled: false, now: 0)
        _ = p.evaluate(videoPID: 7, onBattery: false, isEnabled: false, now: 3)
        _ = p.evaluate(videoPID: nil, onBattery: true, isEnabled: true, now: 10)
        XCTAssertEqual(p.evaluate(videoPID: nil, onBattery: true, isEnabled: true, now: 31).0, AutomationAction.none,
                       "still on battery: stay on under battery automation")
        XCTAssertEqual(p.reason, .battery)
    }

    func testExternalDisableClearsReason() {
        var p = AutomationPolicy(videoMode: .always, onBatteryAuto: false)
        _ = p.evaluate(videoPID: 7, onBattery: true, isEnabled: false, now: 0)
        _ = p.evaluate(videoPID: 7, onBattery: true, isEnabled: false, now: 3)
        _ = p.evaluate(videoPID: 7, onBattery: true, isEnabled: false, now: 4)   // turned off elsewhere
        // Re-enables immediately since it wasn't a user snooze; reason re-established.
        XCTAssertEqual(p.reason, .video(7))
    }
}
