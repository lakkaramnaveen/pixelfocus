import AppKit

/// Window stacking for everything PixelFocus puts on screen.
///
/// The mask sits just above the menu bar and Dock (so they can be blacked out), but *below*
/// pop-up menus (101), Spotlight, notifications, alerts and system HUDs. Context menus and
/// dropdowns opened from the visible window therefore still appear on top of the black.
enum Levels {
    static let mask = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
    /// Black behind the revealed Dock: just under the Dock, above every app window.
    static let underDock = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)) - 1)
    /// Our own Settings/Welcome windows while focus mode is on: above the mask.
    static let appWindowWhileFocused = NSWindow.Level(rawValue: mask.rawValue + 1)
    static let hud = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
    static let cropPicker = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 2)
}
