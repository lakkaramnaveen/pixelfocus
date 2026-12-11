import XCTest
@testable import PixelFocusCore

final class DeepFocusTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 1_000_000)

    func session(_ minutes: Int?, wifiOff: Bool = true, wifiWasOn: Bool = true) -> DeepFocusSession {
        DeepFocusSession(allowedBundleIDs: ["com.apple.iBooksX"], startedAt: t0, minutes: minutes,
                         wifiOff: wifiOff, wifiWasOn: wifiWasOn)
    }

    func testTiming() {
        let s = session(25)
        XCTAssertFalse(s.isExpired(at: t0.addingTimeInterval(24 * 60)))
        XCTAssertTrue(s.isExpired(at: t0.addingTimeInterval(25 * 60)))
        XCTAssertEqual(s.remaining(at: t0.addingTimeInterval(60)), 24 * 60)
        XCTAssertEqual(s.remaining(at: t0.addingTimeInterval(9999)), 0)
        let open = session(nil)
        XCTAssertFalse(open.isExpired(at: .distantFuture))
        XCTAssertNil(open.remaining(at: t0))
    }

    func testAllowed() {
        let s = session(25)
        XCTAssertTrue(s.allows(bundleID: "com.apple.iBooksX", selfBundleID: "com.pixelfocus.app"))
        XCTAssertTrue(s.allows(bundleID: "com.pixelfocus.app", selfBundleID: "com.pixelfocus.app"))
        XCTAssertTrue(s.allows(bundleID: "com.apple.loginwindow", selfBundleID: nil))   // Force Quit stays usable
        XCTAssertTrue(s.allows(bundleID: "com.apple.SecurityAgent", selfBundleID: nil))
        XCTAssertTrue(s.allows(bundleID: nil, selfBundleID: nil))
        XCTAssertFalse(s.allows(bundleID: "com.google.Chrome", selfBundleID: "com.pixelfocus.app"))
        XCTAssertFalse(s.allows(bundleID: "com.apple.finder", selfBundleID: "com.pixelfocus.app"))
    }

    func testWiFiRestoreOnlyWhatWeChanged() {
        XCTAssertTrue(session(25, wifiOff: true, wifiWasOn: true).shouldRestoreWiFi)
        XCTAssertFalse(session(25, wifiOff: true, wifiWasOn: false).shouldRestoreWiFi)   // was already off
        XCTAssertFalse(session(25, wifiOff: false, wifiWasOn: true).shouldRestoreWiFi)   // never touched
    }

    func testCodableRoundTrip() throws {
        let s = session(50)
        let back = try JSONDecoder().decode(DeepFocusSession.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(back, s)
    }

    func testFormat() {
        XCTAssertEqual(DeepFocusSession.format(0), "0 min")
        XCTAssertEqual(DeepFocusSession.format(30), "< 1 min")
        XCTAssertEqual(DeepFocusSession.format(23 * 60), "23 min")
        XCTAssertEqual(DeepFocusSession.format(22 * 60 + 1), "23 min")
        XCTAssertEqual(DeepFocusSession.format(65 * 60), "1 h 05 min")
    }

    func testCommands() {
        XCTAssertEqual(Command(arguments: ["deep-focus"]), .deepFocus(minutes: nil))
        XCTAssertEqual(Command(arguments: ["deep-focus", "50"]), .deepFocus(minutes: 50))
        XCTAssertEqual(Command(arguments: ["deep-focus", "end"]), .deepFocusEnd)
        XCTAssertNil(Command(arguments: ["deep-focus", "0"]))
        XCTAssertNil(Command(arguments: ["deep-focus", "9999"]))
        XCTAssertNil(Command(arguments: ["deep-focus", "soon"]))
        // The same lengths as `on 1h`.
        XCTAssertEqual(Command(arguments: ["deep-focus", "1h"]), .deepFocus(minutes: 60))
        XCTAssertEqual(Command(arguments: ["deep-focus", "45m"]), .deepFocus(minutes: 45))
        XCTAssertEqual(Command(arguments: ["deep-focus", "12h"]), .deepFocus(minutes: 720))
        XCTAssertNil(Command(arguments: ["deep-focus", "13h"]))
        XCTAssertNil(Command(arguments: ["deep-focus", "+30"]))
        XCTAssertNil(Command(arguments: ["deep-focus", "-5"]))
        // A link (any web page can open one) only opens the Deep Focus window, to start from there.
        XCTAssertEqual(Command(url: URL(string: "pixelfocus://deep-focus?value=2h")!), .deepFocus(minutes: nil))
        XCTAssertEqual(Command(url: URL(string: "pixelfocus://deep-focus?value=25")!), .deepFocus(minutes: nil))
        XCTAssertNil(Command(url: URL(string: "pixelfocus://deep-focus?value=99h")!))
        XCTAssertEqual(Command(url: URL(string: "pixelfocus://deep-focus?value=end")!), .deepFocusEnd)
        for c in [Command.deepFocus(minutes: 90), .deepFocus(minutes: nil), .deepFocusEnd] {
            XCTAssertEqual(Command(arguments: [c.wireValue]), c)
        }
        XCTAssertEqual(HotKeyAction.from(id: 6), .deepFocus)
        XCTAssertEqual(Command(arguments: ["login", "on"]), .login(true))
        XCTAssertEqual(Command(arguments: ["login", "off"]), .login(false))
        XCTAssertNil(Command(arguments: ["login"]))
        XCTAssertEqual(Command(arguments: [Command.login(true).wireValue]), .login(true))
    }

    func testImplausibleSessionsAreRejected() {
        let now = Date()
        XCTAssertTrue(DeepFocusSession(allowedBundleIDs: ["a.b"], startedAt: now, minutes: 50, wifiOff: false, wifiWasOn: false).isPlausible)
        XCTAssertTrue(DeepFocusSession(allowedBundleIDs: ["a.b"], startedAt: now, minutes: nil, wifiOff: false, wifiWasOn: false).isPlausible)
        XCTAssertFalse(DeepFocusSession(allowedBundleIDs: [], startedAt: now, minutes: 50, wifiOff: false, wifiWasOn: false).isPlausible)
        XCTAssertFalse(DeepFocusSession(allowedBundleIDs: [""], startedAt: now, minutes: 50, wifiOff: false, wifiWasOn: false).isPlausible)
        var s = DeepFocusSession(allowedBundleIDs: ["a.b"], startedAt: now, minutes: 50, wifiOff: false, wifiWasOn: false)
        s.endsAt = Date(timeIntervalSinceReferenceDate: 1e300)
        XCTAssertFalse(s.isPlausible)
        s.endsAt = now.addingTimeInterval(-60)
        XCTAssertFalse(s.isPlausible)
        // A hand-edited record that decodes fine but is absurd.
        let json = #"{"allowedBundleIDs":["a.b"],"startedAt":0,"endsAt":1e300,"wifiOff":true,"wifiWasOn":true}"#
        let decoded = try? JSONDecoder().decode(DeepFocusSession.self, from: Data(json.utf8))
        XCTAssertEqual(decoded?.isPlausible, false)
    }

    func testFormatNeverTraps() {
        for t in [-1, 0, 30, 59.9, 60, 3600, 1e9, 1e300, .infinity, .nan] as [Double] {
            XCTAssertFalse(DeepFocusSession.format(t).isEmpty)
        }
        XCTAssertEqual(DeepFocusSession.format(.nan), "0 min")
    }
}
