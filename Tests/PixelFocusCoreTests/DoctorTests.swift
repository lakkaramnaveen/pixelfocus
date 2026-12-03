import XCTest
@testable import PixelFocusCore

final class DoctorTests: XCTestCase {
    private func base(running: Bool) -> DoctorReport {
        DoctorReport(version: "1.11.0", appPath: "/Applications/PixelFocus.app", signing: .adHoc,
                     macOS: "15.7", architecture: "arm64", running: running, openAtLogin: true, autoUpdateCheck: true)
    }

    func testNotRunningShowsWhatTheCLIKnows() {
        let text = base(running: false).lines().joined(separator: "\n")
        XCTAssertTrue(text.contains("Version         1.11.0 (arm64, macOS 15.7)"))
        XCTAssertTrue(text.contains("Running         no"))
        XCTAssertTrue(text.contains("→ Accessibility must be allowed again"))   // ad-hoc hint
        XCTAssertFalse(text.contains("Shortcuts"))
    }

    func testRunningWithProblemsGivesFixes() {
        var r = base(running: true)
        r.signing = .developerID(team: "ABCDE12345")
        r.accessibilityAllowed = false
        r.underLoginAgent = true
        r.shortcutConflicts = ["⌃⌥⌘B (Turn focus mode on/off)"]
        r.savingsCalibrated = false
        r.lastUpdateCheck = Date(timeIntervalSince1970: 0)
        r.updateAvailable = "1.12.0"
        let text = r.lines(now: Date(timeIntervalSince1970: 5 * 3600)).joined(separator: "\n")
        XCTAssertTrue(text.contains("Developer ID (team ABCDE12345)"))
        XCTAssertFalse(text.contains("must be allowed again"))
        XCTAssertTrue(text.contains("under the login agent"))
        XCTAssertTrue(text.contains("Accessibility   not allowed"))
        XCTAssertTrue(text.contains("taken by another app: ⌃⌥⌘B"))
        XCTAssertTrue(text.contains("Measure Power Savings"))
        XCTAssertTrue(text.contains("last 5 h ago"))
        XCTAssertTrue(text.contains("1.12.0 is available"))
    }

    func testHealthyHasNoFixes() {
        var r = base(running: true)
        r.signing = .appleDevelopment(team: "ABCDE12345")
        r.accessibilityAllowed = true
        r.savingsCalibrated = true
        XCTAssertFalse(r.lines().contains { $0.contains("→") })
    }

    func testDoctorCommand() {
        XCTAssertEqual(Command(arguments: ["doctor"]), .doctor)
        XCTAssertEqual(Command(arguments: [Command.doctor.wireValue]), .doctor)
    }
}
