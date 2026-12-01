import AppKit
import PixelFocusCore

/// Builds the menu-bar menu. Rebuilt on every open (`menuNeedsUpdate`), so it always shows
/// the current mode and the user's current shortcuts, with no state to keep in sync.
final class StatusMenu: NSObject, NSMenuDelegate {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private weak var app: AppDelegate?

    init(app: AppDelegate) {
        self.app = app
        super.init()
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        statusItem.button?.setAccessibilityLabel("PixelFocus")
        refresh()
    }

    func menuNeedsUpdate(_ menu: NSMenu) { rebuild(menu) }

    /// Updates the icon (and the menu, in case it's open).
    func refresh() {
        guard let app else { return }
        let on = app.focus.isEnabled
        statusItem.button?.image = NSImage(systemSymbolName: on ? "rectangle.inset.filled" : "rectangle.dashed",
                                           accessibilityDescription: on ? "PixelFocus on" : "PixelFocus off")
        statusItem.button?.toolTip = "PixelFocus: \(app.focus.statusDescription)"
        if let menu = statusItem.menu { rebuild(menu) }
    }

    private func rebuild(_ menu: NSMenu) {
        guard let app else { return }
        let s = Settings.shared
        let focus = app.focus
        let on = focus.isEnabled
        menu.removeAllItems()

        menu.addItem(item(on ? "Turn Off Focus Mode" : "Turn On Focus Mode", #selector(AppDelegate.toggle), s.key(.toggle)))
        menu.addItem(.separator())

        var isPin = false, isCrop = false
        switch focus.mode { case .pin: isPin = true; case .crop: isCrop = true; case .follow: break }

        let follow = item("Follow Focused Window", #selector(AppDelegate.followFocus))
        follow.state = on && focus.mode == .follow ? .on : .off
        menu.addItem(follow)
        let pin = item(isPin ? "Unpin Window" : "Pin Current Window", #selector(AppDelegate.togglePin), s.key(.pin))
        pin.state = on && isPin ? .on : .off
        menu.addItem(pin)
        let crop = item(isCrop ? "Re-crop Area…" : "Crop Visible Area…", #selector(AppDelegate.startCrop), s.key(.crop))
        crop.state = on && isCrop ? .on : .off
        menu.addItem(crop)

        menu.addItem(.separator())
        let darkness = NSMenuItem(title: "Darkness", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        for v in [1.0, 0.9, 0.8, 0.7] {
            let i = item("\(Int(v * 100))%", #selector(AppDelegate.setDarkness(_:)))
            i.representedObject = v
            i.state = abs(s.opacity - v) < 0.001 ? .on : .off
            sub.addItem(i)
        }
        darkness.submenu = sub
        menu.addItem(darkness)
        let mb = item("Keep Menu Bar Visible", #selector(AppDelegate.toggleKeepMenuBar))
        mb.state = s.keepMenuBar ? .on : .off
        menu.addItem(mb)
        let login = item("Open at Login", #selector(AppDelegate.toggleLogin))
        login.state = LoginItem.isEnabled ? .on : .off
        menu.addItem(login)

        menu.addItem(.separator())
        let settings = item("Settings…", #selector(AppDelegate.showSettings))
        settings.keyEquivalent = ","
        menu.addItem(settings)
        menu.addItem(item("Welcome Guide", #selector(AppDelegate.showOnboarding)))
        menu.addItem(.separator())
        menu.addItem(item("Quit PixelFocus", #selector(AppDelegate.quit), s.key(.quit)))
    }

    /// Menu item that shows `key` as its shortcut (display only; the real shortcut is global).
    private func item(_ title: String, _ action: Selector, _ key: HotKey? = nil) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: "")
        i.target = app
        if let key, key.key.count == 1 {
            i.keyEquivalent = key.key.lowercased()
            var m: NSEvent.ModifierFlags = []
            if key.modifiers & CarbonMods.cmd != 0 { m.insert(.command) }
            if key.modifiers & CarbonMods.option != 0 { m.insert(.option) }
            if key.modifiers & CarbonMods.control != 0 { m.insert(.control) }
            if key.modifiers & CarbonMods.shift != 0 { m.insert(.shift) }
            i.keyEquivalentModifierMask = m
        }
        return i
    }
}
