import XCTest
@testable import PixelFocusCore

final class PictureInPictureTests: XCTestCase {
    let video = CGRect(x: 868, y: 629, width: 841, height: 473)   // measured: Chrome's PiP window

    func testRecognizesPiPWindows() {
        XCTAssertTrue(PictureInPicture.isPiP(layer: 3, bundleID: "com.google.Chrome", title: nil, frame: video, alpha: 0.96))
        XCTAssertTrue(PictureInPicture.isPiP(layer: 3, bundleID: "com.apple.PIPAgent", title: nil, frame: video, alpha: 1))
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
}
