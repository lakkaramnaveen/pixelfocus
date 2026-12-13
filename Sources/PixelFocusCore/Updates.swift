import Foundation

/// A "major.minor.patch" version, compared numerically (1.10.0 > 1.9.2). A leading "v" and any
/// pre-release/build suffix ("1.9.0-beta", "1.9.0+42") are ignored.
public struct AppVersion: Comparable, CustomStringConvertible, Sendable {
    public var parts: [Int]

    public init?(_ string: String) {
        var s = Substring(string.trimmingCharacters(in: .whitespaces))
        if s.first == "v" || s.first == "V" { s = s.dropFirst() }
        if let cut = s.firstIndex(where: { $0 == "-" || $0 == "+" }) { s = s[..<cut] }
        let pieces = s.split(separator: ".", omittingEmptySubsequences: false)
        let nums = pieces.compactMap { Int($0) }.filter { $0 >= 0 }
        guard !nums.isEmpty, nums.count == pieces.count, nums.count <= 4 else { return nil }
        parts = nums
        while parts.count < 3 { parts.append(0) }
    }

    public static func < (a: AppVersion, b: AppVersion) -> Bool {
        let n = max(a.parts.count, b.parts.count)
        for i in 0..<n {
            let x = i < a.parts.count ? a.parts[i] : 0
            let y = i < b.parts.count ? b.parts[i] : 0
            if x != y { return x < y }
        }
        return false
    }

    public static func == (a: AppVersion, b: AppVersion) -> Bool { !(a < b) && !(b < a) }

    public var description: String { parts.map(String.init).joined(separator: ".") }
}

/// The parts of a GitHub release (`GET /repos/{owner}/{repo}/releases/latest`) we use.
public struct ReleaseInfo: Decodable, Equatable, Sendable {
    public struct Asset: Decodable, Equatable, Sendable {
        public var name: String
        public var url: URL
        public var size: Int
        enum CodingKeys: String, CodingKey { case name, size, url = "browser_download_url" }
        public init(name: String, url: URL, size: Int) { self.name = name; self.url = url; self.size = size }
    }

    public var tag: String
    public var page: URL
    public var notes: String
    public var draft: Bool
    public var prerelease: Bool
    public var assets: [Asset]

    enum CodingKeys: String, CodingKey {
        case tag = "tag_name", page = "html_url", notes = "body", draft, prerelease, assets
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tag = try c.decode(String.self, forKey: .tag)
        page = try c.decode(URL.self, forKey: .page)
        notes = try c.decodeIfPresent(String.self, forKey: .notes) ?? ""
        draft = try c.decodeIfPresent(Bool.self, forKey: .draft) ?? false
        prerelease = try c.decodeIfPresent(Bool.self, forKey: .prerelease) ?? false
        assets = try c.decodeIfPresent([Asset].self, forKey: .assets) ?? []
    }

    public static func parse(_ data: Data) -> ReleaseInfo? { try? JSONDecoder().decode(ReleaseInfo.self, from: data) }

    public var version: AppVersion? { AppVersion(tag) }

    /// The app zip CI attaches ("PixelFocus-1.9.0.zip"), only from GitHub's own download host,
    /// and only of a plausible size (a real build is ~1 MB).
    public var appZip: Asset? {
        assets.first { a in
            a.name.hasPrefix("PixelFocus-") && a.name.hasSuffix(".zip")
                && a.url.scheme == "https" && a.url.host == "github.com"
                && a.url.path.hasPrefix(UpdateCheck.downloadPathPrefix)
                && (10_000...100_000_000).contains(a.size)
        }
    }
}

public enum UpdateCheck {
    public static let repo = "lakkaramnaveen/pixelfocus"
    public static let latestURL = URL(string: "https://api.github.com/repos/\(repo)/releases/latest")!
    public static let downloadPathPrefix = "/\(repo)/releases/download/"
    /// Automatic checks at most this often.
    public static let interval: TimeInterval = 24 * 3600

    public enum Outcome: Equatable, Sendable {
        case upToDate
        case available(ReleaseInfo)
    }

    /// Whether `release` should be offered to someone running `current`.
    public static func outcome(current: String, release: ReleaseInfo) -> Outcome {
        guard !release.draft, !release.prerelease,
              let new = release.version, let cur = AppVersion(current), new > cur else { return .upToDate }
        return .available(release)
    }

    public static func isDue(lastCheck: Date?, now: Date) -> Bool {
        guard let last = lastCheck else { return true }
        // A clock set backwards shouldn't stop checks for good.
        return now.timeIntervalSince(last) >= interval || now < last
    }

    /// The first few lines of the release notes, for the update dialog.
    public static func summary(of notes: String, maxLines: Int = 8) -> String {
        let lines = notes.split(separator: "\n", omittingEmptySubsequences: true)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        let shown = lines.prefix(maxLines).joined(separator: "\n")
        return lines.count > maxLines ? shown + "\n…" : shown
    }
}

/// Builds aren't signed with a developer certificate, so macOS ties the Accessibility grant to
/// one exact build: after an update the old entry still shows as allowed but no longer applies.
/// We remember the last version that had access and, once per version, explain how to fix it.
public enum AccessibilityReminder {
    public static func shouldRemind(trusted: Bool, grantedVersion: String?, current: String,
                                    remindedVersion: String?) -> Bool {
        guard !trusted, let granted = grantedVersion, granted != current else { return false }
        return remindedVersion != current
    }
}

/// Who may sign an update. Once PixelFocus is signed with a Developer ID, an update must be
/// signed by the same team: then even a compromised GitHub account or release can't push a
/// build that runs. Ad-hoc and "Apple Development" (local) builds aren't pinned, so they can
/// still update from unsigned releases.
public enum UpdateTrust {
    public static let bundleID = "com.pixelfocus.app"

    /// The code requirement a downloaded app must satisfy, or nil for no team pinning.
    public static func requirement(teamID: String?, isDeveloperID: Bool) -> String? {
        guard isDeveloperID, let team = teamID,
              team.count == 10, team.allSatisfy({ $0.isASCII && ($0.isUppercase || $0.isNumber) }) else { return nil }
        return "identifier \"\(bundleID)\" and anchor apple generic and certificate leaf[subject.OU] = \"\(team)\""
    }

    /// A Developer ID Application certificate's subject summary looks like
    /// "Developer ID Application: Name (TEAMID)".
    public static func isDeveloperID(certificateSummary: String?) -> Bool {
        certificateSummary?.hasPrefix("Developer ID Application:") == true
    }
}
