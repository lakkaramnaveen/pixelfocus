import XCTest
@testable import PixelFocusCore

/// Stored history is keyed by Gregorian day in the user's time zone, whatever calendar the system uses.
final class DayKeysTests: XCTestCase {
    let tz = TimeZone(identifier: "Asia/Shanghai")!
    var gregorian: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = tz; return c }
    var chinese: Calendar { var c = Calendar(identifier: .chinese); c.timeZone = tz; return c }
    var japanese: Calendar { var c = Calendar(identifier: .japanese); c.timeZone = TimeZone(identifier: "Asia/Tokyo")!; return c }

    func noon(_ y: Int, _ m: Int, _ d: Int, _ cal: Calendar? = nil) -> Date {
        (cal ?? gregorian).date(from: DateComponents(year: y, month: m, day: d, hour: 12))!
    }

    /// The bug: in the Chinese calendar 2025-06-30 (6th month) and 2025-07-30 (leap 6th month)
    /// are both "month 6, day 6", so the old keys merged two different days.
    func testChineseLeapMonthCollidedInSystemCalendarKeys() {
        let a = noon(2025, 6, 30), b = noon(2025, 7, 30)
        XCTAssertEqual(DayKeys.day(a, calendar: chinese), DayKeys.day(b, calendar: chinese), "the old scheme's collision")
        XCTAssertNotEqual(DayKeys.day(a, calendar: gregorian), DayKeys.day(b, calendar: gregorian))
        XCTAssertEqual(DayKeys.day(b, calendar: gregorian), "2025-07-30")
    }

    /// The bug: after a Japanese era change the year restarts at 1, so the text-sorted trimming
    /// kept the old era's days and dropped the new ones. Gregorian keys keep sorting by date.
    func testKeysSortChronologicallyAcrossAJapaneseEraChange() {
        let heisei = DayKeys.day(noon(2019, 4, 30), calendar: japanese)
        let reiwa = DayKeys.day(noon(2019, 5, 1), calendar: japanese)
        XCTAssertGreaterThan(heisei, reiwa, "the old scheme: the newer day sorted first")
        XCTAssertLessThan(DayKeys.day(noon(2019, 4, 30)), DayKeys.day(noon(2019, 5, 1)))
    }

    func testStatsTrimKeepsTheNewestDaysAcrossAYearRestart() {
        var s = FocusStats()
        // A year of daily focus spanning a Japanese era change, recorded with the default calendar.
        let start = noon(2018, 12, 1)
        for i in 0..<(FocusStats.keepDays + 60) {
            let d = start.addingTimeInterval(Double(i) * 86_400)
            s.record(from: d, to: d.addingTimeInterval(30 * 60))
        }
        let last = start.addingTimeInterval(Double(FocusStats.keepDays + 59) * 86_400)
        XCTAssertEqual(s.seconds(on: last), 30 * 60, "the newest day is kept")
        XCTAssertEqual(s.seconds(on: start), 0, "the oldest days are the ones trimmed")
    }

    func testSavingsTrimKeepsTheNewestDays() {
        var m = SavingsModel()
        let start = noon(2018, 1, 1)
        for i in 0..<(SavingsModel.keepDays + 30) {
            m.addSaved(watts: 1, seconds: 3600, at: start.addingTimeInterval(Double(i) * 86_400))
        }
        let last = start.addingTimeInterval(Double(SavingsModel.keepDays + 29) * 86_400)
        XCTAssertEqual(m.savedWh(day: SavingsModel.dayKey(last)), 1, accuracy: 1e-9)
        XCTAssertEqual(m.savedWh(day: SavingsModel.dayKey(start)), 0)
    }

    // MARK: - Converting data saved with system-calendar keys

    func testGregorianDataIsUnchanged() {
        let v = ["2026-12-08": 100.0, "2026-12-08T14": 5.0]
        XCTAssertEqual(DayKeys.convert(v, from: gregorian, to: gregorian), v)
    }

    func testJapaneseKeysAreConverted() {
        let v = ["0031-04-30": 60.0, "0001-05-01": 120.0, "0001-05-01T09": 7.0]   // Heisei 31 / Reiwa 1
        // Old keys stored no era: the current one is assumed, so only same-era days convert exactly.
        let out = DayKeys.convert(v, from: japanese, to: gregorian)
        XCTAssertEqual(out["2019-05-01"], 120)
        XCTAssertEqual(out.keys.filter { $0.hasPrefix("2019-05-01T") }.count, 1)
        XCTAssertEqual(out.values.reduce(0, +), 187, "nothing lost")
    }

    func testUnreadableKeysAreDropped() {
        let out = DayKeys.convert(["garbage": 1, "2026-12": 2, "0042-06-07Tx": 3], from: chinese, to: gregorian)
        XCTAssertTrue(out.isEmpty)
    }

    func testLegacyStatsAreConvertedOnce() throws {
        let legacy = #"{"days":{"0042-06-07":1800}}"#.data(using: .utf8)!   // Chinese calendar, 2025-07-01
        var s = try JSONDecoder().decode(FocusStats.self, from: legacy)
        XCTAssertNil(s.keyCalendar)
        s.convertLegacyKeys(from: chinese)
        XCTAssertEqual(s.keyCalendar, DayKeys.marker)
        XCTAssertEqual(Array(s.days.keys), ["2025-07-01"])
        s.convertLegacyKeys(from: chinese)   // already converted: no-op
        XCTAssertEqual(Array(s.days.keys), ["2025-07-01"])
        // Round trip keeps the marker, so the next launch doesn't convert again.
        let again = try JSONDecoder().decode(FocusStats.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(again.keyCalendar, DayKeys.marker)
    }

    func testLegacyStatsFromAGregorianSystemKeepTheirKeys() throws {
        let legacy = #"{"days":{"2026-12-08":1800}}"#.data(using: .utf8)!
        var s = try JSONDecoder().decode(FocusStats.self, from: legacy)
        s.convertLegacyKeys(from: gregorian)
        XCTAssertEqual(s.days, ["2026-12-08": 1800])
    }

    func testLegacySavingsAreConvertedOnce() throws {
        let legacy = #"{"savedWhByDay":{"0042-06-07":2},"savedWhByHour":{"0042-06-07T10":2},"lifetimeWh":2}"#.data(using: .utf8)!
        var m = try JSONDecoder().decode(SavingsModel.self, from: legacy)
        XCTAssertNil(m.keyCalendar)
        m.convertLegacyKeys(from: chinese)
        XCTAssertEqual(m.savedWh(day: "2025-07-01"), 2)
        XCTAssertEqual(m.savedWhByHour.keys.first?.hasPrefix("2025-07-01T"), true)
        XCTAssertEqual(m.totalSavedWh, 2)
        let again = try JSONDecoder().decode(SavingsModel.self, from: JSONEncoder().encode(m))
        XCTAssertEqual(again.keyCalendar, DayKeys.marker)
    }

    func testNewModelsAreMarkedGregorian() {
        XCTAssertEqual(FocusStats().keyCalendar, DayKeys.marker)
        XCTAssertEqual(SavingsModel().keyCalendar, DayKeys.marker)
    }
}
