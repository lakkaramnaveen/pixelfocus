import XCTest
@testable import PixelFocusCore

/// macOS's text-input bubble by the cursor lives in a mostly clear 280×168 window of the app,
/// stacked over the document: it was lit, and the document you were typing in went black.
/// Window-server frames as measured (TextEdit, macOS 27).
final class InputBubbleTests: XCTestCase {
    let doc = WindowInfo(id: 1, pid: 7, frame: CGRect(x: 500, y: 250, width: 520, height: 420))
    let bubble = WindowInfo(id: 2, pid: 7, frame: CGRect(x: 320, y: 321, width: 280, height: 168))
    let other = WindowInfo(id: 3, pid: 8, frame: CGRect(x: 0, y: 0, width: 800, height: 600))

    func testTheFocusedDocumentIsLitNotTheBubble() {
        var asked: [Int] = []
        let main = WindowSelector.mainWindow(of: 7, in: [bubble, doc, other], focused: { asked.append($0); return self.doc.frame })
        XCTAssertEqual(main?.id, doc.id)
        XCTAssertEqual(asked, [WindowSelector.stackKey([bubble, doc])])
        // …and the bubble isn't lit beside it as a pop-up.
        XCTAssertTrue(WindowSelector.detachedPopups(of: main!, in: [bubble, doc, other]).isEmpty)
    }

    func testAFocusedSmallWindowStaysLit() {
        // Two real windows: you're in the smaller one, on top.
        let main = WindowSelector.mainWindow(of: 7, in: [bubble, doc], focused: { _ in self.bubble.frame })
        XCTAssertEqual(main?.id, bubble.id)
    }

    func testAccessibilityIsOnlyAskedWhenAmbiguous() {
        var asked = 0
        let ask: (Int) -> CGRect? = { _ in asked += 1; return nil }
        _ = WindowSelector.mainWindow(of: 7, in: [doc, other], focused: ask)            // one window
        _ = WindowSelector.mainWindow(of: 7, in: [doc, bubble], focused: ask)           // larger on top
        let apart = WindowInfo(id: 4, pid: 7, frame: CGRect(x: 1200, y: 0, width: 300, height: 300))
        _ = WindowSelector.mainWindow(of: 7, in: [apart, doc], focused: ask)            // not overlapping
        let sheet = WindowInfo(id: 5, pid: 7, frame: CGRect(x: 560, y: 280, width: 300, height: 200))
        _ = WindowSelector.mainWindow(of: 7, in: [sheet, doc], focused: ask)            // a pop-up inside it
        XCTAssertEqual(asked, 0)
        // No answer (no Accessibility access, or a frozen app): both lit, whichever you're in.
        let unsure = WindowSelector.mainWindow(of: 7, in: [bubble, doc], focused: ask)
        XCTAssertEqual(unsure?.frame, bubble.frame.union(doc.frame))
        XCTAssertEqual(asked, 1)
    }

    func testAStaleAnswerIsReported() {
        // Mid-drag, Accessibility can answer with where the document was a moment ago.
        var mismatches = 0
        let stale = doc.frame.offsetBy(dx: -40, dy: 0)
        let main = WindowSelector.mainWindow(of: 7, in: [bubble, doc], focused: { _ in stale }, mismatched: { mismatches += 1 })
        XCTAssertEqual(main?.frame, bubble.frame.union(doc.frame))   // both, for now; asked again shortly
        XCTAssertEqual(mismatches, 1)
        _ = WindowSelector.mainWindow(of: 7, in: [bubble, doc], focused: { _ in self.doc.frame }, mismatched: { mismatches += 1 })
        XCTAssertEqual(mismatches, 1)
    }

    func testTheStackKeyChangesWithTheStack() {
        let key = WindowSelector.stackKey([bubble, doc])
        XCTAssertEqual(key, WindowSelector.stackKey([bubble, doc]))
        let moved = WindowInfo(id: doc.id, pid: 7, frame: doc.frame.offsetBy(dx: 1, dy: 0))
        for other in [[doc, bubble], [bubble, moved], [bubble], [bubble, doc, WindowInfo(id: 9, pid: 7, frame: doc.frame)]] {
            XCTAssertNotEqual(key, WindowSelector.stackKey(other))
        }
    }

    func testAPopUpAwayFromTheWindowIsStillLit() {
        let signIn = WindowInfo(id: 6, pid: 7, frame: CGRect(x: 1100, y: 250, width: 300, height: 400))
        XCTAssertEqual(WindowSelector.detachedPopups(of: doc, in: [signIn, doc]).map(\.id), [signIn.id])
    }
}
