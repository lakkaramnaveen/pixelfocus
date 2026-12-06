import XCTest
@testable import PixelFocusCore

final class FocusFilterTests: XCTestCase {
    func testFocusStartsAndEnds() {
        var s = FocusFilterPolicy.decide(blackOut: true, video: false, isOn: false, turnedOnByFilter: false)
        XCTAssertEqual(s.action, .turnOn(video: false)); XCTAssertTrue(s.turnedOnByFilter)
        s = FocusFilterPolicy.decide(blackOut: false, video: false, isOn: true, turnedOnByFilter: s.turnedOnByFilter)
        XCTAssertEqual(s.action, .turnOff); XCTAssertFalse(s.turnedOnByFilter)
    }

    func testAlreadyOnIsLeftAlone() {
        var s = FocusFilterPolicy.decide(blackOut: true, video: true, isOn: true, turnedOnByFilter: false)
        XCTAssertEqual(s.action, .nothing); XCTAssertFalse(s.turnedOnByFilter)
        s = FocusFilterPolicy.decide(blackOut: false, video: false, isOn: true, turnedOnByFilter: s.turnedOnByFilter)
        XCTAssertEqual(s.action, .nothing, "the user's own session survives the Focus ending")
    }

    func testUserTurnedItOffMeanwhile() {
        let s = FocusFilterPolicy.decide(blackOut: false, video: false, isOn: false, turnedOnByFilter: true)
        XCTAssertEqual(s.action, .nothing); XCTAssertFalse(s.turnedOnByFilter)
    }

    func testVideoChoiceAndRepeatedStarts() {
        var s = FocusFilterPolicy.decide(blackOut: true, video: true, isOn: false, turnedOnByFilter: false)
        XCTAssertEqual(s.action, .turnOn(video: true))
        // macOS may call again while the Focus stays on (filter edited): keep ownership.
        s = FocusFilterPolicy.decide(blackOut: true, video: true, isOn: true, turnedOnByFilter: s.turnedOnByFilter)
        XCTAssertEqual(s.action, .nothing); XCTAssertTrue(s.turnedOnByFilter)
    }

    func testFilterOffWhenNotOursDoesNothing() {
        let s = FocusFilterPolicy.decide(blackOut: false, video: false, isOn: false, turnedOnByFilter: false)
        XCTAssertEqual(s.action, .nothing)
    }
}
