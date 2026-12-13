import XCTest
@testable import PixelFocusCore

final class PopupMotionTests: XCTestCase {
    func hole(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> Hole {
        Hole(rect: CGRect(x: x, y: y, width: w, height: h), isWindow: true)
    }

    /// Measured: an alert zooming in, two frames apart (osascript's `display alert`, macOS 27).
    func testAGrowingAlertIsLitAheadByItsLastStep() {
        let before = hole(800, 306, 128, 101), now = hole(793, 300, 142, 113)
        let lead = PopupMotion.leading([now], previous: [before])
        XCTAssertEqual(lead, [Hole(rect: now.rect.insetBy(dx: -7, dy: -7), isWindow: true)])
        // Its next frame (measured) is inside.
        XCTAssertTrue(lead[0].rect.contains(CGRect(x: 787, y: 295, width: 154, height: 122)))
    }

    func testNewAndSettledPopupsAreAsTheyAre() {
        let a = hole(100, 100, 300, 200), b = hole(900, 500, 200, 100)
        XCTAssertEqual(PopupMotion.leading([a, b], previous: [a]), [a, b])
        XCTAssertEqual(PopupMotion.leading([a], previous: []), [a])
    }

    func testTheLeadIsCapped() {
        let lead = PopupMotion.leading([hole(0, 0, 600, 400)], previous: [hole(250, 150, 100, 100)])
        XCTAssertEqual(lead[0].rect, CGRect(x: -40, y: -40, width: 680, height: 480))
    }

    func testAPopupJumpingElsewhereIsNew() {
        let lead = PopupMotion.leading([hole(900, 500, 200, 100)], previous: [hole(100, 100, 200, 100)])
        XCTAssertEqual(lead, [hole(900, 500, 200, 100)])
    }

    /// Measured: TextEdit's document (500×400) and its Print sheet, expanding to 780×428 around it.
    func testASheetGrowingIsReshapingASwitchIsNot() {
        let doc = hole(500, 250, 500, 400), withSheet = hole(360, 250, 780, 467)
        XCTAssertTrue(PopupMotion.isReshaping([doc], [withSheet]))
        XCTAssertFalse(PopupMotion.isReshaping([doc], [doc]))
        XCTAssertFalse(PopupMotion.isReshaping([doc], [hole(1100, 100, 500, 400)]), "another window")
        XCTAssertFalse(PopupMotion.isReshaping([doc], [doc, hole(0, 0, 100, 100)]), "one more area")
    }
}
