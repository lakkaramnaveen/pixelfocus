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
}
