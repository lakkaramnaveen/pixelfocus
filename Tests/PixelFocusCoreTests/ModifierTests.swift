import CoreGraphics
import XCTest
@testable import PixelFocusCore

final class ModifierTests: XCTestCase {
    func testShiftAndCapsLockAreTyping() {
        XCTAssertFalse(PollingPolicy.mayOpenPanel(modifiers: .maskShift, previous: []))
        XCTAssertFalse(PollingPolicy.mayOpenPanel(modifiers: [], previous: .maskShift))
        XCTAssertFalse(PollingPolicy.mayOpenPanel(modifiers: .maskAlphaShift, previous: []))
        XCTAssertFalse(PollingPolicy.mayOpenPanel(modifiers: [.maskShift, .maskAlphaShift], previous: .maskShift))
    }

    func testShortcutModifiersStartTheFastRate() {
        for m: CGEventFlags in [.maskCommand, .maskAlternate, .maskControl, .maskSecondaryFn] {
            XCTAssertTrue(PollingPolicy.mayOpenPanel(modifiers: m, previous: []), "\(m) down")
            XCTAssertTrue(PollingPolicy.mayOpenPanel(modifiers: [], previous: m), "\(m) up")
            XCTAssertTrue(PollingPolicy.mayOpenPanel(modifiers: [m, .maskShift], previous: .maskShift), "⇧ + \(m)")
        }
        // Shift released while ⌘ is still held: part of a shortcut.
        XCTAssertTrue(PollingPolicy.mayOpenPanel(modifiers: .maskCommand, previous: [.maskCommand, .maskShift]))
    }
}
