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
