import Foundation

/// `pixelfocus doctor`: everything needed to understand a problem report in one place, as
/// plain text. The app fills it in (only the running app knows its Accessibility status and
/// state); this type only formats, so the wording is tested.
public struct DoctorReport: Equatable {
    public enum Signing: Equatable {
        case developerID(team: String), appleDevelopment(team: String), adHoc
    }

    public var version: String
    public var appPath: String
    public var signing: Signing
    public var macOS: String
    public var architecture: String
    public var running: Bool
    /// The rest is only known while the app runs.
    public var accessibilityAllowed: Bool?
    public var openAtLogin: Bool
    public var underLoginAgent: Bool?
    public var focus: String?
    public var displays: Int?
    public var shortcutConflicts: [String]
    public var savingsCalibrated: Bool?
    public var autoUpdateCheck: Bool
    public var lastUpdateCheck: Date?
    public var updateAvailable: String?

    public init(version: String, appPath: String, signing: Signing, macOS: String, architecture: String,
                running: Bool, accessibilityAllowed: Bool? = nil, openAtLogin: Bool, underLoginAgent: Bool? = nil,
                focus: String? = nil, displays: Int? = nil, shortcutConflicts: [String] = [],
                savingsCalibrated: Bool? = nil, autoUpdateCheck: Bool, lastUpdateCheck: Date? = nil,
                updateAvailable: String? = nil) {
        self.version = version; self.appPath = appPath; self.signing = signing; self.macOS = macOS
        self.architecture = architecture; self.running = running; self.accessibilityAllowed = accessibilityAllowed
        self.openAtLogin = openAtLogin; self.underLoginAgent = underLoginAgent; self.focus = focus
        self.displays = displays; self.shortcutConflicts = shortcutConflicts; self.savingsCalibrated = savingsCalibrated
        self.autoUpdateCheck = autoUpdateCheck; self.lastUpdateCheck = lastUpdateCheck; self.updateAvailable = updateAvailable
    }

    /// Lines of "label  value", with a "→" hint under anything that needs action.
    public func lines(now: Date = Date()) -> [String] {
        var out: [String] = []
        func row(_ label: String, _ value: String, fix: String? = nil) {
            out.append(label.padding(toLength: 16, withPad: " ", startingAt: 0) + value)
            if let fix { out.append(String(repeating: " ", count: 16) + "→ " + fix) }
        }
        row("Version", "\(version) (\(architecture), macOS \(macOS))")
        row("App", appPath)
        switch signing {
        case .developerID(let t): row("Signed", "Developer ID (team \(t))")
        case .appleDevelopment(let t):
            row("Signed", "Apple Development (team \(t)); opens on your own Macs")
        case .adHoc:
            row("Signed", "ad-hoc", fix: "Accessibility must be allowed again after each update (see RELEASING.md)")
        }
        guard running else {
            row("Running", "no", fix: "open PixelFocus, then run `pixelfocus doctor` again for the full report")
            row("Open at login", openAtLogin ? "on" : "off")
            return out
        }
        row("Running", underLoginAgent == true ? "yes, under the login agent (restarted if it crashes)" : "yes")
        switch accessibilityAllowed {
        case true?: row("Accessibility", "allowed (video player focus works)")
        case false?: row("Accessibility", "not allowed",
                         fix: "System Settings → Privacy & Security → Accessibility; remove an old PixelFocus entry, then allow it")
        case nil: row("Accessibility", "unknown")
        }
        row("Open at login", openAtLogin ? "on" : "off")
        if let focus { row("Focus", focus) }
        if let displays { row("Displays", "\(displays)") }
        if shortcutConflicts.isEmpty {
            row("Shortcuts", "all registered")
        } else {
            row("Shortcuts", "taken by another app: " + shortcutConflicts.joined(separator: ", "),
                fix: "pick different ones in Settings → Keyboard shortcuts")
        }
        if let savingsCalibrated {
            row("Energy", savingsCalibrated ? "measured" : "not measured yet",
                fix: savingsCalibrated ? nil : "run Measure Power Savings… once, on battery")
        }
        var updates = autoUpdateCheck ? "checked automatically" : "automatic check off"
        if let last = lastUpdateCheck {
            let hours = max(0, Int(min(now.timeIntervalSince(last), 1e7) / 3600))
            updates += hours == 0 ? ", last within the hour" : ", last \(hours) h ago"
        }
        row("Updates", updates, fix: updateAvailable.map { "version \($0) is available: `pixelfocus update`" })
        return out
    }
}
