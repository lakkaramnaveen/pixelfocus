import XCTest
@testable import PixelFocusCore

final class BatteryThresholdTests: XCTestCase {
    private func policy(_ threshold: Int) -> AutomationPolicy {
        var p = AutomationPolicy(videoMode: .off, onBatteryAuto: true)
        p.batteryThreshold = threshold
        return p
    }

    func testAnyLevelTurnsOnAtUnplug() {
        var p = policy(0)
        XCTAssertEqual(p.evaluate(videoPID: nil, onBattery: true, isEnabled: false, now: 0, batteryPercent: 95).0, .enableForBattery)
    }

    func testWaitsForTheThreshold() {
        var p = policy(40)
        XCTAssertEqual(p.evaluate(videoPID: nil, onBattery: true, isEnabled: false, now: 0, batteryPercent: 95).0, .none)
        XCTAssertEqual(p.evaluate(videoPID: nil, onBattery: true, isEnabled: false, now: 60, batteryPercent: 41).0, .none)
        XCTAssertEqual(p.evaluate(videoPID: nil, onBattery: true, isEnabled: false, now: 120, batteryPercent: 40).0, .enableForBattery)
        // Stays on while on battery; off when plugged in.
        XCTAssertEqual(p.evaluate(videoPID: nil, onBattery: true, isEnabled: true, now: 180, batteryPercent: 39).0, .none)
        XCTAssertEqual(p.evaluate(videoPID: nil, onBattery: false, isEnabled: true, now: 240, batteryPercent: 39).0, .disable)
    }

    func testPluggedInNeverTriggers() {
        var p = policy(40)
        XCTAssertEqual(p.evaluate(videoPID: nil, onBattery: false, isEnabled: false, now: 0, batteryPercent: 10).0, .none)
    }

    func testUnknownChargeDoesNotBlock() {
        var p = policy(40)
        XCTAssertEqual(p.evaluate(videoPID: nil, onBattery: true, isEnabled: false, now: 0, batteryPercent: nil).0, .enableForBattery)
    }

    func testUserSnoozeStillWins() {
        var p = policy(40)
        _ = p.evaluate(videoPID: nil, onBattery: true, isEnabled: false, now: 0, batteryPercent: 30)
        p.userSetEnabled(false, onBattery: true)
        XCTAssertEqual(p.evaluate(videoPID: nil, onBattery: true, isEnabled: false, now: 60, batteryPercent: 25).0, .none)
    }

    func testVideoEndingAboveThresholdTurnsOff() {
        var p = AutomationPolicy(videoMode: .always, onBatteryAuto: true)
        p.batteryThreshold = 40
        _ = p.evaluate(videoPID: 5, onBattery: true, isEnabled: false, now: 0, batteryPercent: 80)
        XCTAssertEqual(p.evaluate(videoPID: 5, onBattery: true, isEnabled: false, now: 3, batteryPercent: 80).0, .enableForVideo(pid: 5))
        _ = p.evaluate(videoPID: nil, onBattery: true, isEnabled: true, now: 10, batteryPercent: 80)
        // Video gone for the grace period while the battery is still above 40%: off, not handed to battery.
        XCTAssertEqual(p.evaluate(videoPID: nil, onBattery: true, isEnabled: true, now: 31, batteryPercent: 80).0, .disable)
    }
}
