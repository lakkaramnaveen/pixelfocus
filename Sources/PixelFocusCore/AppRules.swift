import Foundation

/// What focus mode does while a particular app is in front.
public enum AppBehavior: String, Codable, CaseIterable, Equatable {
    /// Light the app's whole window (the normal behavior).
    case window
    /// Light only the video player inside the window when there is one (browsers).
    case videoPlayer
    /// Don't black out at all while this app is in front (calls, presenting).
    case noBlackout

    public var title: String {
        switch self {
        case .window: return "Whole window"
        case .videoPlayer: return "Video player only"
        case .noBlackout: return "Don't black out"
        }
    }
}

/// A per-app customization, keyed by bundle identifier.
public struct AppRule: Codable, Equatable, Identifiable {
    public var bundleID: String
    public var name: String
    public var behavior: AppBehavior
    /// Darkness for this app (0.5…1.0); nil = the global setting.
    public var darkness: Double?

    public var id: String { bundleID }

    public init(bundleID: String, name: String, behavior: AppBehavior, darkness: Double? = nil) {
        self.bundleID = bundleID; self.name = name; self.behavior = behavior; self.darkness = darkness
    }
}

public enum AppRules {
    /// Browsers whose pages can hold a video player.
    public static let browsers: Set<String> = [
        "com.google.Chrome", "com.google.Chrome.beta", "com.google.Chrome.canary", "com.apple.Safari",
        "com.apple.SafariTechnologyPreview", "com.microsoft.edgemac", "com.brave.Browser",
        "company.thebrowser.Browser", "org.mozilla.firefox", "com.operasoftware.Opera",
        "com.vivaldi.Vivaldi", "org.chromium.Chromium",
    ]

    /// Apps where blacking out the screen gets in the way (calls, screen sharing).
    public static let callApps: Set<String> = [
        "us.zoom.xos", "com.microsoft.teams2", "com.microsoft.teams", "com.apple.FaceTime",
        "com.cisco.webexmeetingsapp", "com.tinyspeck.slackmacgap.huddle",
    ]

    /// A sensible starting point when the user adds an app.
    public static func suggested(for bundleID: String) -> AppBehavior {
        if browsers.contains(bundleID) { return .videoPlayer }
        if callApps.contains(bundleID) { return .noBlackout }
        return .window
    }

    public static func rule(for bundleID: String?, in rules: [AppRule]) -> AppRule? {
        guard let bundleID else { return nil }
        return rules.first { $0.bundleID == bundleID }
    }

    /// Inserts or replaces the rule for `rule.bundleID`, keeping list order stable.
    public static func upsert(_ rule: AppRule, into rules: inout [AppRule]) {
        if let i = rules.firstIndex(where: { $0.bundleID == rule.bundleID }) { rules[i] = rule }
        else { rules.append(rule) }
    }
}
