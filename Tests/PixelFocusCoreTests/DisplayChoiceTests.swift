import XCTest
@testable import PixelFocusCore

/// Turning the black off on one display at a time (menu, Settings, `pixelfocus display <n> off`).
final class DisplayChoiceTests: XCTestCase {
    let builtIn = ScreenInfo(frame: CGRect(x: 0, y: 0, width: 1728, height: 1117), menuBarHeight: 33,
                             isBuiltIn: true, id: "B", name: "Built-in Retina Display")
    let samsung = ScreenInfo(frame: CGRect(x: 1728, y: 37, width: 1920, height: 1080), menuBarHeight: 0,
                             id: "S", name: "SAMSUNG")
    let dell = ScreenInfo(frame: CGRect(x: -2560, y: 0, width: 2560, height: 1440), menuBarHeight: 0,
                          id: "D", name: "DELL")
    var all: [ScreenInfo] { [builtIn, samsung, dell] }

    func testEveryDisplayByDefault() {
        XCTAssertEqual(ScreenInfo.toCover(all, builtInOnly: false).map(\.id), ["B", "S", "D"])
    }

    func testOneDisplaySwitchedOff() {
        XCTAssertEqual(ScreenInfo.toCover(all, builtInOnly: false, uncovered: ["S"]).map(\.id), ["B", "D"])
        XCTAssertFalse(samsung.isCovered(builtInOnly: false, uncovered: ["S"]))
        XCTAssertTrue(dell.isCovered(builtInOnly: false, uncovered: ["S"]))
    }

    func testBuiltInOnlyStillWorks() {
        XCTAssertEqual(ScreenInfo.toCover(all, builtInOnly: true).map(\.id), ["B"])
        // The built-in one can be switched off too: then nothing is blacked out.
        XCTAssertEqual(ScreenInfo.toCover(all, builtInOnly: true, uncovered: ["B"]).map(\.id), [])
    }

    func testDisplayWithoutIdentityIsAlwaysCovered() {
        let unknown = ScreenInfo(frame: .zero, menuBarHeight: 0)
        XCTAssertTrue(unknown.isCovered(builtInOnly: false, uncovered: [""]))
    }

    func testSwitchingOffAndOn() {
        var r = ScreenInfo.setting(samsung, covered: false, among: all, builtInOnly: false, uncovered: [])
        XCTAssertEqual(r.uncovered, ["S"]); XCTAssertFalse(r.builtInOnly)
        r = ScreenInfo.setting(samsung, covered: true, among: all, builtInOnly: false, uncovered: r.uncovered)
        XCTAssertEqual(r.uncovered, [])
    }

    /// "Built-in only" on, then one external display switched on: only that one joins, the
    /// other external displays stay as they were.
    func testSwitchingAnExternalOnWhileBuiltInOnly() {
        let r = ScreenInfo.setting(samsung, covered: true, among: all, builtInOnly: true, uncovered: [])
        XCTAssertFalse(r.builtInOnly)
        XCTAssertEqual(r.uncovered, ["D"])
        XCTAssertEqual(ScreenInfo.toCover(all, builtInOnly: r.builtInOnly, uncovered: r.uncovered).map(\.id), ["B", "S"])
    }

    func testSwitchingTheBuiltInOffWhileBuiltInOnlyKeepsIt() {
        let r = ScreenInfo.setting(builtIn, covered: false, among: all, builtInOnly: true, uncovered: [])
        XCTAssertTrue(r.builtInOnly)
        XCTAssertEqual(r.uncovered, ["B"])
    }

    func testListing() {
        let lines = ScreenInfo.listing(all, builtInOnly: false, uncovered: ["S"])
        XCTAssertEqual(lines, [
            "1  Built-in Retina Display (built-in, 1728×1117): blacked out",
            "2  SAMSUNG (1920×1080): left as is",
            "3  DELL (2560×1440): blacked out",
        ])
        let unnamed = ScreenInfo(frame: CGRect(x: 0, y: 0, width: 800, height: 600), menuBarHeight: 0)
        XCTAssertEqual(ScreenInfo.listing([unnamed], builtInOnly: false, uncovered: []), ["1  Display 1 (800×600): blacked out"])
    }

    func testCommands() {
        XCTAssertEqual(Command(arguments: ["displays"]), .displays)
        XCTAssertEqual(Command(arguments: ["display", "2", "off"]), .display(index: 2, on: false))
        XCTAssertEqual(Command(arguments: ["display", "1", "ON"]), .display(index: 1, on: true))
        XCTAssertEqual(Command(arguments: ["display:3:on"]), .display(index: 3, on: true))
        XCTAssertEqual(Command(url: URL(string: "pixelfocus://display?value=2:off")!), .display(index: 2, on: false))
        for c in [Command.displays, .display(index: 2, on: false), .display(index: 16, on: true)] {
            XCTAssertEqual(Command(arguments: [c.wireValue]), c, "wire round trip of \(c)")
        }
        for bad in [["display"], ["display", "2"], ["display", "0", "on"], ["display", "17", "off"],
                    ["display", "x", "on"], ["display", "2", "maybe"], ["display:2"], ["display:2:on:extra"],
                    ["display", "2", "on", "extra"]] {
            XCTAssertNil(Command(arguments: bad), "\(bad) must be rejected")
        }
    }

    func testUsageOfOneCommand() {
        let help = """
        Usage: pixelfocus <command>
          on | off | toggle   turn focus mode on / off
          on <minutes>        turn on, and off again after that long
          displays            list the displays
          display <n> <on|off>
                              black out display n, or leave it as is
          darkness <50-100>   set blackout strength
        The same commands work as links
        """
        XCTAssertEqual(Command.usage(of: "display", in: help),
                       "  display <n> <on|off>\n                      black out display n, or leave it as is")
        XCTAssertEqual(Command.usage(of: "on", in: help),
                       "  on | off | toggle   turn focus mode on / off\n  on <minutes>        turn on, and off again after that long")
        XCTAssertEqual(Command.usage(of: "toggle", in: help), "  on | off | toggle   turn focus mode on / off")
        XCTAssertEqual(Command.usage(of: "darkness", in: help), "  darkness <50-100>   set blackout strength")
        XCTAssertNil(Command.usage(of: "frobnicate", in: help))
        XCTAssertNil(Command.usage(of: "turn", in: help))      // a word of a description
        XCTAssertNil(Command.usage(of: "links", in: help))
    }

    /// Darkness takes plain decimals only: not hexadecimal, exponents, signs or "nan".
    func testDarknessOnlyPlainDecimals() {
        XCTAssertEqual(Command(arguments: ["darkness", "80"]), .darkness(0.8))
        XCTAssertEqual(Command(arguments: ["darkness", "0.8"]), .darkness(0.8))
        XCTAssertEqual(Command(arguments: ["darkness:0.8"]), .darkness(0.8))
        XCTAssertEqual(Command(arguments: ["darkness", "80.5"]), .darkness(0.805))
        for bad in ["0x50", "8e1", "nan", "inf", "+80", "-0", "80.", ".8", "８０", "80 ", "1e309"] {
            XCTAssertNil(Command(arguments: ["darkness", bad]), bad)
        }
        XCTAssertNil(Command(arguments: ["app", "com.x", "window", "0x50"]))
        XCTAssertNotNil(Command(arguments: ["app", "com.x", "window", "80"]))
    }
}

final class MenuBarHeightTests: XCTestCase {
    func testReportedHeightWins() {
        XCTAssertEqual(ScreenInfo.menuBarHeight(reported: 33, whenHidden: 24, hasMenuBar: true), 33)
        XCTAssertEqual(ScreenInfo.menuBarHeight(reported: 24, whenHidden: 37, hasMenuBar: false), 24)
    }

    func testAutoHiddenMenuBarKeepsItsUsualHeight() {
        // Pointing at the top drops it down there: "Keep menu bar visible" must keep that strip.
        XCTAssertEqual(ScreenInfo.menuBarHeight(reported: 0, whenHidden: 32, hasMenuBar: true), 32)
        let s = ScreenInfo(frame: CGRect(x: 0, y: 0, width: 1000, height: 800),
                           menuBarHeight: ScreenInfo.menuBarHeight(reported: 0, whenHidden: 24, hasMenuBar: true))
        let rects = MaskLayout.rects(screens: [s], holes: [], keepMenuBar: true)
        XCTAssertFalse(rects.contains { $0.intersects(CGRect(x: 0, y: 776, width: 1000, height: 24)) }, "the strip stays clear")
    }

    func testNoMenuBarNoStrip() {
        // "Displays have separate Spaces" off: a second display has no menu bar to keep.
        XCTAssertEqual(ScreenInfo.menuBarHeight(reported: 0, whenHidden: 24, hasMenuBar: false), 0)
    }
}
