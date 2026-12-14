import XCTest
@testable import PixelFocusCore

final class PopupTests: XCTestCase {
    let me: Int32 = 1, chrome: Int32 = 100, term: Int32 = 200, wifi: Int32 = 300
    let page = WindowInfo(id: 10, pid: 100, frame: CGRect(x: 900, y: 100, width: 640, height: 520))
    let terminal = WindowInfo(id: 20, pid: 200, frame: CGRect(x: 80, y: 50, width: 650, height: 490))

    func resolve(_ mode: FocusMode, _ src: FakeSource, deep: Bool = false) -> Resolution {
        HoleResolver(selfPID: me, allowsPictureInPicture: { deep ? $0.pid == 100 : true })
            .resolve(mode: mode, source: src, previous: nil)
    }

    func testWiFiSignInStaysLitWhileAnotherAppIsInFront() {
        let src = FakeSource()
        src.windows = [terminal, page]
        src.frontmostPID = term
        let signIn = WindowInfo(id: 30, pid: wifi, frame: CGRect(x: 500, y: 300, width: 520, height: 600))
        src.dialogs = [signIn]
        let r = resolve(.follow, src)
        XCTAssertEqual(r.hole, terminal.frame)
        XCTAssertTrue(r.holes.contains { $0.rect == signIn.frame })
        XCTAssertEqual(Array(r.modeHoles).map(\.rect), [terminal.frame])   // the mode's own area is unchanged
    }

    func testSystemDialogsSurviveDeepFocusFloatingPopupsDoNot() {
        let src = FakeSource()
        src.windows = [terminal]
        src.frontmostPID = term
        let dialog = WindowInfo(id: 30, pid: wifi, frame: CGRect(x: 500, y: 300, width: 400, height: 200))
        let otherPopup = WindowInfo(id: 31, pid: 999, frame: CGRect(x: 1200, y: 700, width: 300, height: 200))
        src.dialogs = [dialog]
        src.floating = [otherPopup]
        let holes = resolve(.follow, src, deep: true).holes.map(\.rect)
        XCTAssertTrue(holes.contains(dialog.frame))
        XCTAssertFalse(holes.contains(otherPopup.frame))
    }

    func testFloatingBrowserBubbleIsLitInEveryMode() {
        let src = FakeSource()
        src.windows = [page, terminal]
        src.frontmostPID = chrome
        let bubble = WindowInfo(id: 40, pid: chrome, frame: CGRect(x: 957, y: 500, width: 548, height: 108))
        let outside = WindowInfo(id: 41, pid: chrome, frame: CGRect(x: 100, y: 700, width: 300, height: 200))
        src.floating = [bubble, outside]
        // Inside the lit page: nothing extra to add.
        XCTAssertFalse(resolve(.follow, src).holes.dropFirst().contains { $0.rect == bubble.frame })
        XCTAssertTrue(resolve(.follow, src).holes.contains { $0.rect == outside.frame })
        XCTAssertTrue(resolve(.pin(20), src).holes.contains { $0.rect == outside.frame })
        XCTAssertTrue(resolve(.crop(anchor: nil, rect: CGRect(x: 0, y: 0, width: 100, height: 100)), src)
            .holes.contains { $0.rect == bubble.frame })
    }

    func testFollowLightsPopupPlacedBesideTheWindow() {
        let src = FakeSource()
        let small = WindowInfo(id: 50, pid: chrome, frame: CGRect(x: 1560, y: 300, width: 160, height: 120))   // not overlapping
        src.windows = [small, page, terminal]
        src.frontmostPID = chrome
        let r = resolve(.follow, src)
        XCTAssertEqual(r.hole, page.frame)
        XCTAssertTrue(r.holes.contains { $0.rect == small.frame })
        XCTAssertFalse(r.holes.contains { $0.rect == terminal.frame })   // other apps stay dark
    }
}

final class SiblingWindowTests: XCTestCase {
    // Measured after mirroring (one display left): the test's document over another that macOS
    // moved and resized onto this display.
    let front = WindowInfo(id: 1, pid: 7, frame: CGRect(x: 300, y: 480, width: 600, height: 400))
    let behind = WindowInfo(id: 2, pid: 7, frame: CGRect(x: 242, y: 469, width: 603, height: 505))

    func testANearlySameSizedDocumentIsNotAPopup() {
        XCTAssertFalse(WindowSelector.isContainedPopup(front, of: behind))
        let main = WindowSelector.mainWindow(of: 7, in: [front, behind], focused: { _ in self.front.frame })
        XCTAssertEqual(main?.frame, front.frame, "only the front document lit, not both")
    }

    func testRealPopupsStillAre() {
        let page = WindowInfo(id: 2, pid: 7, frame: CGRect(x: 0, y: 0, width: 1400, height: 900))
        let signIn = WindowInfo(id: 1, pid: 7, frame: CGRect(x: 450, y: 150, width: 500, height: 600))
        let suggestions = WindowInfo(id: 3, pid: 7, frame: CGRect(x: 100, y: 500, width: 1300, height: 320))
        let sheet = WindowInfo(id: 4, pid: 7, frame: CGRect(x: 250, y: 400, width: 900, height: 480))
        for p in [signIn, suggestions, sheet] { XCTAssertTrue(WindowSelector.isContainedPopup(p, of: page), "\(p.frame)") }
    }
}
