import XCTest
@testable import PixelFocusCore

/// Hostile and random input through both parsers: nothing may crash, and whatever parses must
/// arrive at the running app as the same command (it travels as `wireValue`).
final class CommandFuzzTests: XCTestCase {
    static let words = ["on", "off", "toggle", "pin", "follow", "crop", "video", "add", "settings", "status",
                        "doctor", "savings", "stats", "measure", "quit", "uninstall", "darkness", "deep-focus",
                        "login", "auto-video", "update", "app", "ON", "Darkness", "", ":", "|", "?", "=",
                        "app:", "app:|", "com.a.b", "com.x|y", "com.x:y", "window", "video", "remove", "75",
                        "0.5", "1", "100", "1e2", "nan", "inf", "-0", "+30", "1h", "13h", "25m", "٢٥", "🙂",
                        " 30", "30 ", "end", "install", "always", "battery", "true", "%20", "a=b", "value"]

    func randomString<G: RandomNumberGenerator>(_ g: inout G) -> String {
        let n = Int.random(in: 0...3, using: &g)
        return (0..<n).map { _ in Self.words.randomElement(using: &g)! }
            .joined(separator: ["", ":", "|", " ", "?value=", "&value="].randomElement(using: &g)!)
    }

    func check(_ c: Command, _ input: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(Command(arguments: [c.wireValue]), c, "\(input) → \(c.wireValue)", file: file, line: line)
    }

    func testRandomArgumentsAndLinks() {
        var g = SystemRandomNumberGenerator()
        for _ in 0..<50_000 {
            let args = (0..<Int.random(in: 0...4, using: &g)).map { _ in randomString(&g) }
            if let c = Command(arguments: args) { check(c, args.description) }
            let s = "pixelfocus:" + (Bool.random(using: &g) ? "//" : "") + randomString(&g)
            if let url = URL(string: s), let c = Command(url: url) { check(c, s) }
        }
    }
}

extension CommandFuzzTests {
    func testAppRulesSurviveTheWire() {
        for bad in ["com.x|y", "com.x:y", "com.a.b|window|0.9", "a.b ", "com.é.x", "com.a/b"] {
            XCTAssertNil(Command(arguments: ["app", bad, "window"]), bad)
        }
        for id in ["COM.Apple.Safari", "org.mozilla.firefox", "com.google.Chrome.app.abc-def", "com.x_y.z"] {
            XCTAssertNotNil(Command(arguments: ["app", id, "window"]), id)
            for b in ["window", "video", "off", "remove"] {
                if let c = Command(arguments: ["app", id, b]) { check(c, id) }
                if let c = Command(arguments: ["app", id, b, "80"]) { check(c, id) }
            }
        }
    }
}
