import Foundation

/// Every externally triggerable action. One parser serves the CLI (`pixelfocus darkness 80`),
/// the URL scheme (`pixelfocus://darkness?value=80`, usable from Shortcuts, Raycast, Alfred,
/// Stream Deck…) and the wire format between the CLI and the running app.
public enum Command: Equatable {
    case on, off, toggle, pin, follow, crop, video, settings, status, measure, quit, uninstall
    /// Blackout opacity, 0.5…1.0.
    case darkness(Double)
    /// Video automation mode.
    case autoVideo(AutoVideoMode)

    public static let simpleNames = ["on", "off", "toggle", "pin", "follow", "crop", "video",
                                     "settings", "status", "measure", "quit", "uninstall"]

    /// Parses CLI-style input: `["on"]`, `["darkness", "80"]`, or the wire form `["darkness:0.8"]`.
    public init?(arguments: [String]) {
        guard let first = arguments.first?.lowercased() else { return nil }
        let parts = first.split(separator: ":", maxSplits: 1).map(String.init)
        let name = parts[0]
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
    }

    private init?(name: String, value: String?) {
        switch name {
        case "on": self = .on
        case "off": self = .off
        case "toggle": self = .toggle
        case "pin": self = .pin
        case "follow": self = .follow
        case "crop": self = .crop
        case "video": self = .video
        case "settings", "preferences": self = .settings
        case "status": self = .status
        case "measure": self = .measure
        case "quit": self = .quit
        case "uninstall": self = .uninstall
        case "darkness":
            guard let v = value.flatMap(Double.init), let d = Command.normalizeDarkness(v) else { return nil }
            self = .darkness(d)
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

    /// Accepts 50–100 (percent) or 0.5–1.0; anything else is rejected rather than clamped,
    /// so a typo can't silently produce a surprising result.
    static func normalizeDarkness(_ v: Double) -> Double? {
        let f = v > 1 ? v / 100 : v
        return (0.5...1.0).contains(f) ? f : nil
    }

    /// Single-string form sent over the distributed notification.
    public var wireValue: String {
        switch self {
        case .darkness(let d): return "darkness:\(d)"
        case .autoVideo(let m): return "auto-video:\(m.rawValue)"
        default: return String(describing: self)
        }
    }
}
