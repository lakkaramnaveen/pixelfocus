import XCTest
@testable import PixelFocusCore

final class WindowSnapshotTests: XCTestCase {
    let screen = CGRect(x: 0, y: 0, width: 1728, height: 1117)
    let bundles: [Int32: String] = [10: "com.google.Chrome", 20: "com.apple.CaptiveNetworkAssistant",
                                    30: "com.apple.dock", 40: "com.apple.PIPAgent"]

    func classify(_ raw: [RawWindow]) -> WindowSnapshot {
        WindowSnapshot.classify(raw, screens: [screen], selfPID: 1, maskLayer: 26, bundleID: { self.bundles[$0] })
    }

    func testSortsEachWindowIntoItsLists() {
        let page = RawWindow(id: 1, pid: 10, layer: 0, alpha: 1, frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        let bubble = RawWindow(id: 2, pid: 10, layer: 3, alpha: 1, frame: CGRect(x: 100, y: 500, width: 548, height: 108))
        let pip = RawWindow(id: 3, pid: 40, layer: 19, alpha: 1, frame: CGRect(x: 1200, y: 100, width: 480, height: 270))
        let signIn = RawWindow(id: 4, pid: 20, layer: 0, alpha: 1, frame: CGRect(x: 600, y: 200, width: 500, height: 600))
        let dock = RawWindow(id: 5, pid: 30, layer: 20, alpha: 1, frame: CGRect(x: 0, y: 0, width: 1728, height: 70))
        let mine = RawWindow(id: 6, pid: 1, layer: 3, alpha: 1, frame: CGRect(x: 0, y: 0, width: 300, height: 300))
        let mask = RawWindow(id: 7, pid: 1, layer: 26, alpha: 1, frame: screen)
        let s = classify([bubble, pip, signIn, page, dock, mine, mask])
        XCTAssertEqual(s.normal.map(\.id), [4, 1])
        XCTAssertEqual(s.pictureInPicture.map(\.id), [3])
        XCTAssertEqual(s.floating.map(\.id), [2, 3])     // the Dock and our own windows never
        XCTAssertEqual(s.systemDialogs.map(\.id), [4])
    }

    func testSkipsTransparentTinyAndOffscreen() {
        let clear = RawWindow(id: 1, pid: 10, layer: 0, alpha: 0, frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        let hairline = RawWindow(id: 2, pid: 10, layer: 0, alpha: 1, frame: CGRect(x: 0, y: 0, width: 800, height: 30))
        let parked = RawWindow(id: 3, pid: 10, layer: 0, alpha: 1, frame: CGRect(x: 0, y: 1149, width: 1728, height: 41))
        let statusItem = RawWindow(id: 4, pid: 10, layer: 25, alpha: 1, frame: CGRect(x: 0, y: 1090, width: 30, height: 24))
        XCTAssertEqual(classify([clear, hairline, parked, statusItem]), WindowSnapshot())
    }

    func testUnknownOwnerIsNeverFloating() {
        // The Window Server's menu-bar backdrop has no bundle id.
        let backdrop = RawWindow(id: 1, pid: 99, layer: 24, alpha: 1, frame: CGRect(x: 0, y: 1073, width: 1728, height: 44))
        XCTAssertTrue(classify([backdrop]).floating.isEmpty)
    }

    /// Measured (macOS 27): `osascript -e 'display dialog …'` shows a layer-8 window of an app with
    /// no bundle id, and it stayed black the whole time (and, osascript being in front, so did
    /// everything else). An app's dialog is lit, bundle id or not; the window server's isn't.
    func testDialogOfAnAppWithoutBundleIDIsFloating() {
        let dialog = RawWindow(id: 1, pid: 77, layer: 8, alpha: 1, frame: CGRect(x: 654, y: 271, width: 420, height: 132))
        let backdrop = RawWindow(id: 2, pid: 99, layer: 24, alpha: 1, frame: CGRect(x: 0, y: 1084, width: 1728, height: 33))
        let s = WindowSnapshot.classify([dialog, backdrop], screens: [screen], selfPID: 1, maskLayer: 26,
                                        bundleID: { _ in nil }, isApp: { $0 == 77 })
        XCTAssertEqual(s.floating.map(\.id), [1])
    }
}
