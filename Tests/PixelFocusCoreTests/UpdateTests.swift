import XCTest
@testable import PixelFocusCore

final class UpdateTests: XCTestCase {
    func testVersionParsingAndOrder() {
        XCTAssertEqual(AppVersion("v1.8.1")?.description, "1.8.1")
        XCTAssertEqual(AppVersion("2")?.description, "2.0.0")
        XCTAssertEqual(AppVersion("1.9.0-beta")?.description, "1.9.0")
        XCTAssertNil(AppVersion("abc")); XCTAssertNil(AppVersion("1..2")); XCTAssertNil(AppVersion(""))
        XCTAssertTrue(AppVersion("1.10.0")! > AppVersion("1.9.9")!)
        XCTAssertTrue(AppVersion("1.8.1")! > AppVersion("1.8")!)
        XCTAssertEqual(AppVersion("1.8")!, AppVersion("v1.8.0")!)
    }

    private func release(_ tag: String, draft: Bool = false, pre: Bool = false,
                         asset: String = "https://github.com/lakkaramnaveen/pixelfocus/releases/download/v1.9.0/PixelFocus-1.9.0.zip",
                         size: Int = 1_125_955) -> ReleaseInfo {
        let json = """
        {"tag_name":"\(tag)","html_url":"https://github.com/lakkaramnaveen/pixelfocus/releases/tag/\(tag)",
         "body":"- one\\n- two","draft":\(draft),"prerelease":\(pre),
         "assets":[{"name":"PixelFocus-1.9.0.zip","browser_download_url":"\(asset)","size":\(size)}]}
        """
        return ReleaseInfo.parse(Data(json.utf8))!
    }

    func testOutcome() {
        XCTAssertEqual(UpdateCheck.outcome(current: "1.8.1", release: release("v1.9.0")), .available(release("v1.9.0")))
        XCTAssertEqual(UpdateCheck.outcome(current: "1.9.0", release: release("v1.9.0")), .upToDate)
        XCTAssertEqual(UpdateCheck.outcome(current: "2.0.0", release: release("v1.9.0")), .upToDate)
        XCTAssertEqual(UpdateCheck.outcome(current: "1.8.1", release: release("v1.9.0", draft: true)), .upToDate)
        XCTAssertEqual(UpdateCheck.outcome(current: "1.8.1", release: release("v1.9.0", pre: true)), .upToDate)
        XCTAssertEqual(UpdateCheck.outcome(current: "1.8.1", release: release("nightly")), .upToDate)
    }

    func testZipAssetMustComeFromTheRepo() {
        XCTAssertNotNil(release("v1.9.0").appZip)
        XCTAssertNil(release("v1.9.0", asset: "https://evil.example/PixelFocus-1.9.0.zip").appZip)
        XCTAssertNil(release("v1.9.0", asset: "http://github.com/lakkaramnaveen/pixelfocus/releases/download/v1.9.0/PixelFocus-1.9.0.zip").appZip)
        XCTAssertNil(release("v1.9.0", asset: "https://github.com/someone/else/releases/download/v1/PixelFocus-1.9.0.zip").appZip)
        XCTAssertNil(release("v1.9.0", size: 12).appZip)
    }

    func testGarbageJSON() {
        XCTAssertNil(ReleaseInfo.parse(Data("{\"message\":\"API rate limit exceeded\"}".utf8)))
        XCTAssertNil(ReleaseInfo.parse(Data()))
    }

    func testDue() {
        let now = Date(timeIntervalSince1970: 2_000_000)
        XCTAssertTrue(UpdateCheck.isDue(lastCheck: nil, now: now))
        XCTAssertFalse(UpdateCheck.isDue(lastCheck: now.addingTimeInterval(-3600), now: now))
        XCTAssertTrue(UpdateCheck.isDue(lastCheck: now.addingTimeInterval(-25 * 3600), now: now))
        XCTAssertTrue(UpdateCheck.isDue(lastCheck: now.addingTimeInterval(3600), now: now))   // clock went back
    }

    func testSummary() {
        XCTAssertEqual(UpdateCheck.summary(of: "a\n\n b \nc", maxLines: 2), "a\nb\n…")
        XCTAssertEqual(UpdateCheck.summary(of: "a\nb"), "a\nb")
    }

    func testUpdateCommand() {
        XCTAssertEqual(Command(arguments: ["update"]), .update(install: false))
        XCTAssertEqual(Command(arguments: ["update", "install"]), .update(install: true))
        XCTAssertEqual(Command(arguments: ["update:install"]), .update(install: true))
        XCTAssertNil(Command(arguments: ["update", "bogus"]))
        XCTAssertEqual(Command(url: URL(string: "pixelfocus://update")!), .update(install: false))
        // A link checks and asks; it never installs without asking. Nor does it touch the login item.
        XCTAssertEqual(Command(url: URL(string: "pixelfocus://update?value=install")!), .update(install: false))
        XCTAssertNil(Command(url: URL(string: "pixelfocus://login?value=off")!))
        XCTAssertNil(Command(url: URL(string: "pixelfocus://uninstall")!))
        for c: Command in [.update(install: false), .update(install: true)] {
            XCTAssertEqual(Command(arguments: [c.wireValue]), c)
        }
    }

    func testAccessibilityReminder() {
        typealias R = AccessibilityReminder
        XCTAssertTrue(R.shouldRemind(trusted: false, grantedVersion: "1.8.1", current: "1.9.0", remindedVersion: nil))
        XCTAssertFalse(R.shouldRemind(trusted: true, grantedVersion: "1.8.1", current: "1.9.0", remindedVersion: nil))
        XCTAssertFalse(R.shouldRemind(trusted: false, grantedVersion: nil, current: "1.9.0", remindedVersion: nil))       // never had it
        XCTAssertFalse(R.shouldRemind(trusted: false, grantedVersion: "1.9.0", current: "1.9.0", remindedVersion: nil))   // turned off on purpose
        XCTAssertFalse(R.shouldRemind(trusted: false, grantedVersion: "1.8.1", current: "1.9.0", remindedVersion: "1.9.0")) // once per version
    }

    func testUpdateTrustPinsOnlyDeveloperID() {
        XCTAssertEqual(UpdateTrust.requirement(teamID: "ABCDE12345", isDeveloperID: true),
                       "identifier \"com.pixelfocus.app\" and anchor apple generic and certificate leaf[subject.OU] = \"ABCDE12345\"")
        XCTAssertNil(UpdateTrust.requirement(teamID: "ABCDE12345", isDeveloperID: false))   // Apple Development / local
        XCTAssertNil(UpdateTrust.requirement(teamID: nil, isDeveloperID: true))             // ad-hoc
        XCTAssertNil(UpdateTrust.requirement(teamID: "abc\" or 1", isDeveloperID: true))      // never interpolate junk
        XCTAssertNil(UpdateTrust.requirement(teamID: "ABCDE1234", isDeveloperID: true))
        XCTAssertTrue(UpdateTrust.isDeveloperID(certificateSummary: "Developer ID Application: Jane Doe (ABCDE12345)"))
        XCTAssertFalse(UpdateTrust.isDeveloperID(certificateSummary: "Apple Development: jane@example.com (XYZ)"))
        XCTAssertFalse(UpdateTrust.isDeveloperID(certificateSummary: nil))
    }
}
