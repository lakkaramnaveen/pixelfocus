import Foundation

/// Deep Focus: a timed, restricted session for reading or studying. Only the chosen apps may
/// come to the front, everything else stays black, and Wi-Fi can be switched off.
///
/// This file holds the pure parts (what's allowed, timing, persistence). The app's
/// `DeepFocusController` enforces them.
public struct DeepFocusSession: Codable, Equatable {
    /// Bundle identifiers of the apps that may be used during the session.
    public var allowedBundleIDs: [String]
    public var startedAt: Date
    /// nil = until ended manually.
    public var endsAt: Date?
    /// Turn Wi-Fi off for the session.
    public var wifiOff: Bool
    /// Wi-Fi state before the session, so we only ever turn back on what we turned off.
    public var wifiWasOn: Bool

    public init(allowedBundleIDs: [String], startedAt: Date, minutes: Int?, wifiOff: Bool, wifiWasOn: Bool) {
        self.allowedBundleIDs = allowedBundleIDs
        self.startedAt = startedAt
        self.endsAt = minutes.map { startedAt.addingTimeInterval(TimeInterval($0) * 60) }
        self.wifiOff = wifiOff
        self.wifiWasOn = wifiWasOn
    }

    public func isExpired(at now: Date) -> Bool {
        endsAt.map { now >= $0 } ?? false
    }

    public func remaining(at now: Date) -> TimeInterval? {
        endsAt.map { max(0, $0.timeIntervalSince(now)) }
    }

    /// Whether Wi-Fi should be turned back on when the session ends.
    public var shouldRestoreWiFi: Bool { wifiOff && wifiWasOn }

    /// May this app come to the front? Our own app and system UI (password prompts, Force
    /// Quit, notifications, screenshots…) are always allowed, so the session can never lock the
    /// user out of the Mac.
    public func allows(bundleID: String?, selfBundleID: String?) -> Bool {
        guard let id = bundleID else { return true }   // processes without a bundle: not apps we can judge
        if id == selfBundleID { return true }
        if DeepFocusSession.systemAllowed.contains(id) { return true }
        return allowedBundleIDs.contains(id)
    }

    /// System UI that must keep working during a session.
    public static let systemAllowed: Set<String> = [
        "com.apple.loginwindow",             // Force Quit (⌥⌘⎋), log out, shutdown dialogs
        "com.apple.SecurityAgent",           // password / Touch ID prompts
        "com.apple.UserNotificationCenter",
        "com.apple.notificationcenterui",
        "com.apple.controlcenter",
        "com.apple.systemuiserver",
        "com.apple.dock",
        "com.apple.Spotlight",
        "com.apple.screencaptureui",
        "com.apple.ScreenSaver.Engine",
        "com.apple.coreservices.uiagent",
        "com.apple.WindowManager",
        "com.apple.accessibility.universalAccessAuthWarn",
        "com.apple.CoreLocationAgent",
    ]

    // MARK: - Formatting

    /// "1 h 05 min", "23 min", "< 1 min".
    public static func format(_ t: TimeInterval) -> String {
        guard t.isFinite, t > 0 else { return "0 min" }
        let mins = Int((min(t, 1e7) / 60).rounded(.up))   // clamp: Int() traps on huge values
        if t < 60 { return "< 1 min" }
        if mins < 60 { return "\(mins) min" }
        return String(format: "%d h %02d min", mins / 60, mins % 60)
    }

    /// Durations offered in the UI (nil = until I end it).
    public static let presetMinutes: [Int?] = [25, 50, 90, nil]

    /// A session read back from disk is used only if it's one we could have written: some
    /// allowed app, and a length within the allowed range. Anything else (a corrupted or
    /// hand-edited record) is dropped, so it can neither lock the Mac nor crash every launch.
    public var isPlausible: Bool {
        guard !allowedBundleIDs.isEmpty, allowedBundleIDs.allSatisfy({ !$0.isEmpty }),
              startedAt.timeIntervalSinceReferenceDate.isFinite else { return false }
        guard let end = endsAt else { return true }
        let length = end.timeIntervalSince(startedAt)
        return length.isFinite && length > 0 && length <= 720 * 60 + 1
    }

    /// Accepts 1…720 minutes.
    public static func validMinutes(_ m: Int) -> Int? { (1...720).contains(m) ? m : nil }
}
