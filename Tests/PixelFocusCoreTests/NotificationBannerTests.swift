import XCTest
@testable import PixelFocusCore

/// A notification banner used to light the whole screen while it was up: Notification Center
/// shows banners in a transparent full-screen window (layer 21), which was lit like a pop-up.
final class NotificationBannerTests: XCTestCase {
    let screen = CGRect(x: 0, y: 0, width: 1728, height: 1117)
    let bundles: [Int32: String] = [10: "com.google.Chrome", 50: NotificationBanners.bundleID, 60: "com.example.overlay"]

    func classify(_ raw: [RawWindow], screens: [CGRect]? = nil) -> WindowSnapshot {
        WindowSnapshot.classify(raw, screens: screens ?? [screen], selfPID: 1, maskLayer: 26, bundleID: { self.bundles[$0] })
    }

    /// Measured: Notification Center's banner window, layer 21, the whole 1728×1117 display.
    func testFullScreenOverlaysAreNotPopUps() {
        let nc = RawWindow(id: 9, pid: 50, layer: 21, alpha: 1, frame: screen)
        let border = RawWindow(id: 8, pid: 60, layer: 3, alpha: 1, frame: screen.insetBy(dx: 10, dy: 10))  // screen-share frame
        let bubble = RawWindow(id: 2, pid: 10, layer: 3, alpha: 1, frame: CGRect(x: 100, y: 500, width: 548, height: 108))
        let s = classify([nc, border, bubble])
        XCTAssertEqual(s.floating.map(\.id), [2], "real pop-ups stay lit")
        XCTAssertEqual(s.overlays.map(\.id), [9, 8])
    }

    func testOverlayOnASecondDisplay() {
        let second = CGRect(x: 1728, y: 0, width: 2560, height: 1440)
        let nc = RawWindow(id: 9, pid: 50, layer: 21, alpha: 1, frame: second)
        // Large on the big display, but not most of it: a pop-up.
        let panel = RawWindow(id: 3, pid: 10, layer: 3, alpha: 1, frame: CGRect(x: 1728, y: 0, width: 1728, height: 1117))
        let s = classify([nc, panel], screens: [screen, second])
        XCTAssertEqual(s.overlays.map(\.id), [9])
        XCTAssertEqual(s.floating.map(\.id), [3])
    }

    /// The tree measured during a banner (accessibility coordinates).
    let measured = [NotificationBanners.Node(subrole: "AXSystemDialog", frame: CGRect(x: 0, y: 0, width: 1728, height: 1117), children: [
        .init(subrole: "AXHostingView", frame: CGRect(x: 0, y: 0, width: 1728, height: 1117), children: [
            .init(subrole: nil, frame: CGRect(x: 976, y: 0, width: 752, height: 1097), children: [
                .init(subrole: nil, frame: CGRect(x: 976, y: 0, width: 752, height: 1097), children: [
                    .init(subrole: "AXNotificationCenterBanner", frame: CGRect(x: 1368, y: 49, width: 344, height: 58), children: [
                        .init(subrole: nil, frame: CGRect(x: 1426, y: 61, width: 59, height: 16)),
                    ]),
                ]),
                .init(subrole: nil, frame: CGRect(x: 864, y: 558, width: 0, height: 0)),
            ]),
        ]),
    ]),
    // A desktop widget (no notification subrole).
    .init(subrole: "AXUnknown", frame: CGRect(x: 8, y: 41, width: 180, height: 180), children: [
        .init(subrole: nil, frame: CGRect(x: 16, y: 49, width: 164, height: 164)),
    ])]

    func testFindsTheBannerOnly() {
        XCTAssertEqual(NotificationBanners.frames(in: measured), [CGRect(x: 1368, y: 49, width: 344, height: 58)])
        // In AppKit coordinates: top-right, under the menu bar.
        XCTAssertEqual(NotificationBanners.toAppKit(CGRect(x: 1368, y: 49, width: 344, height: 58), primaryHeight: 1117),
                       CGRect(x: 1368, y: 1010, width: 344, height: 58))
    }

    func testStackedBannersAndNothingShown() {
        let b1 = NotificationBanners.Node(subrole: "AXNotificationCenterBanner", frame: CGRect(x: 1368, y: 49, width: 344, height: 58))
        let b2 = NotificationBanners.Node(subrole: "AXNotificationCenterAlert", frame: CGRect(x: 1368, y: 115, width: 344, height: 80))
        let tiny = NotificationBanners.Node(subrole: "AXNotificationCenterBanner", frame: CGRect(x: 0, y: 0, width: 10, height: 10))
        let w = NotificationBanners.Node(subrole: "AXSystemDialog", frame: screen, children: [.init(subrole: nil, frame: screen, children: [b1, b2, tiny])])
        XCTAssertEqual(NotificationBanners.frames(in: [w]).count, 2)
        // Animating in or out, before or after the banner element exists: nothing (not the screen).
        let empty = NotificationBanners.Node(subrole: "AXSystemDialog", frame: screen, children: [.init(subrole: nil, frame: screen)])
        XCTAssertEqual(NotificationBanners.frames(in: [empty]), [])
    }

    func testFallbackIsTheTopRightCorner() {
        let r = NotificationBanners.fallback(on: screen)
        XCTAssertEqual(r.maxX, screen.maxX)
        XCTAssertEqual(r.maxY, screen.maxY - 33)
        XCTAssertTrue(r.contains(NotificationBanners.toAppKit(CGRect(x: 1368, y: 49, width: 344, height: 58), primaryHeight: 1117)),
                      "covers where the measured banner was")
    }

    /// End to end: during a banner the focused window and the banner are lit, the rest stays dark.
    func testBannerIsLitNotTheScreen() {
        let src = FakeSource()
        let page = WindowInfo(id: 1, pid: 10, frame: CGRect(x: 100, y: 100, width: 800, height: 600))
        src.windows = [page]
        src.frontmostPID = 10
        let snap = classify([RawWindow(id: 9, pid: 50, layer: 21, alpha: 1, frame: screen)])
        let banner = WindowInfo(id: 9, pid: 50, frame: CGRect(x: 1368, y: 1010, width: 344, height: 58))
        XCTAssertTrue(snap.floating.isEmpty, "the overlay itself isn't a pop-up")
        src.banners = [banner]
        src.bannerRadius = NotificationBanners.cornerRadius
        let r = HoleResolver(selfPID: 1).resolve(mode: .follow, source: src, previous: nil)
        XCTAssertEqual(r.holes.map(\.rect), [page.frame, banner.frame])
        // With the banner's own corners, not a window's.
        XCTAssertEqual(r.holes.map(\.isWindow), [true, false])
        XCTAssertEqual(r.holes.map(\.cornerRadius), [nil, NotificationBanners.cornerRadius])
        // In Deep Focus only allowed apps' pop-ups stay lit: banners stay hidden.
        let deep = HoleResolver(selfPID: 1, allowsPictureInPicture: { $0.pid == 10 }).resolve(mode: .follow, source: src, previous: nil)
        XCTAssertEqual(deep.holes.map(\.rect), [page.frame])
    }

    /// Measured (macOS 27): other system UI that draws a full-screen transparent window below the
    /// mask, each of which used to light the whole screen: Spotlight (layer 23, below the menu bar,
    /// with its search field as a separate window), and the screenshot tool (layer 24, which stays
    /// for a few seconds after ⇧⌘4/⇧⌘5 closes; the tool's own toolbar and selection are above the mask).
    func testSpotlightAndScreenshotOverlays() {
        let b: [Int32: String] = [70: "com.apple.campo", 80: "com.apple.screencaptureui"]
        let spotlightLayer = RawWindow(id: 1, pid: 70, layer: 23, alpha: 1, frame: CGRect(x: 0, y: 0, width: 1728, height: 1084))
        let spotlightField = RawWindow(id: 2, pid: 70, layer: 23, alpha: 1, frame: CGRect(x: 687, y: 410, width: 640, height: 64))
        let screenshotLeftover = RawWindow(id: 3, pid: 80, layer: 24, alpha: 1, frame: screen)
        let s = WindowSnapshot.classify([spotlightLayer, spotlightField, screenshotLeftover], screens: [screen], selfPID: 1,
                                        maskLayer: 26, bundleID: { b[$0] })
        XCTAssertEqual(s.floating.map(\.id), [2], "the search field is lit")
        XCTAssertEqual(s.overlays.map(\.id), [1, 3], "the full-screen layers are not")
    }
}

/// A banner sliding in (and out) at the right edge: lit along its whole row, not where it was a
/// moment ago. Frames as measured on macOS 27 (AppKit coordinates, 1728×1117 display).
final class NotificationBannerLaneTests: XCTestCase {
    let screen = CGRect(x: 0, y: 0, width: 1728, height: 1117)

    func testSlidingInCoversItsWholeWay() {
        let entering = CGRect(x: 1611, y: 1010, width: 344, height: 58)   // still past the edge
        let lane = NotificationBanners.lane(of: entering, screens: [screen])
        XCTAssertEqual(lane, CGRect(x: 1728 - 344 - 16, y: 1010, width: 344 + 16, height: 58))
        // Every position on its way in or out is inside it.
        for x in stride(from: 1368.0, through: 1728.0, by: 8) {
            let at = CGRect(x: x, y: 1010, width: 344, height: 58).intersection(screen)
            XCTAssertTrue(lane.contains(at), "\(x)")
        }
    }

    func testAtRestItsLaneStartsAtIt() {
        let resting = CGRect(x: 1368, y: 1010, width: 344, height: 58)
        XCTAssertEqual(NotificationBanners.lane(of: resting, screens: [screen]), CGRect(x: 1368, y: 1010, width: 360, height: 58))
    }

    /// At rest the banner is lit as itself, Liquid Glass corners and all: no strip beside it, no
    /// square corners showing the window behind (measured: card 1368,49 344×58, 16 pt from the edge).
    func testAtRestTheCardWithItsCorners() {
        let card = CGRect(x: 1368, y: 1010, width: 344, height: 58)
        XCTAssertEqual(NotificationBanners.areas(of: .init(card: card), screens: [screen]),
                       [.init(rect: card, cornerRadius: NotificationBanners.cornerRadius)])
        // Sliding: its whole row from where it will rest, square.
        let sliding = CGRect(x: 1500, y: 1010, width: 344, height: 58)
        XCTAssertEqual(NotificationBanners.areas(of: .init(card: sliding), screens: [screen]),
                       [.init(rect: CGRect(x: 1368, y: 1010, width: 360, height: 58))])
    }

    /// Hovered (measured, accessibility coordinates): the banner's frame takes in the close button.
    func testHoveredTheCardAndItsCloseButton() {
        let hovered = NotificationBanners.Node(subrole: "AXNotificationCenterBanner", frame: CGRect(x: 1362, y: 45, width: 350, height: 62), children: [
            .init(subrole: "AXButton", frame: CGRect(x: 1638, y: 75, width: 64, height: 22)),   // Show
            .init(subrole: "AXButton", frame: CGRect(x: 1362, y: 45, width: 20, height: 20)),   // Close
        ])
        let b = NotificationBanners.banners(in: [hovered])
        XCTAssertEqual(b, [.init(card: CGRect(x: 1368, y: 49, width: 344, height: 58), closeButton: CGRect(x: 1362, y: 45, width: 20, height: 20))])
        let plain = NotificationBanners.Node(subrole: "AXNotificationCenterBanner", frame: CGRect(x: 1368, y: 49, width: 344, height: 58))
        XCTAssertEqual(NotificationBanners.banners(in: [plain]), [.init(card: plain.frame)])
        let appKit = NotificationBanners.Banner(card: NotificationBanners.toAppKit(b[0].card, primaryHeight: 1117),
                                                closeButton: NotificationBanners.toAppKit(b[0].closeButton!, primaryHeight: 1117))
        let areas = NotificationBanners.areas(of: appKit, screens: [screen])
        XCTAssertEqual(areas.map(\.cornerRadius), [NotificationBanners.cornerRadius, nil])
        // The close button's own corner patch is dropped where it overlaps the card; the card keeps
        // the three corners the button doesn't touch.
        let holes = areas.map { Hole(rect: $0.rect, isWindow: false, cornerRadius: $0.cornerRadius) }
        let patches = MaskLayout.cornerPatches(screens: [ScreenInfo(frame: screen, menuBarHeight: 33)], holes: holes, radius: 10, keepMenuBar: false)
        XCTAssertEqual(Set(patches.map(\.corner)).count, 3)
    }

    func testOnASecondDisplay() {
        let right = CGRect(x: 1728, y: -200, width: 2560, height: 1440)
        let entering = CGRect(x: 4200, y: 1100, width: 344, height: 58)
        let lane = NotificationBanners.lane(of: entering, screens: [screen, right])
        XCTAssertEqual(lane.maxX, right.maxX)
        XCTAssertEqual(lane.minX, right.maxX - 344 - 16)
        // Off every display: as it is.
        let nowhere = CGRect(x: -900, y: 5000, width: 344, height: 58)
        XCTAssertEqual(NotificationBanners.lane(of: nowhere, screens: [screen, right]), nowhere)
    }

    /// A display to the right (here a 1080p monitor beside a 1728-wide Retina display): a banner
    /// sliding in crosses it, mostly over it at first. Its own display is the left one: the row
    /// there is lit, and the part over the other display too.
    func testSlidingInAcrossADisplayToTheRight() {
        let builtIn = CGRect(x: 0, y: 0, width: 1728, height: 1117)
        let external = CGRect(x: 1728, y: 37, width: 1920, height: 1080)
        let card = CGRect(x: 1637, y: 1010, width: 344, height: 58)   // 91 pt on the built-in, 253 beyond
        let areas = NotificationBanners.areas(of: .init(card: card), screens: [builtIn, external])
        XCTAssertEqual(areas.map(\.rect), [CGRect(x: 1368, y: 1010, width: 360, height: 58),
                                           CGRect(x: 1728, y: 1010, width: 253, height: 58)])
        // At rest on its own display: the card with its corners, as with one display.
        let rest = CGRect(x: 1368, y: 1010, width: 344, height: 58)
        XCTAssertEqual(NotificationBanners.areas(of: .init(card: rest), screens: [builtIn, external]).map(\.cornerRadius),
                       [NotificationBanners.cornerRadius])
    }
}
