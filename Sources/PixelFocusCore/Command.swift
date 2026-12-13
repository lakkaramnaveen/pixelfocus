import Foundation

/// Every externally triggerable action. One parser serves the CLI (`pixelfocus darkness 80`),
/// the URL scheme (`pixelfocus://darkness?value=80`, usable from Shortcuts, Raycast, Alfred,
/// Stream Deck…) and the wire format between the CLI and the running app.
public enum Command: Equatable {
    case on, off, toggle, pin, follow, crop, video, add, settings, status, doctor, savings, stats, measure, quit, uninstall
    /// Turn on, and back off after this many minutes (1…720). `pixelfocus on 25`
    case onFor(minutes: Int)
    /// Blackout opacity, 0.5…1.0.
    case darkness(Double)
    /// Video automation mode.
    case autoVideo(AutoVideoMode)
    /// Start a Deep Focus session with the frontmost app (minutes; nil = until ended).
    case deepFocus(minutes: Int?)
    /// End the Deep Focus session.
    case deepFocusEnd
    /// Check for a new version; `install` skips the confirmation and installs it if there is one.
    case update(install: Bool)
    /// Open at login on/off.
    case login(Bool)
    /// Per-app rule: behavior nil = remove the rule. `pixelfocus app <bundle-id> <window|video|off|remove> [darkness]`
    case appRule(bundleID: String, behavior: AppBehavior?, darkness: Double?)
    /// Lists the displays and whether each is blacked out. `pixelfocus displays`
    case displays
    /// Blacks out display `index` (1-based, as `displays` numbers them) or leaves it as is.
    /// `pixelfocus display 2 off`
    case display(index: Int, on: Bool)


    /// Parses CLI-style input: `["on"]`, `["darkness", "80"]`, or the wire form `["darkness:0.8"]`.
    public init?(arguments: [String]) {
        guard let first = arguments.first?.lowercased() else { return nil }
        // Multi-value: `app <bundle-id> <behavior> [darkness]`, wire form `app:<bundle-id>|<behavior>|<darkness>`.
        if first == "app" || first.hasPrefix("app:") {
            let fields = first == "app"
                ? Array(arguments.dropFirst())
                : arguments[0].dropFirst(4).split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            guard let rule = Command.parseAppRule(fields) else { return nil }
            self = rule
            return
        }
        // `display <n> <on|off>`: two values, sent as `display:<n>:<on|off>`.
        if first == "display", arguments.count == 3 {
            self.init(name: "display", value: "\(arguments[1]):\(arguments[2])")
            return
        }
        // Keep empty pieces: "" or ":" must parse to "unknown", never index into an empty array.
        let parts = first.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        guard let name = parts.first, !name.isEmpty else { return nil }
        let value = parts.count > 1 ? parts[1] : arguments.dropFirst().first
        self.init(name: name, value: value)
    }

    /// Parses `pixelfocus://<command>[?value=<n>]` (also accepts `pixelfocus:<command>`).
    public init?(url: URL) {
        guard url.scheme?.lowercased() == "pixelfocus" else { return nil }
        // Parse the string directly: Foundation versions disagree on `host`/`path` for opaque
        // URLs like "pixelfocus:toggle" (macOS 15 returns an empty path, newer ones "toggle").
        var rest = String(url.absoluteString.dropFirst("pixelfocus:".count))
        let query = rest.firstIndex(of: "?").map { idx -> String in
            defer { rest = String(rest[..<idx]) }
            return String(rest[rest.index(after: idx)...])
        }
        let name = rest.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
        let value = query.flatMap { q in
            URLComponents(string: "x:?" + q)?.queryItems?.first(where: { $0.name == "value" })?.value
        }
        self.init(name: name, value: value)
        // Any web page can open a link (after one click on the browser's prompt), so a link never
        // does what you'd want to agree to first: removing PixelFocus or its login item stays a
        // terminal command; Deep Focus (locks you into one app, can turn Wi-Fi off) opens its
        // window to start from; an update is checked for and offered, not installed.
        switch self {
        case .uninstall, .login: return nil
        case .deepFocus(minutes: _?): self = .deepFocus(minutes: nil)
        case .update(install: true): self = .update(install: false)
        default: break
        }
    }

    private init?(name: String, value: String?) {
        switch name {
        case "on":
            // `on` alone, or a timed session: `on 25`, `on 1h`, `pixelfocus://on?value=25`.
            if let v = value, !v.isEmpty {
                guard let m = FocusTimer.parseMinutes(v) else { return nil }
                self = .onFor(minutes: m)
            } else {
                self = .on
            }
        case "off": self = .off
        case "toggle": self = .toggle
        case "pin": self = .pin
        case "follow": self = .follow
        case "crop": self = .crop
        case "video": self = .video
        case "add": self = .add
        case "settings", "preferences": self = .settings
        case "status": self = .status
        case "doctor", "diagnose": self = .doctor
        case "savings", "energy": self = .savings
        case "stats", "focus-stats", "streak": self = .stats
        case "measure": self = .measure
        case "update", "check-for-updates":
            switch value?.lowercased() {
            case nil, "", "check": self = .update(install: false)
            case "install", "now": self = .update(install: true)
            default: return nil
            }
        case "quit": self = .quit
        case "uninstall": self = .uninstall
        case "darkness":
            guard let v = value.flatMap(Command.decimal), let d = Command.normalizeDarkness(v) else { return nil }
            self = .darkness(d)
        case "deep-focus", "deepfocus", "restrict":
            switch value?.lowercased() {
            case nil, "", "open", "start": self = .deepFocus(minutes: nil)
            case "end", "stop", "off": self = .deepFocusEnd
            case let v?:
                // Same lengths as `on`: "50", "45m", "1h" (digits only: no "+30").
                guard let m = FocusTimer.parseMinutes(v).flatMap(DeepFocusSession.validMinutes) else { return nil }
                self = .deepFocus(minutes: m)
            }
        case "login", "open-at-login":
            switch value?.lowercased() {
            case "on", "true", "1", "yes": self = .login(true)
            case "off", "false", "0", "no": self = .login(false)
            default: return nil
            }
        case "displays", "screens": self = .displays
        case "display", "screen":
            let f = (value ?? "").split(separator: ":").map { $0.lowercased() }
            guard f.count == 2, let i = Int(f[0]), (1...16).contains(i) else { return nil }
            switch f[1] {
            case "on", "true", "1", "yes": self = .display(index: i, on: true)
            case "off", "false", "0", "no": self = .display(index: i, on: false)
            default: return nil
            }
        case "auto-video", "autovideo":
            switch value?.lowercased() {
            case "off": self = .autoVideo(.off)
            case "battery", "onbattery", "on-battery": self = .autoVideo(.onBattery)
            case "always", "on": self = .autoVideo(.always)
            default: return nil
            }
        default: return nil
        }
    }

    static func parseAppRule(_ f: [String]) -> Command? {
        // A bundle ID is letters, digits, "." and "-" (some apps use "_"). Anything else is a typo, and
        // "|" or ":" would be read differently by the running app (the wire form uses them).
        guard f.count >= 2, f[0].contains("."),
              f[0].unicodeScalars.allSatisfy({ $0.isASCII && (CharacterSet.alphanumerics.contains($0) || "._-".unicodeScalars.contains($0)) })
        else { return nil }
        let behavior: AppBehavior?
        switch f[1].lowercased() {
        case "window": behavior = .window
        case "video", "videoplayer", "video-player": behavior = .videoPlayer
        case "off", "noblackout", "no-blackout", "none": behavior = .noBlackout
        case "remove", "default", "reset": behavior = nil
        default: return nil
        }
        var darkness: Double?
        if f.count >= 3, !f[2].isEmpty {
            guard let v = Command.decimal(f[2]), let d = normalizeDarkness(v) else { return nil }
            darkness = d
        }
        if behavior == nil && darkness != nil { return nil }
        return .appRule(bundleID: f[0], behavior: behavior, darkness: darkness)
    }

    /// Accepts 50–100 (percent) or 0.5–1.0; anything else is rejected rather than clamped,
    /// so a typo can't silently produce a surprising result.
    /// A plain decimal number ("80", "0.8", "80.5"), or nil. `Double("…")` also reads hexadecimal
    /// ("0x50" is 80), exponents and "nan"/"inf": a typo shouldn't quietly become a setting.
    static func decimal<S: StringProtocol>(_ s: S) -> Double? {
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...2).contains(parts.count), !parts[0].isEmpty, parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) })
        else { return nil }
        return Double(s)
    }

    static func normalizeDarkness(_ v: Double) -> Double? {
        let f = v > 1 ? v / 100 : v
        return (0.5...1.0).contains(f) ? f : nil
    }

    /// Single-string form sent over the distributed notification.
    public var wireValue: String {
        switch self {
        case .onFor(let m): return "on:\(m)"
        case .darkness(let d): return "darkness:\(d)"
        case .autoVideo(let m): return "auto-video:\(m.rawValue)"
        case .deepFocus(let m): return m.map { "deep-focus:\($0)" } ?? "deep-focus:start"
        case .deepFocusEnd: return "deep-focus:end"
        case .login(let on): return "login:\(on ? "on" : "off")"
        case .update(let install): return install ? "update:install" : "update"
        case .display(let i, let on): return "display:\(i):\(on ? "on" : "off")"
        case .appRule(let id, let b, let d):
            let name: String
            switch b { case .window?: name = "window"; case .videoPlayer?: name = "video"; case .noBlackout?: name = "off"; case nil: name = "remove" }
            return "app:\(id)|\(name)|\(d.map { "\($0)" } ?? "")"
        default: return String(describing: self)
        }
    }
}


extension Command {
    /// The lines of `help` for one command, or nil if it isn't one: a usage line ("  display <n>
    /// <on|off>", or "  on | off | toggle   turn …" for any of the three) and the deeper-indented
    /// lines continuing it. For a known command given wrong arguments, shown instead of the
    /// whole help.
    public static func usage(of word: String, in help: String) -> String? {
        var out: [String] = [], inside = false
        for line in help.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("   ") {   // continues the line above
                if inside { out.append(String(line)) }
                continue
            }
            inside = false
            guard line.hasPrefix("  ") else { continue }
            let syntax = line.dropFirst(2).components(separatedBy: "   ")[0]
            let names = syntax.split(separator: " ").filter { $0 != "|" && !$0.hasPrefix("<") && !$0.hasPrefix("[") }
            inside = names.first == Substring(word) || (syntax.contains(" | ") && names.contains(Substring(word)))
            if inside { out.append(String(line)) }
        }
        return out.isEmpty ? nil : out.joined(separator: "\n")
    }
}
