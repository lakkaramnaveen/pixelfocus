import XCTest
@testable import PixelFocusCore

final class VideoRegionTests: XCTestCase {
    let window = CGRect(x: 0, y: 0, width: 1440, height: 900)

    func c(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ k: VideoCandidate.Kind) -> VideoCandidate {
        VideoCandidate(frame: CGRect(x: x, y: y, width: w, height: h), kind: k)
    }

    func testClassify() {
        let f = CGRect(x: 0, y: 0, width: 640, height: 360)
        XCTAssertEqual(VideoCandidate.classify(frame: f, role: "AXVideo", roleDescription: "", domClasses: [], domIdentifier: "", webAreaDepth: 1)?.kind, .video)
        XCTAssertEqual(VideoCandidate.classify(frame: f, role: "AXGroup", roleDescription: "Video", domClasses: [], domIdentifier: "", webAreaDepth: 1)?.kind, .video)
        XCTAssertEqual(VideoCandidate.classify(frame: f, role: "AXGroup", roleDescription: "group", domClasses: ["player-container", "show-controls"], domIdentifier: "", webAreaDepth: 2)?.kind, .hinted)
        XCTAssertEqual(VideoCandidate.classify(frame: f, role: "AXGroup", roleDescription: "group", domClasses: [], domIdentifier: "movie_player", webAreaDepth: 1)?.kind, .hinted)
        XCTAssertEqual(VideoCandidate.classify(frame: f, role: "AXWebArea", roleDescription: "HTML content", domClasses: [], domIdentifier: "", webAreaDepth: 2)?.kind, .frame)
        // The page itself and anonymous groups carry no signal.
        XCTAssertNil(VideoCandidate.classify(frame: f, role: "AXWebArea", roleDescription: "HTML content", domClasses: [], domIdentifier: "", webAreaDepth: 1))
        XCTAssertNil(VideoCandidate.classify(frame: f, role: "AXGroup", roleDescription: "group", domClasses: ["sidebar"], domIdentifier: "", webAreaDepth: 1))
    }

    func testPlayerNames() {
        for n in ["video", "html5-video-player", "video-stream", "vjs-tech", "jw-media", "player-container",
                  "video-player-wrapper", "twitch-player", "media_player", "plyr"] {
            XCTAssertTrue(VideoCandidate.isPlayerName(n), n)
        }
        for n in ["", "videos-list", "player-name", "video-title", "related-videos", "playerlist"] {
            XCTAssertFalse(VideoCandidate.isPlayerName(n), n)
        }
    }

    func testNothingUsable() {
        XCTAssertNil(VideoRegionFinder.best([], in: window))
        // Too small, wrong shape, off-window.
        XCTAssertNil(VideoRegionFinder.best([c(10, 10, 200, 112, .video)], in: window))
        XCTAssertNil(VideoRegionFinder.best([c(10, 10, 300, 800, .video)], in: window))
        XCTAssertNil(VideoRegionFinder.best([c(2000, 10, 640, 360, .video)], in: window))
        // Mostly scrolled out of view.
        XCTAssertNil(VideoRegionFinder.best([c(100, -300, 640, 360, .video)], in: window))
    }

    func testStrongerEvidenceWins() {
        let r = VideoRegionFinder.best([c(0, 0, 1280, 720, .frame), c(100, 100, 640, 360, .video)], in: window)
        XCTAssertEqual(r, CGRect(x: 100, y: 100, width: 640, height: 360))
    }

    func testWrapperLosesToNestedPlayer() {
        // A page-wide "video-page" wrapper must not beat the player inside it.
        let r = VideoRegionFinder.best([c(0, 0, 1440, 800, .hinted), c(40, 300, 854, 480, .hinted)], in: window)
        XCTAssertEqual(r, CGRect(x: 40, y: 300, width: 854, height: 480))
    }

    func testLargestOfEqualEvidence() {
        // Main player vs. a sidebar preview: same signal, bigger wins.
        let r = VideoRegionFinder.best([c(1000, 600, 320, 180, .hinted), c(40, 300, 854, 480, .hinted)], in: window)
        XCTAssertEqual(r, CGRect(x: 40, y: 300, width: 854, height: 480))
    }

    func testIframeAndContainerSameFrame() {
        // Real Chrome capture: embedded player iframe + its "player-container" with identical frames.
        let f = (408.0, 515.0, 684.0, 385.0)
        let r = VideoRegionFinder.best([c(f.0, f.1, f.2, f.3, .frame), c(f.0, f.1, f.2, f.3, .hinted)],
                                       in: CGRect(x: 399, y: 300, width: 717, height: 700))
        XCTAssertEqual(r, CGRect(x: 408, y: 515, width: 684, height: 385))
    }

    func testClippedToWindow() {
        let r = VideoRegionFinder.best([c(-50, 100, 900, 506, .video)], in: window)
        XCTAssertEqual(r, CGRect(x: 0, y: 100, width: 850, height: 506))
    }

    func testBestIndexPointsAtWinner() {
        let cands = [c(1000, 600, 320, 180, .hinted), c(40, 300, 854, 480, .hinted), c(0, 0, 100, 100, .video)]
        let r = VideoRegionFinder.bestIndex(cands, in: window)
        XCTAssertEqual(r?.index, 1)
        XCTAssertEqual(r?.rect, CGRect(x: 40, y: 300, width: 854, height: 480))
    }

    func testFullscreenVideo() {
        XCTAssertEqual(VideoRegionFinder.best([c(0, 0, 1440, 900, .video)], in: window), window)
    }
}

final class VideoModeTests: XCTestCase {
    func testRescanBackoff() {
        var b = RescanBackoff()
        XCTAssertEqual(b.next(found: true), 4)
        XCTAssertEqual(b.next(found: false), 8)
        XCTAssertEqual(b.next(found: false), 16)
        XCTAssertEqual(b.next(found: false), 32)
        XCTAssertEqual(b.next(found: false), 32)      // capped
        b.reset()
        XCTAssertEqual(b.current, 4)
        _ = b.next(found: false)
        XCTAssertEqual(b.next(found: true), 4)        // player back: responsive again
    }

    func testResolverVideoMode() {
        let w = WindowInfo(id: 7, pid: 42, frame: CGRect(x: 100, y: 100, width: 1000, height: 800))
        let src = FakeSource()
        src.windows = [w]; src.frontmostPID = 42
        let r = HoleResolver(selfPID: 1)
        let rel = CGRect(x: 50, y: 60, width: 640, height: 360)
        let res = r.resolve(mode: .video(window: 7, rect: rel), source: src, previous: nil)
        XCTAssertEqual(res.hole, Geometry.absolute(rel, in: w.frame))
        XCTAssertEqual(res.mode, FocusMode.video(window: 7, rect: rel))
        // No player yet -> the whole window.
        XCTAssertEqual(r.resolve(mode: .video(window: 7, rect: nil), source: src, previous: nil).hole, w.frame)
        // Window closed -> follow.
        let gone = r.resolve(mode: .video(window: 9, rect: rel), source: src, previous: nil)
        XCTAssertEqual(gone.mode, FocusMode.follow)
        XCTAssertEqual(gone.event, ResolutionEvent.targetClosed)
        XCTAssertEqual(FocusMode.video(window: 7, rect: nil).name, "video")
        XCTAssertTrue(FocusMode.video(window: 7, rect: nil).needsTracking)
    }

    func testVideoCommandAndHotKey() {
        XCTAssertEqual(Command(arguments: ["video"]), .video)
        XCTAssertEqual(Command(url: URL(string: "pixelfocus://video")!), .video)
        XCTAssertEqual(Command(arguments: [Command.video.wireValue]), .video)
        XCTAssertEqual(Set(HotKeyAction.allCases.map(\.id)).count, HotKeyAction.allCases.count)
        XCTAssertEqual(Set(HotKeyAction.allCases.map(\.defaultKey.keyCode)).count, HotKeyAction.allCases.count)
        XCTAssertEqual(HotKeyAction.from(id: 5), .video)
    }
}

final class CornerAndStripTests: XCTestCase {
    let screen = ScreenInfo(frame: CGRect(x: 0, y: 0, width: 1728, height: 1117), menuBarHeight: 33)

    func testCornerPatchesForFloatingWindow() {
        let hole = CGRect(x: 200, y: 100, width: 800, height: 600)
        let p = MaskLayout.cornerPatches(screens: [screen], hole: hole, radius: 16, keepMenuBar: false)
        XCTAssertEqual(p.count, 4)
        XCTAssertEqual(p.first { $0.corner == .topLeft }?.rect, CGRect(x: 200, y: 684, width: 16, height: 16))
        XCTAssertEqual(p.first { $0.corner == .bottomRight }?.rect, CGRect(x: 984, y: 100, width: 16, height: 16))
    }

    func testNoPatchesOnScreenEdgesOrFullScreen() {
        // Maximized under the menu bar: left/right/bottom edges touch the screen; top touches the menu bar line.
        let maxed = CGRect(x: 0, y: 0, width: 1728, height: 1084)
        XCTAssertEqual(MaskLayout.cornerPatches(screens: [screen], hole: maxed, radius: 16, keepMenuBar: true).count, 0)
        // Full screen: no patches.
        XCTAssertEqual(MaskLayout.cornerPatches(screens: [screen], hole: screen.frame, radius: 16, keepMenuBar: false).count, 0)
        // Window flush with the left edge: only the right-hand corners.
        let left = CGRect(x: 0, y: 100, width: 800, height: 600)
        XCTAssertEqual(Set(MaskLayout.cornerPatches(screens: [screen], hole: left, radius: 16, keepMenuBar: false).map { "\($0.corner)" }),
                       ["topRight", "bottomRight"])
    }

    func testNoPatchesWhenDisabledOrTiny() {
        let hole = CGRect(x: 200, y: 100, width: 800, height: 600)
        XCTAssertTrue(MaskLayout.cornerPatches(screens: [screen], hole: hole, radius: 0, keepMenuBar: false).isEmpty)
        XCTAssertTrue(MaskLayout.cornerPatches(screens: [screen], hole: nil, radius: 16, keepMenuBar: false).isEmpty)
        XCTAssertTrue(MaskLayout.cornerPatches(screens: [screen], hole: CGRect(x: 300, y: 300, width: 20, height: 20),
                                               radius: 16, keepMenuBar: false).isEmpty)
    }

    func testStripsAreNeverMainWindows() {
        // Real capture: Chrome's full-screen toolbar strip (1728×158) above a normal window.
        let strip = WindowInfo(id: 1, pid: 9, frame: CGRect(x: 0, y: 926, width: 1728, height: 158))
        let win = WindowInfo(id: 2, pid: 9, frame: CGRect(x: 200, y: 100, width: 1100, height: 800))
        XCTAssertTrue(WindowSelector.isStrip(strip.frame))
        XCTAssertFalse(WindowSelector.isMainSized(strip.frame))
        let main = WindowSelector.mainWindow(of: 9, in: [strip, win])
        XCTAssertEqual(main?.id, 2)
        XCTAssertEqual(main?.frame, win.frame)            // strip not merged into the hole
        XCTAssertNil(WindowSelector.mainWindow(of: 9, in: [strip]))   // only a strip: nothing to show
        XCTAssertFalse(WindowSelector.isStrip(CGRect(x: 0, y: 0, width: 1728, height: 1084)))
        XCTAssertFalse(WindowSelector.isStrip(CGRect(x: 0, y: 0, width: 700, height: 300)))   // autocomplete popup
    }
}

final class HoleIsWindowTests: XCTestCase {
    func testHoleIsWindow() {
        XCTAssertTrue(FocusMode.follow.holeIsWindow)
        XCTAssertTrue(FocusMode.pin(1).holeIsWindow)
        XCTAssertTrue(FocusMode.video(window: 1, rect: nil).holeIsWindow)
        XCTAssertFalse(FocusMode.video(window: 1, rect: CGRect(x: 0, y: 0, width: 10, height: 10)).holeIsWindow)
        XCTAssertFalse(FocusMode.crop(anchor: 1, rect: .zero).holeIsWindow)
    }
}

final class FullScreenLikeTests: XCTestCase {
    func testFullScreenLike() {
        let screens = [CGRect(x: 0, y: 0, width: 1728, height: 1117)]
        XCTAssertTrue(WindowSelector.isFullScreenLike(CGRect(x: 0, y: 0, width: 1728, height: 1117), screens: screens))
        XCTAssertTrue(WindowSelector.isFullScreenLike(CGRect(x: 0, y: 0, width: 1728, height: 1084), screens: screens))  // below the notch
        XCTAssertFalse(WindowSelector.isFullScreenLike(CGRect(x: 200, y: 100, width: 1100, height: 800), screens: screens))
        XCTAssertFalse(WindowSelector.isFullScreenLike(CGRect(x: 0, y: 0, width: 1728, height: 600), screens: screens))
    }
}
