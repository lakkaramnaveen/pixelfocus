import AppKit
import SwiftUI
import Combine
import PixelFocusCore

enum Mode: Equatable {
    case follow
    case pin(CGWindowID)
    case crop(anchor: CGWindowID?, rect: NSRect)  // rect is window-relative if anchored, else global
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let settings = Settings.shared
    private let mask = MaskController()
    private let cropper = CropSelector()
    private var statusItem: NSStatusItem!
    private var timer: Timer?
    private var cancellables = Set<AnyCancellable>()
    private var settingsWindow: NSWindow?
    private var onboardingWindow: NSWindow?
    private let launchCommand: String?

    private(set) var enabled = false
    private var mode: Mode = .follow
    private var lastHole: NSRect?? = .none   // .none = never applied

    init(launchCommand: String?) {
        self.launchCommand = launchCommand
    }

    // MARK: Lifecycle

    func applicationDidFinishLaunching(_ note: Notification) {
        setupStatusItem()

        HotKeyCenter.shared.handler = { [weak self] in self?.perform($0) }
        reportHotKeyConflicts(HotKeyCenter.shared.register(settings.hotKeys))
        mask.onDoubleClick = { [weak self] in
            guard let self, self.settings.doubleClickExit else { return }
            self.setEnabled(false)
        }

        settings.$hotKeys.dropFirst().removeDuplicates().sink { [weak self] keys in
            self?.reportHotKeyConflicts(HotKeyCenter.shared.register(keys))
        }.store(in: &cancellables)
        settings.objectWillChange.sink { [weak self] in
            DispatchQueue.main.async { self?.forceRefresh() }
        }.store(in: &cancellables)

        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(remoteCommand(_:)), name: Notify.name, object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(screensChanged),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(self, selector: #selector(forceRefresh), name: NSWorkspace.didActivateApplicationNotification, object: nil)
        ws.addObserver(self, selector: #selector(forceRefresh), name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)

        if let cmd = launchCommand {
            handle(command: cmd)
        } else if !settings.hasOnboarded {
            showOnboarding()
        } else if settings.enableOnLaunch {
            setEnabled(true)
        }
    }

    func applicationWillTerminate(_ note: Notification) {
        mask.reset()
        HotKeyCenter.shared.unregisterAll()
    }

    // MARK: Commands

    private func perform(_ a: HotKeyAction) {
        switch a {
        case .toggle: toggle()
        case .pin: togglePin()
        case .crop: startCrop()
        case .quit: quit()
        }
    }

    @objc private func remoteCommand(_ n: Notification) {
        handle(command: n.object as? String ?? "toggle")
    }

    private func handle(command: String) {
        switch command {
        case "on": setEnabled(true)
        case "off": setEnabled(false)
        case "pin": if case .pin = mode {} else { togglePin() }
        case "follow": setMode(.follow, enable: true)
        case "crop": startCrop()
        case "settings": showSettings()
        case "quit": quit()
        case "uninstall": _ = LoginItem.set(false); quit()
        default: toggle()
        }
    }

    @objc func toggle() { setEnabled(!enabled) }

    @objc func quit() {
        setEnabled(false)
        NSApp.terminate(nil)
    }

    @objc func togglePin() {
        if case .pin = mode {
            setMode(.follow, enable: true)
            hint("Following the focused window")
        } else if let w = WindowTracker.focusedWindow(), w.pid != getpid() {
            setMode(.pin(w.id), enable: true)
            hint("Window pinned · \(settings.key(.pin).display) to unpin")
        } else {
            hint("Click the window you want to pin first")
        }
    }

    @objc func followFocus() { setMode(.follow, enable: true) }

    @objc func startCrop() {
        guard !cropper.isActive else { return }
        let previousApp = NSWorkspace.shared.frontmostApplication
        mask.hide()
        cropper.begin { [weak self] result in
            guard let self else { return }
            if previousApp?.processIdentifier != getpid() { previousApp?.activate() }
            switch result {
            case .cancelled:
                break
            case .window(let w):
                self.setMode(.pin(w.id), enable: true)
                self.hint("Window pinned · \(self.settings.key(.toggle).display) to turn off")
            case .rect(let r):
                // Anchor to the window underneath so the crop moves with it.
                if let w = WindowTracker.window(at: NSPoint(x: r.midX, y: r.midY)),
                   Geometry.coverage(of: r, in: w.frame) > 0.6 {
                    self.setMode(.crop(anchor: w.id, rect: Geometry.relative(r, to: w.frame)), enable: true)
                } else {
                    self.setMode(.crop(anchor: nil, rect: r), enable: true)
                }
                self.hint("Area cropped · \(self.settings.key(.crop).display) to re-crop · \(self.settings.key(.toggle).display) to turn off")
            }
            self.forceRefresh()
        }
    }

    private func setMode(_ m: Mode, enable: Bool) {
        mode = m
        if enable && !enabled { setEnabled(true, announce: false) }
        forceRefresh()
        updateMenu()
    }

    func setEnabled(_ on: Bool, announce: Bool = true) {
        guard on != enabled else { return }
        enabled = on
        if on {
            lastHole = .none
            refresh()
            let t = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in self?.refresh() }
            t.tolerance = 0.04
            RunLoop.main.add(t, forMode: .common)
            timer = t
            if announce {
                var msg = "Focus on · \(settings.key(.toggle).display) to turn off"
                if settings.blockClicks && settings.doubleClickExit { msg += " · or double-click black" }
                hint(msg)
            }
        } else {
            timer?.invalidate(); timer = nil
            mask.hide()
            mode = .follow
            lastHole = .none
        }
        settingsWindow?.level = windowLevel
        onboardingWindow?.level = windowLevel
        updateMenu()
    }

    private func hint(_ s: String) {
        if settings.showHints { HUD.shared.show(s) }
    }

    // MARK: Tracking

    @objc private func screensChanged() {
        mask.reset()
        forceRefresh()
    }

    @objc private func forceRefresh() {
        lastHole = .none
        refresh()
    }

    private func currentHole() -> NSRect? {
        let pad = CGFloat(settings.padding)
        switch mode {
        case .follow:
            return WindowTracker.focusedWindow()?.frame.insetBy(dx: -pad, dy: -pad)
        case .pin(let id):
            switch WindowTracker.state(of: id) {
            case .visible(let w): return w.frame.insetBy(dx: -pad, dy: -pad)
            case .hidden: return nil
            case .gone:
                mode = .follow; updateMenu()
                hint("Pinned window closed · following focus")
                return WindowTracker.focusedWindow()?.frame.insetBy(dx: -pad, dy: -pad)
            }
        case .crop(let anchor, let rect):
            guard let anchor else { return rect }
            switch WindowTracker.state(of: anchor) {
            case .visible(let w): return Geometry.absolute(rect, in: w.frame)
            case .hidden: return nil
            case .gone:
                mode = .follow; updateMenu()
                hint("Cropped window closed · following focus")
                return WindowTracker.focusedWindow()?.frame
            }
        }
    }

    private func refresh() {
        guard enabled, !cropper.isActive else { return }
        let hole = currentHole()
        if case .some(let prev) = lastHole, prev == hole { return }
        lastHole = .some(hole)
        mask.apply(hole: hole, opacity: CGFloat(settings.opacity), blockClicks: settings.blockClicks)
    }

    private func reportHotKeyConflicts(_ failed: [HotKeyAction]) {
        guard !failed.isEmpty else { return }
        let names = failed.map { "\(settings.key($0).display) (\($0.title))" }.joined(separator: ", ")
        HUD.shared.show("Shortcut in use by another app: \(names). Change it in Settings.", duration: 4)
    }

    // MARK: Menu bar

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        updateMenu()
    }

    func menuNeedsUpdate(_ menu: NSMenu) { updateMenu() }

    private func item(_ title: String, _ action: Selector?, _ key: HotKey? = nil) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: "")
        i.target = self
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

    private func updateMenu() {
        guard let menu = statusItem?.menu else { return }
        statusItem.button?.image = NSImage(systemSymbolName: enabled ? "rectangle.inset.filled" : "rectangle.dashed",
                                           accessibilityDescription: "PixelFocus")
        statusItem.button?.toolTip = "PixelFocus — \(enabled ? "on" : "off")"
        menu.removeAllItems()

        menu.addItem(item(enabled ? "Turn Off Focus Mode" : "Turn On Focus Mode", #selector(toggle), settings.key(.toggle)))
        menu.addItem(.separator())

        let follow = item("Follow Focused Window", #selector(followFocus))
        let isPinned: Bool = { if case .pin = mode { return true }; return false }()
        let isCrop: Bool = { if case .crop = mode { return true }; return false }()
        follow.state = enabled && mode == .follow ? .on : .off
        menu.addItem(follow)
        let pin = item(isPinned ? "Unpin Window" : "Pin Current Window", #selector(togglePin), settings.key(.pin))
        pin.state = enabled && isPinned ? .on : .off
        menu.addItem(pin)
        let crop = item(isCrop ? "Re-crop Area…" : "Crop Visible Area…", #selector(startCrop), settings.key(.crop))
        crop.state = enabled && isCrop ? .on : .off
        menu.addItem(crop)

        menu.addItem(.separator())
        let darkness = NSMenuItem(title: "Darkness", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        for v in [1.0, 0.9, 0.8, 0.7] {
            let i = item("\(Int(v * 100))%", #selector(setDarkness(_:)))
            i.representedObject = v
            i.state = abs(settings.opacity - v) < 0.001 ? .on : .off
            sub.addItem(i)
        }
        darkness.submenu = sub
        menu.addItem(darkness)
        let login = item("Open at Login", #selector(toggleLogin))
        login.state = LoginItem.isEnabled ? .on : .off
        menu.addItem(login)
        let s = item("Settings…", #selector(showSettings))
        s.keyEquivalent = ","
        menu.addItem(s)
        menu.addItem(item("Welcome Guide", #selector(showOnboarding)))
        menu.addItem(.separator())
        menu.addItem(item("Quit PixelFocus", #selector(quit), settings.key(.quit)))
    }

    @objc private func setDarkness(_ sender: NSMenuItem) {
        if let v = sender.representedObject as? Double { settings.opacity = v }
    }

    @objc private func toggleLogin() {
        if let err = LoginItem.set(!LoginItem.isEnabled) { HUD.shared.show("Login item: \(err)", duration: 4) }
        if LoginItem.needsApproval { LoginItem.openSystemSettings() }
        updateMenu()
    }

    // MARK: Windows

    private func makeWindow(_ title: String, _ view: some View) -> NSWindow {
        let w = NSWindow(contentViewController: NSHostingController(rootView: view))
        w.title = title
        w.styleMask = [.titled, .closable]
        w.isReleasedWhenClosed = false
        w.level = windowLevel
        w.center()
        return w
    }

    /// While focus mode is on, our windows float above the blackout so they stay reachable.
    private var windowLevel: NSWindow.Level {
        enabled ? NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1) : .normal
    }

    @objc func showSettings() {
        if settingsWindow == nil { settingsWindow = makeWindow("PixelFocus Settings", SettingsView()) }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    @objc func showOnboarding() {
        if onboardingWindow == nil {
            onboardingWindow = makeWindow("PixelFocus", OnboardingView { [weak self] login, tryNow in
                guard let self else { return }
                self.settings.hasOnboarded = true
                if login != LoginItem.isEnabled { _ = LoginItem.set(login) }
                self.onboardingWindow?.close()
                self.updateMenu()
                if tryNow {
                    NSApp.hide(nil)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self.setEnabled(true) }
                } else {
                    self.hint("PixelFocus is in your menu bar ↗")
                }
            })
        }
        NSApp.activate(ignoringOtherApps: true)
        onboardingWindow?.makeKeyAndOrderFront(nil)
    }
}
