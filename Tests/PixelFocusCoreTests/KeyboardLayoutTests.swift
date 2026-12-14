import XCTest
@testable import PixelFocusCore

final class KeyboardLayoutTests: XCTestCase {
    // Where some letters are on Dvorak (key code → letter): B is code 45, X is code 11.
    let dvorak: [String: UInt32] = ["B": 45, "P": 15, "C": 34, "V": 47, "D": 4, "A": 0, "Q": 7]

    func testDefaultsFollowTheirLetter() {
        let k = HotKeyAction.toggle.onLayout(HotKeyAction.toggle.defaultKey) { self.dvorak[$0] }
        XCTAssertEqual(k.keyCode, 45, "⌃⌥⌘B is the key that types B")
        XCTAssertEqual(k.display, HotKeyAction.toggle.defaultKey.display, "and is still shown as ⌃⌥⌘B")
        for a in HotKeyAction.allCases {
            XCTAssertEqual(a.onLayout(a.defaultKey) { self.dvorak[$0] }.keyCode, dvorak[a.defaultKey.key])
        }
    }

    func testUSLayoutChangesNothing() {
        let us: [String: UInt32] = ["B": 11, "P": 35, "C": 8, "V": 9, "D": 2, "A": 0, "Q": 12]
        for a in HotKeyAction.allCases { XCTAssertEqual(a.onLayout(a.defaultKey) { us[$0] }, a.defaultKey) }
    }

    func testRecordedShortcutsAreKept() {
        // Recorded on Dvorak by pressing the key at US-B's place: it types X, so it's labelled X.
        let recorded = HotKey(keyCode: 11, modifiers: HotKeyAction.toggle.defaultKey.modifiers, key: "X")
        XCTAssertEqual(HotKeyAction.toggle.onLayout(recorded) { self.dvorak[$0] }.keyCode, 11)
        let other = HotKey(keyCode: 40, modifiers: CarbonMods.cmd | CarbonMods.shift, key: "K")
        XCTAssertEqual(HotKeyAction.toggle.onLayout(other) { self.dvorak[$0] }, other)
    }

    func testLayoutWithoutTheLetterKeepsTheUSKey() {
        let a = HotKeyAction.toggle
        XCTAssertEqual(a.onLayout(a.defaultKey) { _ in nil }, a.defaultKey)
    }
}
