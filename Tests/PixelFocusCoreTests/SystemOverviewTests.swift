import XCTest
@testable import PixelFocusCore

/// Mission Control, App Exposé and Show Desktop: the black stepped aside for none of them, so it
/// covered every window thumbnail but the front window's. Windows as measured on macOS 27.
final class SystemOverviewTests: XCTestCase {
    let screen = CGRect(x: 0, y: 0, width: 1728, height: 1117)
    let bundles: [Int32: String] = [10: "com.apple.WindowManager", 20: "com.apple.dock", 30: "com.google.Chrome"]

    func classify(_ raw: [RawWindow]) -> WindowSnapshot {
        WindowSnapshot.classify(raw, screens: [screen], selfPID: 1, maskLayer: 26, bundleID: { self.bundles[$0] })
    }

    func testRecognized() {
        let missionControl = [RawWindow(id: 1, pid: 10, layer: 19, alpha: 1, frame: screen),
                              RawWindow(id: 2, pid: 10, layer: 14, alpha: 1, frame: CGRect(x: 0, y: 989, width: 1728, height: 128)),
                              RawWindow(id: 3, pid: 20, layer: 20, alpha: 1, frame: screen)]
        let appExpose = [RawWindow(id: 1, pid: 10, layer: 19, alpha: 1, frame: screen),
                         RawWindow(id: 3, pid: 20, layer: 20, alpha: 1, frame: screen)]
        let showDesktop = [RawWindow(id: 1, pid: 10, layer: 18, alpha: 1, frame: screen)]
        for (name, raw) in [("Mission Control", missionControl), ("App Exposé", appExpose), ("Show Desktop", showDesktop)] {
            XCTAssertTrue(classify(raw).systemOverview, name)
        }
    }

    func testOnEitherDisplay() {
        // A second display to the right and one above-left (window-server coordinates); Mission
        // Control covers each display with its own window, Show Desktop maybe only one of them.
        let right = CGRect(x: 1728, y: -200, width: 2560, height: 1440), above = CGRect(x: -400, y: -1080, width: 1920, height: 1080)
        let screens = [screen, right, above]
        for d in screens {
            let s = WindowSnapshot.classify([RawWindow(id: 1, pid: 10, layer: 18, alpha: 1, frame: d)], screens: screens,
                                            selfPID: 1, maskLayer: 26, bundleID: { self.bundles[$0] })
            XCTAssertTrue(s.systemOverview, "\(d)")
        }
        // Half of the external display: not an overview (and spanning two displays isn't either).
        let half = CGRect(x: 1728, y: -200, width: 1280, height: 1440)
        let span = CGRect(x: 864, y: 0, width: 1728, height: 1117)
        for f in [half, span] {
            XCTAssertFalse(WindowSnapshot.classify([RawWindow(id: 1, pid: 10, layer: 19, alpha: 1, frame: f)], screens: screens,
                                                   selfPID: 1, maskLayer: 26, bundleID: { self.bundles[$0] }).systemOverview, "\(f)")
        }
    }

    func testNotRecognized() {
        // Closing: only the Dock's layer is left for a moment (and it may cover the screen otherwise).
        XCTAssertFalse(classify([RawWindow(id: 3, pid: 20, layer: 20, alpha: 1, frame: screen)]).systemOverview)
        // WindowManager's desktop-level windows, and a small one (a Stage Manager strip).
        XCTAssertFalse(classify([RawWindow(id: 4, pid: 10, layer: 0, alpha: 1, frame: screen)]).systemOverview)
        XCTAssertFalse(classify([RawWindow(id: 5, pid: 10, layer: 19, alpha: 1, frame: CGRect(x: 0, y: 0, width: 200, height: 1117))]).systemOverview)
        // Another app's full-screen layer, or a faded-out one.
        XCTAssertFalse(classify([RawWindow(id: 6, pid: 30, layer: 19, alpha: 1, frame: screen)]).systemOverview)
        XCTAssertFalse(classify([RawWindow(id: 7, pid: 10, layer: 19, alpha: 0, frame: screen)]).systemOverview)
        XCTAssertFalse(classify([]).systemOverview)
    }
}

/// Right-clicking a Dock icon: DockHelper's highlight behind the icon was lit as a pop-up, so the
/// window behind showed through the black under the Dock. Windows as measured (macOS 27).
final class DockMenuTests: XCTestCase {
    func testTheDockMenuHighlightIsNotLit() {
        let screen = CGRect(x: 0, y: 0, width: 1728, height: 1117)
        let raw = [RawWindow(id: 1, pid: 40, layer: 101, alpha: 1, frame: CGRect(x: 484, y: 591, width: 179, height: 453)),
                   RawWindow(id: 2, pid: 41, layer: 20, alpha: 1, frame: screen),
                   RawWindow(id: 3, pid: 40, layer: 3, alpha: 1, frame: CGRect(x: 496, y: 1044, width: 56, height: 68))]
        let s = WindowSnapshot.classify(raw, screens: [screen], selfPID: 1, maskLayer: 26,
                                        bundleID: { [40: "com.apple.dock.helper", 41: "com.apple.dock"][$0] })
        XCTAssertTrue(s.floating.isEmpty, "\(s.floating)")
        XCTAssertTrue(s.overlays.isEmpty)
        XCTAssertFalse(s.systemOverview)
    }
}
