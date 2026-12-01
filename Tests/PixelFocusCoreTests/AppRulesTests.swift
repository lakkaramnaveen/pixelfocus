import XCTest
@testable import PixelFocusCore

final class AppRulesTests: XCTestCase {
    func testSuggestions() {
        XCTAssertEqual(AppRules.suggested(for: "com.google.Chrome"), .videoPlayer)
        XCTAssertEqual(AppRules.suggested(for: "com.apple.Safari"), .videoPlayer)
        XCTAssertEqual(AppRules.suggested(for: "us.zoom.xos"), .noBlackout)
        XCTAssertEqual(AppRules.suggested(for: "com.apple.Terminal"), .window)
    }

    func testLookupAndUpsert() {
        var rules: [AppRule] = []
        AppRules.upsert(AppRule(bundleID: "com.apple.Terminal", name: "Terminal", behavior: .window, darkness: 0.8), into: &rules)
        AppRules.upsert(AppRule(bundleID: "com.google.Chrome", name: "Chrome", behavior: .videoPlayer), into: &rules)
        AppRules.upsert(AppRule(bundleID: "com.apple.Terminal", name: "Terminal", behavior: .noBlackout), into: &rules)
        XCTAssertEqual(rules.map(\.bundleID), ["com.apple.Terminal", "com.google.Chrome"])   // order kept
        XCTAssertEqual(AppRules.rule(for: "com.apple.Terminal", in: rules)?.behavior, .noBlackout)
        XCTAssertNil(AppRules.rule(for: "com.apple.Terminal", in: rules)?.darkness)
        XCTAssertNil(AppRules.rule(for: nil, in: rules))
        XCTAssertNil(AppRules.rule(for: "com.apple.finder", in: rules))
    }

    func testAppRuleCommand() {
        XCTAssertEqual(Command(arguments: ["app", "com.apple.Terminal", "window", "80"]),
                       .appRule(bundleID: "com.apple.Terminal", behavior: .window, darkness: 0.8))
        XCTAssertEqual(Command(arguments: ["app", "com.google.Chrome", "video"]),
                       .appRule(bundleID: "com.google.Chrome", behavior: .videoPlayer, darkness: nil))
        XCTAssertEqual(Command(arguments: ["app", "us.zoom.xos", "off"]),
                       .appRule(bundleID: "us.zoom.xos", behavior: .noBlackout, darkness: nil))
        XCTAssertEqual(Command(arguments: ["app", "com.apple.Terminal", "remove"]),
                       .appRule(bundleID: "com.apple.Terminal", behavior: nil, darkness: nil))
        XCTAssertNil(Command(arguments: ["app", "com.apple.Terminal"]))
        XCTAssertNil(Command(arguments: ["app", "Terminal", "window"]))            // needs a bundle id
        XCTAssertNil(Command(arguments: ["app", "com.apple.Terminal", "blue"]))
        XCTAssertNil(Command(arguments: ["app", "com.apple.Terminal", "window", "20"]))
        for c in [Command.appRule(bundleID: "com.apple.Terminal", behavior: .window, darkness: 0.8),
                  .appRule(bundleID: "a.b", behavior: .noBlackout, darkness: nil),
                  .appRule(bundleID: "a.b", behavior: nil, darkness: nil)] {
            XCTAssertEqual(Command(arguments: [c.wireValue]), c)
        }
    }

    func testCodable() throws {
        let rules = [AppRule(bundleID: "a", name: "A", behavior: .videoPlayer, darkness: 0.7),
                     AppRule(bundleID: "b", name: "B", behavior: .noBlackout)]
        XCTAssertEqual(try JSONDecoder().decode([AppRule].self, from: JSONEncoder().encode(rules)), rules)
    }
}
