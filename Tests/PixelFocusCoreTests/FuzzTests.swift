import XCTest
@testable import PixelFocusCore

/// Throws random and hostile input at every parser and decoder. Passing means "never crashes";
/// the commands' wire format is also reachable by any local process, so this matters.
final class FuzzTests: XCTestCase {
    private var rng = SystemRandomNumberGenerator()

    private let alphabet = Array("abcdefghijklmnopqrstuvwxyz0123456789:|./-?=&%+ \t\n\"{}[],\\vV.é🙂\u{0}")
    private let seeds = ["", ":", "::", "app", "app:", "app:|", "darkness", "darkness:", "update:", "deep-focus:",
                         "login:", "auto-video:", "on:", "on:1h", "on:720", "pixelfocus:", "pixelfocus://", "1.2.3", "v", "v.", "-1", "nan",
                         "inf", "1e309", "99999999999999999999999", "\u{0}"]

    private func randomString(maxLength: Int = 24) -> String {
        if Int.random(in: 0..<4, using: &rng) == 0, let s = seeds.randomElement(using: &rng) {
            return s + String((0..<Int.random(in: 0...4, using: &rng)).map { _ in alphabet.randomElement(using: &rng)! })
        }
        return String((0..<Int.random(in: 0...maxLength, using: &rng)).map { _ in alphabet.randomElement(using: &rng)! })
    }

    func testCommandParsersNeverCrash() {
        for s in seeds { _ = Command(arguments: [s]); _ = Command(arguments: [s, s]) }
        for _ in 0..<20_000 {
            let args = (0..<Int.random(in: 0...4, using: &rng)).map { _ in randomString() }
            if let c = Command(arguments: args) {
                // Whatever parses must survive the trip over the wire unchanged.
                XCTAssertEqual(Command(arguments: [c.wireValue]), c, "\(args)")
            }
            let raw = "pixelfocus:" + randomString()
            if let url = URL(string: raw) { _ = Command(url: url) }
        }
    }

    func testVersionAndReleaseParsingNeverCrash() {
        for _ in 0..<20_000 {
            let s = randomString()
            if let v = AppVersion(s) { XCTAssertEqual(AppVersion(v.description), v) }
            _ = ReleaseInfo.parse(Data(s.utf8))
        }
    }

    func testDecodersRejectGarbage() {
        let blobs: [String] = ["", "null", "[]", "{}", "{\"mode\":{}}", "{\"mode\":{\"pin\":{}}}",
                               "{\"mode\":{\"multi\":{\"_0\":[{\"crop\":{\"rect\":\"x\"}}]}}}",
                               "{\"wattsPerFullCoverage\":\"x\"}", "{\"savedWhByDay\":[1,2]}",
                               "[{\"bundleID\":1}]", "{\"keyCode\":-1}", String(repeating: "[", count: 5000)]
        for b in blobs + (0..<2000).map({ _ in randomString(maxLength: 64) }) {
            let d = Data(b.utf8)
            _ = FocusSessionRecord.decode(d)
            _ = try? JSONDecoder().decode(SavingsModel.self, from: d)
            _ = try? JSONDecoder().decode([AppRule].self, from: d)
            _ = try? JSONDecoder().decode(DeepFocusSession.self, from: d)
            _ = try? JSONDecoder().decode([String: HotKey].self, from: d)
        }
    }

    func testGeometryWithDegenerateInput() {
        let weird: [CGRect] = [.zero, .null, .infinite, CGRect(x: -1e9, y: -1e9, width: 1, height: 1),
                               CGRect(x: 0, y: 0, width: -50, height: -50), CGRect(x: CGFloat.nan, y: 0, width: 10, height: 10),
                               CGRect(x: 0, y: 0, width: 1e12, height: 1e12)]
        let screens = [ScreenInfo(frame: CGRect(x: 0, y: 0, width: 1728, height: 1117), menuBarHeight: 37)]
        for a in weird {
            for b in weird {
                _ = MaskLayout.rects(screens: screens, holes: [a, b], keepMenuBar: true)
                _ = MaskLayout.cornerPatches(screens: screens, holes: [Hole(rect: a, isWindow: true), Hole(rect: b, isWindow: true)],
                                             radius: 16, keepMenuBar: false)
                _ = Geometry.coverage(of: a, in: b)
                _ = WindowSelector.isStrip(a)
                _ = FocusMode.crop(anchor: nil, rect: a).droppingOffscreenCrops(screens: [b])
            }
        }
        _ = MaskLayout.rects(screens: [], holes: [], keepMenuBar: true)
        _ = MaskLayout.coverage(of: [.infinite], on: .zero)
    }

    func testSavingsModelDropsInsaneNumbers() throws {
        let json = #"{"wattsPerFullCoverage":1e308,"calibrations":-4,"savedWhByDay":{"2026-01-01":-5,"2026-01-02":2.5},"lifetimeWh":-1}"#
        let m = try JSONDecoder().decode(SavingsModel.self, from: Data(json.utf8))
        XCTAssertNil(m.wattsPerFullCoverage)
        XCTAssertEqual(m.calibrations, 0)
        XCTAssertEqual(m.savedWh(day: "2026-01-01"), 0)
        XCTAssertEqual(m.totalSavedWh, 2.5)
    }
}
