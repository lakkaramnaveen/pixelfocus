import XCTest
@testable import PixelFocusCore

final class SessionRestoreTests: XCTestCase {
    func testEveryModeRoundTrips() {
        let r = CGRect(x: 1, y: 2, width: 300, height: 400)
        let modes: [FocusMode] = [
            .follow, .pin(7), .crop(anchor: nil, rect: r), .crop(anchor: 9, rect: r),
            .video(window: 3, rect: nil), .video(window: 3, rect: r),
            .multi([.window(1), .crop(anchor: 2, rect: r), .crop(anchor: nil, rect: r)]),
        ]
        for m in modes {
            let rec = FocusSessionRecord(mode: m)
            XCTAssertEqual(FocusSessionRecord.decode(rec.encoded()), rec, "\(m)")
        }
    }

    func testGarbageIsIgnored() {
        XCTAssertNil(FocusSessionRecord.decode(nil))
        XCTAssertNil(FocusSessionRecord.decode(Data("{\"mode\":42}".utf8)))
    }

    func testCrashLoopGuard() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        XCTAssertTrue(FocusSessionRecord(mode: .pin(1)).shouldRestore(now: now))
        XCTAssertFalse(FocusSessionRecord(mode: .pin(1), restoredAt: now.addingTimeInterval(-10)).shouldRestore(now: now))
        XCTAssertTrue(FocusSessionRecord(mode: .pin(1), restoredAt: now.addingTimeInterval(-600)).shouldRestore(now: now))
    }

    func testOffscreenFixedCropsDrop() {
        let main = CGRect(x: 0, y: 0, width: 1728, height: 1117)
        let gone = CGRect(x: 2000, y: 100, width: 400, height: 300)   // on an unplugged display
        let here = CGRect(x: 100, y: 100, width: 400, height: 300)
        XCTAssertNil(FocusMode.crop(anchor: nil, rect: here).droppingOffscreenCrops(screens: [main]))
        XCTAssertEqual(FocusMode.crop(anchor: nil, rect: gone).droppingOffscreenCrops(screens: [main]), .follow)
        XCTAssertNil(FocusMode.crop(anchor: 5, rect: gone).droppingOffscreenCrops(screens: [main]))   // anchored: relative rect
        XCTAssertEqual(FocusMode.multi([.window(1), .crop(anchor: nil, rect: gone)]).droppingOffscreenCrops(screens: [main]), .pin(1))
        XCTAssertEqual(FocusMode.multi([.crop(anchor: nil, rect: here), .crop(anchor: nil, rect: gone), .window(2)])
                        .droppingOffscreenCrops(screens: [main]),
                       .multi([.crop(anchor: nil, rect: here), .window(2)]))
        XCTAssertNil(FocusMode.pin(3).droppingOffscreenCrops(screens: [main]))
        XCTAssertNil(FocusMode.follow.droppingOffscreenCrops(screens: []))
        XCTAssertNil(FocusMode.crop(anchor: nil, rect: here).droppingOffscreenCrops(screens: []))
    }

    /// An update restarting within a minute of a crash restore used to come back off: the carried
    /// record's restore stamp read as a crash loop.
    func testDeliberateRestartDropsTheRestoreStamp() {
        let now = Date()
        let restored = FocusSessionRecord(mode: .follow, restoredAt: now.addingTimeInterval(-10),
                                          timerEndsAt: now.addingTimeInterval(600))
        XCTAssertFalse(restored.shouldRestore(now: now), "as carried before: refused")
        let carried = FocusSessionRecord.decode(FocusSessionRecord.forDeliberateRestart(restored.encoded()))
        XCTAssertNotNil(carried)
        XCTAssertNil(carried?.restoredAt)
        XCTAssertEqual(carried?.mode, .follow)
        XCTAssertEqual(carried?.timerEndsAt, restored.timerEndsAt, "a timed session keeps its end")
        XCTAssertEqual(carried?.shouldRestore(now: now), true)
    }

    func testDeliberateRestartWithoutARecord() {
        XCTAssertNil(FocusSessionRecord.forDeliberateRestart(nil))
        XCTAssertNil(FocusSessionRecord.forDeliberateRestart(Data("garbage".utf8)))
    }
}
