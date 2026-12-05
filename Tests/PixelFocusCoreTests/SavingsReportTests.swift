import XCTest
@testable import PixelFocusCore

final class SavingsReportTests: XCTestCase {
    private let cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()

    func testUncalibratedSaysHowToMeasure() {
        let lines = SavingsModel().reportLines(now: Date(), currentWatts: nil, fullChargeWh: 70, calendar: cal)
        XCTAssertEqual(lines.count, 1)
        XCTAssertTrue(lines[0].contains("Measure Power Savings"))
    }

    func testTotalsAndLiveSaving() {
        var m = SavingsModel()
        m.record(wattsPerFullCoverage: 4)
        let now = Date(timeIntervalSince1970: 1_780_000_000)
        m.addSaved(watts: 3, seconds: 3600, at: now, calendar: cal)                        // 3 Wh today
        m.addSaved(watts: 6, seconds: 3600, at: now.addingTimeInterval(-3 * 86400), calendar: cal)   // 6 Wh 3 days ago
        let text = m.reportLines(now: now, currentWatts: 2.5, fullChargeWh: 60, calendar: cal).joined(separator: "\n")
        XCTAssertTrue(text.contains("Now             saving 2.5 W"))
        XCTAssertTrue(text.contains("Today           3.0 Wh (≈ 5% of a full charge)"))
        XCTAssertTrue(text.contains("Last 7 days     9.0 Wh"))
        XCTAssertTrue(text.contains("All time        9.0 Wh"))
    }

    func testNoLiveLineWhenOffAndNoBattery() {
        var m = SavingsModel()
        m.record(wattsPerFullCoverage: 4)
        let lines = m.reportLines(now: Date(), currentWatts: nil, fullChargeWh: nil, calendar: cal)
        XCTAssertFalse(lines.contains { $0.hasPrefix("Now") || $0.contains("charge") })
        XCTAssertEqual(lines.count, 4)
    }

    func testSavingsCommand() {
        XCTAssertEqual(Command(arguments: ["savings"]), .savings)
        XCTAssertEqual(Command(arguments: ["energy"]), .savings)
        XCTAssertEqual(Command(arguments: [Command.savings.wireValue]), .savings)
    }

    func testDailySeriesFillsGaps() {
        var m = SavingsModel()
        m.record(wattsPerFullCoverage: 4)
        let now = Date(timeIntervalSince1970: 1_780_000_000)
        m.addSaved(watts: 3, seconds: 3600, at: now, calendar: cal)
        m.addSaved(watts: 6, seconds: 3600, at: now.addingTimeInterval(-3 * 86400), calendar: cal)
        let series = m.dailySeries(days: 30, now: now, calendar: cal)
        XCTAssertEqual(series.count, 30)
        XCTAssertEqual(series.last?.wh, 3)
        XCTAssertEqual(series[26].wh, 6)
        XCTAssertEqual(series.filter { $0.wh == 0 }.count, 28)
        XCTAssertEqual(series.last?.day, cal.startOfDay(for: now))
        XCTAssertTrue(zip(series, series.dropFirst()).allSatisfy { $0.day < $1.day })
        XCTAssertTrue(m.dailySeries(days: 0, now: now, calendar: cal).isEmpty)
    }
}
