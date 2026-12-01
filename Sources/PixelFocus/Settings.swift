import Foundation
import Combine
import PixelFocusCore

/// Version from Info.plist; also works when the CLI is run through a symlink outside the bundle.
let appVersion: String = {
    let key = "CFBundleShortVersionString"
    if let v = Bundle.main.infoDictionary?[key] as? String { return v }
    var buf = [CChar](repeating: 0, count: 4096)
    guard proc_pidpath(getpid(), &buf, UInt32(buf.count)) > 0 else { return "dev" }
    let app = URL(fileURLWithPath: String(cString: buf)).resolvingSymlinksInPath()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    return Bundle(url: app)?.infoDictionary?[key] as? String ?? "dev"
}()

enum Notify {
    static let name = Notification.Name("com.pixelfocus.command")
}

/// User preferences, persisted to UserDefaults.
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
        ])
        opacity = d.double(forKey: "opacity")
        padding = d.double(forKey: "padding")
        blockClicks = d.bool(forKey: "blockClicks")
        doubleClickExit = d.bool(forKey: "doubleClickExit")
        showHints = d.bool(forKey: "showHints")
        enableOnLaunch = d.bool(forKey: "enableOnLaunch")
        hasOnboarded = d.bool(forKey: "hasOnboarded")

        var keys = Dictionary(uniqueKeysWithValues: HotKeyAction.allCases.map { ($0, $0.defaultKey) })
        if let data = d.data(forKey: "hotKeys"),
           let raw = try? JSONDecoder().decode([String: HotKey].self, from: data) {
            for (k, v) in raw { if let a = HotKeyAction(rawValue: k) { keys[a] = v } }
        }
        hotKeys = keys
    }

    func key(_ a: HotKeyAction) -> HotKey { hotKeys[a] ?? a.defaultKey }

    func resetHotKeys() {
        hotKeys = Dictionary(uniqueKeysWithValues: HotKeyAction.allCases.map { ($0, $0.defaultKey) })
    }

    func resetAll() {
        opacity = 1; padding = 0; blockClicks = true; doubleClickExit = true
        showHints = true; enableOnLaunch = false
        resetHotKeys()
    }
}
