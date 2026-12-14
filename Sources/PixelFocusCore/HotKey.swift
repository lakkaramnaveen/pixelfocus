import Foundation

/// Carbon modifier bits (match Carbon.HIToolbox constants).
public enum CarbonMods {
    public static let cmd: UInt32     = 1 << 8
    public static let shift: UInt32   = 1 << 9
    public static let option: UInt32 = 1 << 11
    public static let control: UInt32 = 1 << 12
}

public struct HotKey: Codable, Equatable, Hashable {
    public var keyCode: UInt32
    public var modifiers: UInt32
    public var key: String          // printable key label, e.g. "B"

    public init(keyCode: UInt32, modifiers: UInt32, key: String) {
        self.keyCode = keyCode; self.modifiers = modifiers; self.key = key
    }

    public var display: String {
        var s = ""
        if modifiers & CarbonMods.control != 0 { s += "⌃" }
        if modifiers & CarbonMods.option != 0 { s += "⌥" }
        if modifiers & CarbonMods.shift != 0 { s += "⇧" }
        if modifiers & CarbonMods.cmd != 0 { s += "⌘" }
        return s + key
    }

    /// A shortcut must include ⌘, ⌃ or ⌥ so it can't hijack ordinary typing.
    public var isValid: Bool {
        modifiers & (CarbonMods.cmd | CarbonMods.control | CarbonMods.option) != 0
    }

    /// Whether both are the same key press. Only the key code and modifiers matter: the label
    /// depends on the keyboard layout, so one key can carry two labels.
    public func triggersSame(as other: HotKey) -> Bool {
        keyCode == other.keyCode && modifiers == other.modifiers
    }
}

public enum HotKeyAction: String, CaseIterable, Codable {
    case toggle, pin, crop, video, addWindow, deepFocus, quit

    public var title: String {
        switch self {
        case .toggle: return "Turn focus mode on/off"
        case .pin:    return "Pin / unpin current window"
        case .crop:   return "Crop visible area"
        case .video:  return "Focus on the video player"
        case .deepFocus: return "Start / show Deep Focus"
        case .addWindow: return "Add / remove current window from the visible areas"
        case .quit:   return "Quit PixelFocus"
        }
    }

    public var id: UInt32 {
        switch self { case .toggle: return 1; case .pin: return 2; case .crop: return 3; case .quit: return 4; case .video: return 5; case .deepFocus: return 6; case .addWindow: return 7 }
    }

    public static func from(id: UInt32) -> HotKeyAction? { allCases.first { $0.id == id } }

    // Virtual key codes: B=11, P=35, C=8, Q=12, V=9, D=2, A=0
    public var defaultKey: HotKey {
        let m = CarbonMods.control | CarbonMods.option | CarbonMods.cmd
        switch self {
        case .toggle: return HotKey(keyCode: 11, modifiers: m, key: "B")
        case .pin:    return HotKey(keyCode: 35, modifiers: m, key: "P")
        case .crop:   return HotKey(keyCode: 8,  modifiers: m, key: "C")
        case .video:  return HotKey(keyCode: 9,  modifiers: m, key: "V")
        case .deepFocus: return HotKey(keyCode: 2, modifiers: m, key: "D")
        case .addWindow: return HotKey(keyCode: 0, modifiers: m, key: "A")
        case .quit:   return HotKey(keyCode: 12, modifiers: m, key: "Q")
        }
    }
}

extension HotKeyAction {
    /// The shortcut to register for `stored` on the current keyboard layout. The defaults name
    /// letters ("⌃⌥⌘B"), but their key codes are where those letters are on a US keyboard: on
    /// Dvorak that key types X, on AZERTY ⌃⌥⌘A was the key labelled Q. A default follows its
    /// letter to wherever the layout has it (`keyCode(for:)`, nil when the layout has no such
    /// letter: Russian, Arabic… keep the US position). A shortcut you recorded is a key, kept.
    public func onLayout(_ stored: HotKey, keyCode: (String) -> UInt32?) -> HotKey {
        let d = defaultKey
        guard stored == d, stored.key == d.key, let code = keyCode(d.key) else { return stored }
        return HotKey(keyCode: code, modifiers: stored.modifiers, key: stored.key)
    }
}
