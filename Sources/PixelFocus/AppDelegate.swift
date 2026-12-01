import AppKit
import SwiftUI
import Combine
import PixelFocusCore

/// Composition root: wires settings, shortcuts, the CLI channel, power events and UI
/// to the `FocusController`, which owns the actual blackout.
final class AppDelegate: NSObject, NSApplicationDelegate {
    let settings = Settings.shared
    private(set) lazy var focus = FocusController(settings: settings)
    private let cropper = CropSelector()
    private let power = PowerMonitor()
    private var menu: StatusMenu!
    private var cancellables = Set<AnyCancellable>()
    private var settingsWindow: NSWindow?
    private var onboardingWindow: NSWindow?
    private let launchCommand: String?
    /// True when focus mode was switched on by "auto on battery", so plugging in only
    /// turns off what the automation turned on, never a session the user started.
    private var autoEnabled = false

    init(launchCommand: String?) {
        self.launchCommand = launchCommand
    }

    // MARK: - Lifecycle

    func applicationDidFinishLaunching(_ note: Notification) {
        menu = StatusMenu(app: self)

        focus.onStateChange = { [weak self] in self?.stateChanged() }
        focus.onEvent = { [weak self] e in
            if e == .targetClosed { self?.hint("Window closed · following the focused window") }
        }
        focus.onDoubleClickBlack = { [weak self] in
            guard let self, self.settings.doubleClickExit else { return }
            self.focus.setEnabled(false)
        }
        cropper.windowAt = { [weak self] p in self?.focus.window(at: p) }

        HotKeyCenter.shared.handler = { [weak self] in self?.perform($0) }
        reportHotKeyConflicts(HotKeyCenter.shared.register(settings.hotKeys))
        settings.$hotKeys.dropFirst().removeDuplicates().sink { [weak self] keys in
            self?.reportHotKeyConflicts(HotKeyCenter.shared.register(keys))
        }.store(in: &cancellables)
        // objectWillChange fires *before* the new value is stored; hop to the next runloop turn.
        settings.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] in
                self?.focus.invalidate()
                self?.menu.refresh()
            }.store(in: &cancellables)

        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(remoteCommand(_:)), name: Notify.name, object: nil)

        power.onChange = { [weak self] onBattery in self?.powerChanged(onBattery: onBattery) }
        power.start()

        if let cmd = launchCommand {
            handle(command: cmd)
        } else if !settings.hasOnboarded {
            showOnboarding()
        } else if settings.enableOnLaunch || (settings.autoOnBattery && power.onBattery) {
            autoEnabled = !settings.enableOnLaunch
            focus.setEnabled(true)
        }
    }

    func applicationWillTerminate(_ note: Notification) {
        focus.setEnabled(false)
        HotKeyCenter.shared.unregisterAll()
    }

    private func stateChanged() {
        if !focus.isEnabled { autoEnabled = false }
        let level = focus.isEnabled ? Levels.appWindowWhileFocused : .normal
        settingsWindow?.level = level
        onboardingWindow?.level = level
        menu.refresh()
    }

    // MARK: - Commands (menu, shortcuts, CLI)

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
        case "on": turnOn()
        case "off": focus.setEnabled(false)
        case "toggle": toggle()
        case "pin": if case .pin = focus.mode, focus.isEnabled {} else { togglePin() }
        case "follow": followFocus()
        case "crop": startCrop()
        case "settings": showSettings()
        case "status":
            DistributedNotificationCenter.default().postNotificationName(
                Notify.reply, object: focus.statusDescription, userInfo: nil, deliverImmediately: true)
        case "quit": quit()
        case "uninstall": LoginItem.set(false); quit()
        default: NSLog("PixelFocus: ignoring unknown command \(command)")
        }
    }

    private func turnOn() {
        guard !focus.isEnabled else { return }
        focus.setEnabled(true)
        var msg = "Focus on · \(settings.key(.toggle).display) to turn off"
        if settings.blockClicks && settings.doubleClickExit { msg += " · or double-click black" }
        hint(msg)
    }

    @objc func toggle() {
        focus.isEnabled ? focus.setEnabled(false) : turnOn()
    }

    @objc func quit() {
        focus.setEnabled(false)
        NSApp.terminate(nil)
    }

    @objc func followFocus() {
        focus.setMode(.follow)
    }

    @objc func togglePin() {
        if case .pin = focus.mode, focus.isEnabled {
            focus.setMode(.follow)
            hint("Unpinned · following the focused window")
        } else if let w = focus.focusedWindow() {
            focus.setMode(.pin(w.id))
            hint("Window pinned · \(settings.key(.pin).display) to unpin")
        } else {
            hint("Click the window you want to pin, then press \(settings.key(.pin).display)")
        }
    }

    @objc func startCrop() {
        guard !cropper.isActive else { return }
        let previousApp = NSWorkspace.shared.frontmostApplication
        let wasEnabled = focus.isEnabled
        focus.suspend()
        cropper.begin { [weak self] result in
            guard let self else { return }
            // The picker activated us; hand focus back so "follow" keeps tracking the right app.
            if let previousApp, previousApp.processIdentifier != getpid() { previousApp.activate() }
            switch result {
            case .cancelled:
                self.focus.resume()
                if !wasEnabled { self.focus.setEnabled(false) }
            case .window(let w):
                self.focus.resume()
                self.focus.setMode(.pin(w.id))
                self.hint("Window pinned · \(self.settings.key(.toggle).display) to turn off")
            case .rect(let r):
                self.focus.resume()
                // Anchor to the window underneath so the crop moves with it.
                if let w = self.focus.window(at: CGPoint(x: r.midX, y: r.midY)),
                   Geometry.coverage(of: r, in: w.frame) > 0.6 {
                    self.focus.setMode(.crop(anchor: w.id, rect: Geometry.relative(r, to: w.frame)))
                } else {
                    self.focus.setMode(.crop(anchor: nil, rect: r))
                }
                self.hint("Area cropped · \(self.settings.key(.crop).display) to re-crop · \(self.settings.key(.toggle).display) to turn off")
            }
        }
    }

    @objc func setDarkness(_ sender: NSMenuItem) {
        if let v = sender.representedObject as? Double { settings.opacity = v }
    }

    @objc func toggleKeepMenuBar() { settings.keepMenuBar.toggle() }

    @objc func toggleLogin() {
        if let err = LoginItem.set(!LoginItem.isEnabled) { HUD.shared.show("Open at Login: \(err)", duration: 4) }
        if LoginItem.needsApproval { LoginItem.openSystemSettings() }
        menu.refresh()
    }

    private func powerChanged(onBattery: Bool) {
        guard settings.autoOnBattery else { return }
        if onBattery, !focus.isEnabled {
            autoEnabled = true
            focus.setEnabled(true)
            hint("On battery · focus mode on")
        } else if !onBattery, autoEnabled {
            focus.setEnabled(false)
            hint("Plugged in · focus mode off")
        }
    }

    private func hint(_ s: String) {
        if settings.showHints { HUD.shared.show(s) }
    }

    private func reportHotKeyConflicts(_ failed: [HotKeyAction]) {
        guard !failed.isEmpty else { return }
        let names = failed.map { "\(settings.key($0).display) (\($0.title))" }.joined(separator: ", ")
        HUD.shared.show("Shortcut already used by another app: \(names). Change it in Settings.", duration: 5)
    }

    // MARK: - Windows

    private func makeWindow(_ title: String, _ view: some View) -> NSWindow {
        let w = NSWindow(contentViewController: NSHostingController(rootView: view))
        w.title = title
        w.styleMask = [.titled, .closable]
        w.isReleasedWhenClosed = false
        w.level = focus.isEnabled ? Levels.appWindowWhileFocused : .normal
        w.center()
        return w
    }

    @objc func showSettings() {
        if settingsWindow == nil { settingsWindow = makeWindow("PixelFocus Settings", SettingsView()) }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    @objc func showOnboarding() {
        if onboardingWindow == nil {
            onboardingWindow = makeWindow("Welcome to PixelFocus", OnboardingView { [weak self] login, tryNow in
                guard let self else { return }
                self.settings.hasOnboarded = true
                if login != LoginItem.isEnabled { LoginItem.set(login) }
                self.onboardingWindow?.close()
                self.menu.refresh()
                if tryNow {
                    NSApp.hide(nil)   // give focus back to the user's app before blacking out
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self.turnOn() }
                } else {
                    self.hint("PixelFocus is in your menu bar ↗")
                }
            })
        }
        NSApp.activate(ignoringOtherApps: true)
        onboardingWindow?.makeKeyAndOrderFront(nil)
    }
}
