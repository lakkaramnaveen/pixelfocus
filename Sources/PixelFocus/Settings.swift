import Foundation
import Combine
import PixelFocusCore

/// The `.app` bundle containing this executable, resolved from the real process path, so it is
/// correct even when the CLI runs through a symlink such as /opt/homebrew/bin/pixelfocus.
let enclosingAppURL: URL? = {
    var buf = [CChar](repeating: 0, count: 4096)
    guard proc_pidpath(getpid(), &buf, UInt32(buf.count)) > 0 else { return nil }
    let app = URL(fileURLWithPath: String(cString: buf)).resolvingSymlinksInPath()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    return app.pathExtension == "app" ? app : nil
}()

/// Version from Info.plist (works for the CLI too, via `enclosingAppURL`).
let appVersion: String = {
    let key = "CFBundleShortVersionString"
    if let v = Bundle.main.infoDictionary?[key] as? String { return v }
    return enclosingAppURL.flatMap { Bundle(url: $0)?.infoDictionary?[key] as? String } ?? "dev"
}()

/// Inter-process commands from the `pixelfocus` CLI to the running app.
///
/// Distributed notifications are visible to every process of the logged-in user. That's
/// acceptable here: the worst a local process can do is toggle the overlay, which it could
/// also do by simply running the CLI.
enum Notify {
    static let name = Notification.Name("com.pixelfocus.command")
    static let reply = Notification.Name("com.pixelfocus.reply")
}

/// What the menu bar shows next to the icon.
enum MenuBarCounter: String, CaseIterable {
    case allTime, today, now, off
    var title: String {
        switch self {
        case .allTime: return "Energy saved, all time"
        case .today: return "Energy saved today"
        case .now: return "Watts being saved now"
        case .off: return "Icon only"
        }
    }
}

/// User preferences, persisted to UserDefaults (domain `com.pixelfocus.app`).
/// Every property is `@Published` so SwiftUI and the controllers react to changes immediately.
final class Settings: ObservableObject {
    static let shared = Settings()
    private let d = UserDefaults.standard

    @Published var opacity: Double        { didSet { d.set(opacity, forKey: "opacity") } }
    @Published var padding: Double        { didSet { d.set(padding, forKey: "padding") } }
    @Published var blockClicks: Bool      { didSet { d.set(blockClicks, forKey: "blockClicks") } }
    @Published var doubleClickExit: Bool  { didSet { d.set(doubleClickExit, forKey: "doubleClickExit") } }
    @Published var showHints: Bool        { didSet { d.set(showHints, forKey: "showHints") } }
    @Published var enableOnLaunch: Bool   { didSet { d.set(enableOnLaunch, forKey: "enableOnLaunch") } }
    @Published var hasOnboarded: Bool     { didSet { d.set(hasOnboarded, forKey: "hasOnboarded") } }
    @Published var keepMenuBar: Bool      { didSet { d.set(keepMenuBar, forKey: "keepMenuBar") } }
    /// Black out only the laptop's own display; external monitors stay normal.
    @Published var builtInOnly: Bool      { didSet { d.set(builtInOnly, forKey: "builtInOnly") } }
    /// Displays switched off one by one (their UUIDs, see `NSScreen.displayUUID`): left as they are.
    @Published var uncoveredDisplays: Set<String> { didSet { d.set(uncoveredDisplays.sorted(), forKey: "uncoveredDisplays") } }
    @Published var autoOnBattery: Bool    { didSet { d.set(autoOnBattery, forKey: "autoOnBattery") } }
    /// Battery automation waits for this charge level (0 = as soon as you unplug; else 10…90).
    @Published var autoOnBatteryBelow: Int { didSet { d.set(autoOnBatteryBelow, forKey: "autoOnBatteryBelow") } }
    static let batteryThresholds = [0, 10, 20, 30, 40, 50, 60, 70, 80, 90]
    @Published var autoVideo: AutoVideoMode { didSet { d.set(autoVideo.rawValue, forKey: "autoVideo") } }
    /// Light only the video player (not the whole window) when focusing on a video.
    /// Needs Accessibility permission; without it we fall back to the whole window.
    @Published var videoOnly: Bool        { didSet { d.set(videoOnly, forKey: "videoOnly") } }
    /// Point at the Dock's edge to light the Dock while focus mode is on.
    @Published var revealDock: Bool       { didSet { d.set(revealDock, forKey: "revealDock") } }
    /// Slide the lit area between windows and fade the blackout in and out
    /// (never while dragging, and never with Reduce Motion on).
    @Published var animations: Bool       { didSet { d.set(animations, forKey: "animations") } }
    /// After 50 minutes of focus without a pause, suggest a short break.
    @Published var breakReminder: Bool    { didSet { d.set(breakReminder, forKey: "breakReminder") } }
    /// Black out the desktop showing through a window's rounded corners.
    @Published var roundCorners: Bool     { didSet { d.set(roundCorners, forKey: "roundCorners") } }
    /// Per-app customizations (behavior and darkness), in the order the user added them.
    @Published var menuBarCounter: MenuBarCounter { didSet { d.set(menuBarCounter.rawValue, forKey: "menuBarCounter") } }
    @Published var appRules: [AppRule]    { didSet { d.set(try? JSONEncoder().encode(appRules), forKey: "appRules") } }
    /// Last-used Deep Focus duration in minutes (0 = until ended) and Wi-Fi choice.
    @Published var deepFocusMinutes: Int  { didSet { d.set(deepFocusMinutes, forKey: "deepFocusMinutes") } }
    @Published var deepFocusWiFiOff: Bool { didSet { d.set(deepFocusWiFiOff, forKey: "deepFocusWiFiOff") } }
    /// Look for a new release about once a day (an anonymous request to GitHub).
    @Published var autoCheckUpdates: Bool { didSet { d.set(autoCheckUpdates, forKey: "autoCheckUpdates") } }
    var lastUpdateCheck: Date? {
        get { d.object(forKey: "lastUpdateCheck") as? Date }
        set { d.set(newValue, forKey: "lastUpdateCheck") }
    }
    @Published var hotKeys: [HotKeyAction: HotKey] {
        didSet {
            let raw = Dictionary(uniqueKeysWithValues: hotKeys.map { ($0.key.rawValue, $0.value) })
            d.set(try? JSONEncoder().encode(raw), forKey: "hotKeys")
        }
    }

    private init() {
        d.register(defaults: [
            "opacity": 1.0, "padding": 0.0, "blockClicks": true, "doubleClickExit": true,
            "showHints": true, "enableOnLaunch": false, "hasOnboarded": false,
            "keepMenuBar": false, "builtInOnly": false, "autoOnBattery": false, "autoVideo": AutoVideoMode.onBattery.rawValue,
            "videoOnly": true, "roundCorners": true, "revealDock": true, "animations": true, "breakReminder": true, "deepFocusMinutes": 50, "deepFocusWiFiOff": false, "autoCheckUpdates": true,
        ])
        // Validate numbers read back from disk: a hand-edited or corrupted value (NaN, 0, 1e30, -5)
        // must not reach the mask's alpha, the hole's padding, or an Int() conversion.
        opacity = Self.clamp(d.double(forKey: "opacity"), 0.5...1.0, fallback: 1.0)
        padding = Self.clamp(d.double(forKey: "padding"), 0...40, fallback: 0)
        blockClicks = d.bool(forKey: "blockClicks")
        doubleClickExit = d.bool(forKey: "doubleClickExit")
        showHints = d.bool(forKey: "showHints")
        enableOnLaunch = d.bool(forKey: "enableOnLaunch")
        hasOnboarded = d.bool(forKey: "hasOnboarded")
        keepMenuBar = d.bool(forKey: "keepMenuBar")
        builtInOnly = d.bool(forKey: "builtInOnly")
        uncoveredDisplays = Set((d.array(forKey: "uncoveredDisplays") as? [String] ?? []).filter { !$0.isEmpty && $0.count <= 64 })
        autoOnBattery = d.bool(forKey: "autoOnBattery")
        let below = d.integer(forKey: "autoOnBatteryBelow")
        autoOnBatteryBelow = Self.batteryThresholds.contains(below) ? below : 0
        autoVideo = AutoVideoMode(rawValue: d.string(forKey: "autoVideo") ?? "") ?? .onBattery
        videoOnly = d.bool(forKey: "videoOnly")
        roundCorners = d.bool(forKey: "roundCorners")
        revealDock = d.bool(forKey: "revealDock")
        animations = d.bool(forKey: "animations")
        breakReminder = d.bool(forKey: "breakReminder")
        menuBarCounter = MenuBarCounter(rawValue: d.string(forKey: "menuBarCounter") ?? "") ?? .allTime
        appRules = (d.data(forKey: "appRules").flatMap { try? JSONDecoder().decode([AppRule].self, from: $0) } ?? [])
            .filter { !$0.bundleID.isEmpty }
            .map { r in var r = r; r.darkness = r.darkness.flatMap { $0.isFinite ? Self.clamp($0, 0.5...1.0, fallback: 1) : nil }; return r }
        let minutes = d.integer(forKey: "deepFocusMinutes")
        deepFocusMinutes = minutes == 0 ? 0 : (DeepFocusSession.validMinutes(minutes) ?? 50)
        deepFocusWiFiOff = d.bool(forKey: "deepFocusWiFiOff")
        autoCheckUpdates = d.bool(forKey: "autoCheckUpdates")

        var keys = Dictionary(uniqueKeysWithValues: HotKeyAction.allCases.map { ($0, $0.defaultKey) })
        if let data = d.data(forKey: "hotKeys"),
           let raw = try? JSONDecoder().decode([String: HotKey].self, from: data) {
            for (k, v) in raw { if let a = HotKeyAction(rawValue: k) { keys[a] = v } }
        }
        hotKeys = keys
    }

    /// A stored number outside what the app itself can set (UI, CLI) is corruption, not a choice:
    /// use the default rather than the nearest edge (opacity 0 would mean an invisible blackout).
    static func clamp(_ v: Double, _ range: ClosedRange<Double>, fallback: Double) -> Double {
        v.isFinite && range.contains(v) ? v : fallback
    }

    func key(_ a: HotKeyAction) -> HotKey { hotKeys[a] ?? a.defaultKey }

    func resetHotKeys() {
        hotKeys = Dictionary(uniqueKeysWithValues: HotKeyAction.allCases.map { ($0, $0.defaultKey) })
    }

    func resetAll() {
        opacity = 1; padding = 0; blockClicks = true; doubleClickExit = true
        showHints = true; enableOnLaunch = false; keepMenuBar = false; builtInOnly = false; uncoveredDisplays = []; autoOnBattery = false; autoOnBatteryBelow = 0
        autoVideo = .onBattery; videoOnly = true; roundCorners = true; revealDock = true; animations = true; breakReminder = true; autoCheckUpdates = true
        resetHotKeys()
    }
}
