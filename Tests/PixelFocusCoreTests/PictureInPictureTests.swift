import XCTest
@testable import PixelFocusCore

final class PictureInPictureTests: XCTestCase {
    let video = CGRect(x: 868, y: 629, width: 841, height: 473)   // measured: Chrome's PiP window

    func testRecognizesPiPWindows() {
        XCTAssertTrue(PictureInPicture.isPiP(layer: 3, bundleID: "com.google.Chrome", title: nil, frame: video, alpha: 0.96))
        XCTAssertTrue(PictureInPicture.isPiP(layer: 3, bundleID: "com.apple.PIPAgent", title: nil, frame: video, alpha: 1))
        // Measured: system PiP (Safari, TV, QuickTime, AVKit) is a 409×279 PIPAgent window on layer 19.
        XCTAssertTrue(PictureInPicture.isPiP(layer: 19, bundleID: "com.apple.PIPAgent", title: nil,
                                             frame: CGRect(x: 0, y: 0, width: 409, height: 279), alpha: 1))
        XCTAssertTrue(PictureInPicture.isPiP(layer: 3, bundleID: "com.example.player", title: "Picture in Picture",
                                             frame: video, alpha: 1))
        XCTAssertTrue(PictureInPicture.isPiP(layer: 3, bundleID: "com.google.Chrome", title: nil,
                                             frame: CGRect(x: 0, y: 0, width: 270, height: 480), alpha: 1))   // Shorts
    }

    func testIgnoresEverythingElse() {
        // Normal windows, the menu bar and our own mask levels.
        XCTAssertFalse(PictureInPicture.isPiP(layer: 0, bundleID: "com.google.Chrome", title: nil, frame: video, alpha: 1))
        XCTAssertFalse(PictureInPicture.isPiP(layer: 24, bundleID: "com.apple.PIPAgent", title: nil, frame: video, alpha: 1))
        XCTAssertFalse(PictureInPicture.isPiP(layer: 101, bundleID: "com.google.Chrome", title: nil, frame: video, alpha: 1))
        // Some other app's floating palette, invisible or tiny windows, odd shapes.
        XCTAssertFalse(PictureInPicture.isPiP(layer: 3, bundleID: "com.apple.Stickies", title: nil, frame: video, alpha: 1))
        XCTAssertFalse(PictureInPicture.isPiP(layer: 3, bundleID: "com.google.Chrome", title: nil, frame: video, alpha: 0))
        XCTAssertFalse(PictureInPicture.isPiP(layer: 3, bundleID: "com.google.Chrome", title: nil,
                                              frame: CGRect(x: 0, y: 0, width: 40, height: 30), alpha: 1))
        XCTAssertFalse(PictureInPicture.isPiP(layer: 3, bundleID: "com.google.Chrome", title: nil,
                                              frame: CGRect(x: 0, y: 0, width: 1700, height: 60), alpha: 1))
        XCTAssertFalse(PictureInPicture.isPiP(layer: 3, bundleID: nil, title: nil, frame: video, alpha: 1))
    }

    func testPiPStaysLitInEveryMode() {
        let src = FakeSource()
        let editor = WindowInfo(id: 1, pid: 200, frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        let pip = WindowInfo(id: 9, pid: 100, frame: CGRect(x: 1000, y: 50, width: 480, height: 270))
        src.windows = [editor]
        src.frontmostPID = 200
        src.pip = [pip]
        let r = HoleResolver(selfPID: 1)
        for mode in [FocusMode.follow, .pin(1), .crop(anchor: nil, rect: CGRect(x: 0, y: 0, width: 100, height: 100)),
                     .video(window: 1, rect: CGRect(x: 0.1, y: 0.1, width: 0.5, height: 0.5))] {
            let res = r.resolve(mode: mode, source: src, previous: nil)
            XCTAssertEqual(res.holes.last?.rect, pip.frame, "\(mode)")
            XCTAssertEqual(res.holes.count, 2, "\(mode)")
            XCTAssertNotEqual(res.hole, pip.frame, "the mode's own area stays first")
        }
    }

    func testPiPInsideTheLitAreaIsNotDoubled() {
        let src = FakeSource()
        let big = WindowInfo(id: 1, pid: 200, frame: CGRect(x: 0, y: 0, width: 1600, height: 1000))
        src.windows = [big]; src.frontmostPID = 200
        src.pip = [WindowInfo(id: 9, pid: 100, frame: CGRect(x: 100, y: 100, width: 480, height: 270))]
        XCTAssertEqual(HoleResolver(selfPID: 1).resolve(mode: .follow, source: src, previous: nil).holes.count, 1)
    }

    func testNoPiPNoChange() {
        let src = FakeSource()
        src.windows = [WindowInfo(id: 1, pid: 200, frame: CGRect(x: 0, y: 0, width: 800, height: 600))]
        src.frontmostPID = 200
        XCTAssertEqual(HoleResolver(selfPID: 1).resolve(mode: .follow, source: src, previous: nil).holes.count, 1)
    }

    func testDeepFocusFilterAndPadding() {
        let src = FakeSource()
        src.windows = [WindowInfo(id: 1, pid: 200, frame: CGRect(x: 0, y: 0, width: 800, height: 600))]
        src.frontmostPID = 200
        let allowed = WindowInfo(id: 8, pid: 200, frame: CGRect(x: 1000, y: 50, width: 480, height: 270))
        let blocked = WindowInfo(id: 9, pid: 300, frame: CGRect(x: 1000, y: 400, width: 480, height: 270))
        src.pip = [allowed, blocked]
        let r = HoleResolver(selfPID: 1, padding: 6) { $0.pid == 200 }.resolve(mode: .follow, source: src, previous: nil)
        XCTAssertEqual(r.extraCount, 1)
        XCTAssertEqual(r.holes.last?.rect, allowed.frame.insetBy(dx: -6, dy: -6))   // padded like windows
        XCTAssertFalse(r.holes.contains { $0.rect.intersects(blocked.frame) })
    }

    func testPiPNeverBecomesTheModeArea() {
        // Only a PiP is visible (desktop in front): the mode's own area is empty, not the PiP.
        let src = FakeSource()
        src.frontmostPID = 200
        src.pip = [WindowInfo(id: 9, pid: 100, frame: CGRect(x: 1000, y: 50, width: 480, height: 270))]
        let r = HoleResolver(selfPID: 1).resolve(mode: .follow, source: src, previous: nil)
        XCTAssertNil(r.hole)
        XCTAssertEqual(r.holes.count, 1)
        XCTAssertTrue(r.modeHoles.isEmpty)
    }

    func testVideoModeGoesDarkWhileItsVideoIsInPiP() {
        // The page shows only a "playing in picture in picture" placeholder: light the PiP alone.
        let src = FakeSource()
        let page = WindowInfo(id: 1, pid: 100, frame: CGRect(x: 0, y: 0, width: 1200, height: 800))
        let pip = WindowInfo(id: 9, pid: 100, frame: CGRect(x: 1300, y: 50, width: 480, height: 270))
        src.windows = [page]; src.frontmostPID = 100; src.pip = [pip]
        let mode = FocusMode.video(window: 1, rect: CGRect(x: 0.1, y: 0.1, width: 0.5, height: 0.5))
        let r = HoleResolver(selfPID: 1).resolve(mode: mode, source: src, previous: nil)
        XCTAssertEqual(r.holes.map(\.rect), [pip.frame])
        XCTAssertTrue(r.modeHoles.isEmpty)
        XCTAssertEqual(r.mode, mode, "stays in video mode, so closing PiP lights the player again")

        src.pip = []
        XCTAssertEqual(HoleResolver(selfPID: 1).resolve(mode: mode, source: src, previous: nil).holes.count, 1)
    }

    func testVideoModeKeepsThePlayerForOtherPiPs() {
        let src = FakeSource()
        src.windows = [WindowInfo(id: 1, pid: 100, frame: CGRect(x: 0, y: 0, width: 1200, height: 800))]
        src.frontmostPID = 100
        let mode = FocusMode.video(window: 1, rect: nil)
        // Another app's PiP: the player stays lit too.
        src.pip = [WindowInfo(id: 9, pid: 300, frame: CGRect(x: 1300, y: 50, width: 480, height: 270))]
        XCTAssertEqual(HoleResolver(selfPID: 1).resolve(mode: mode, source: src, previous: nil).modeHoles.count, 1)
        // A system PiP (Safari, TV) counts as this video's.
        src.pip = [WindowInfo(id: 8, pid: 77, frame: CGRect(x: 1300, y: 50, width: 409, height: 279))]
        XCTAssertEqual(HoleResolver(selfPID: 1, systemPiPPIDs: [77]).resolve(mode: mode, source: src, previous: nil).modeHoles.count, 0)
        // A PiP Deep Focus keeps dark doesn't count: the page stays lit.
        src.pip = [WindowInfo(id: 9, pid: 100, frame: CGRect(x: 1300, y: 50, width: 480, height: 270))]
        XCTAssertEqual(HoleResolver(selfPID: 1) { _ in false }.resolve(mode: mode, source: src, previous: nil).modeHoles.count, 1)
    }

    func testClickingThePiPKeepsYourWindowLit() {
        // Terminal lit, then a click on Chrome's PiP (to pause): Chrome comes to the front with
        // the PiP focused. Terminal stays lit (with the PiP), not the page behind the PiP.
        let src = FakeSource()
        let terminal = WindowInfo(id: 1, pid: 200, frame: CGRect(x: 0, y: 0, width: 650, height: 500))
        let page = WindowInfo(id: 2, pid: 100, frame: CGRect(x: 700, y: 0, width: 800, height: 600))
        let pip = WindowInfo(id: 9, pid: 100, frame: CGRect(x: 1000, y: 650, width: 480, height: 270))
        src.windows = [terminal, page]; src.pip = [pip]
        let r = HoleResolver(selfPID: 1)
        src.frontmostPID = 200
        let before = r.resolve(mode: .follow, source: src, previous: nil).hole
        XCTAssertEqual(before, terminal.frame)
        XCTAssertEqual(src.focusCalls, 0, "only asked while the front app has a PiP")

        src.frontmostPID = 100
        src.focused[100] = pip.frame.offsetBy(dx: 1, dy: -1)   // Accessibility may round differently
        src.activationClick = CGPoint(x: pip.frame.midX, y: pip.frame.midY)
        let held = r.resolve(mode: .follow, source: src, previous: before)
        XCTAssertEqual(held.hole, terminal.frame)
        XCTAssertEqual(held.holes.map(\.rect), [terminal.frame, pip.frame])

        // Clicking the page then lights the page, as usual.
        src.focused[100] = page.frame
        XCTAssertEqual(r.resolve(mode: .follow, source: src, previous: held.hole).hole, page.frame)
        // Unknown focus (no Accessibility access): the page, as before.
        src.focused = [:]
        XCTAssertEqual(r.resolve(mode: .follow, source: src, previous: held.hole).hole, page.frame)
    }

    func testSwitchingToTheAppWithPiPFocusedLightsItsWindow() {
        // ⌘Tab (no click) or a click elsewhere brings Chrome forward and Chrome refocuses its PiP:
        // you asked for Chrome, so its window is lit.
        let src = FakeSource()
        let terminal = WindowInfo(id: 1, pid: 200, frame: CGRect(x: 0, y: 0, width: 650, height: 500))
        let page = WindowInfo(id: 2, pid: 100, frame: CGRect(x: 700, y: 0, width: 800, height: 600))
        let pip = WindowInfo(id: 9, pid: 100, frame: CGRect(x: 1000, y: 650, width: 480, height: 270))
        src.windows = [terminal, page]; src.pip = [pip]
        src.frontmostPID = 100; src.focused[100] = pip.frame
        let r = HoleResolver(selfPID: 1)
        XCTAssertEqual(r.resolve(mode: .follow, source: src, previous: terminal.frame).hole, page.frame)
        src.activationClick = CGPoint(x: 900, y: 300)   // clicked the page (or the Dock icon)
        XCTAssertEqual(r.resolve(mode: .follow, source: src, previous: terminal.frame).hole, page.frame)
        XCTAssertEqual(src.focusCalls, 0, "Accessibility is asked only after a click on the PiP")
    }

    func testIsPlayingInPiP() {
        let chromePiP = WindowInfo(id: 9, pid: 100, frame: CGRect(x: 0, y: 0, width: 480, height: 270))
        let systemPiP = WindowInfo(id: 8, pid: 77, frame: CGRect(x: 0, y: 0, width: 409, height: 279))
        XCTAssertTrue(PictureInPicture.isPlayingInPiP(videoPID: 100, pipWindows: [chromePiP], agentPIDs: [77]))
        XCTAssertFalse(PictureInPicture.isPlayingInPiP(videoPID: 200, pipWindows: [chromePiP], agentPIDs: [77]))
        XCTAssertTrue(PictureInPicture.isPlayingInPiP(videoPID: 200, pipWindows: [systemPiP], agentPIDs: [77]))
        XCTAssertFalse(PictureInPicture.isPlayingInPiP(videoPID: 200, pipWindows: [], agentPIDs: [77]))
    }
}
