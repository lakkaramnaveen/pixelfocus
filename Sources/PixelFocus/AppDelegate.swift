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
    let meter = PowerMeter()
    private let media = MediaMonitor()
    private var menu: StatusMenu!
    private var cancellables = Set<AnyCancellable>()
    private var settingsWindow: NSWindow?
    private var onboardingWindow: NSWindow?
    private let launchCommand: Command?
    /// Decides automatic on/off (video playing, battery). See `AutomationPolicy` for the rules.
    private var automation: AutomationPolicy
    private var automationTimer: Timer?

    init(launchCommand: Command?) {
        self.launchCommand = launchCommand
        automation = AutomationPolicy(videoMode: Settings.shared.autoVideo,
                                      onBatteryAuto: Settings.shared.autoOnBattery)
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
            self.userSetEnabled(false)
        }
        meter.coverage = { [weak self] in self?.focus.builtInCoverage ?? 0 }
        meter.isFocusOn = { [weak self] in self?.focus.isEnabled ?? false }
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
                guard let self else { return }
                self.focus.invalidate()
                self.menu.refresh()
                self.automation.videoMode = self.settings.autoVideo
                self.automation.onBatteryAuto = self.settings.autoOnBattery
                self.updateMediaPolling()
                self.evaluateAutomation()
            }.store(in: &cancellables)

        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(remoteCommand(_:)), name: Notify.name, object: nil)

        power.onChange = { [weak self] _ in
            self?.updateMediaPolling()
            self?.evaluateAutomation()
        }
        power.start()
        media.onChange = { [weak self] in self?.evaluateAutomation() }
        updateMediaPolling()

        if let cmd = launchCommand {
            handle(cmd)
        } else if !settings.hasOnboarded {
            showOnboarding()
        } else if settings.enableOnLaunch {
            userSetEnabled(true)
        }
        evaluateAutomation()
    }

    /// URL scheme: pixelfocus://on, pixelfocus://darkness?value=80 … (Shortcuts, Raycast, Alfred).
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            if let cmd = Command(url: url) { handle(cmd) }
            else { hint("Unknown link: \(url.absoluteString)") }
        }
    }

    func applicationWillTerminate(_ note: Notification) {
        focus.setEnabled(false)
        HotKeyCenter.shared.unregisterAll()
    }

    private func stateChanged() {
        meter.focusChanged()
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
        guard let s = n.object as? String, let cmd = Command(arguments: [s]) else { return }
        handle(cmd)
    }

    /// Single entry point for the CLI, URL scheme and launch arguments.
    private func handle(_ command: Command) {
        switch command {
        case .on: userSetEnabled(true)
        case .off: userSetEnabled(false)
        case .toggle: toggle()
        case .pin: if case .pin = focus.mode, focus.isEnabled {} else { togglePin() }
        case .follow: followFocus()
        case .crop: startCrop()
        case .settings: showSettings()
        case .measure: measurePower()
        case .darkness(let d): settings.opacity = d
        case .autoVideo(let m): settings.autoVideo = m
        case .status:
            DistributedNotificationCenter.default().postNotificationName(
                Notify.reply, object: focus.statusDescription, userInfo: nil, deliverImmediately: true)
        case .quit: quit()
        case .uninstall: LoginItem.set(false); quit()
        }
    }

    /// Every *user-initiated* on/off goes through here so automation knows not to fight it.
    func userSetEnabled(_ on: Bool) {
        automation.userSetEnabled(on, onBattery: power.onBattery)
        guard on != focus.isEnabled else { return }
        if on {
            focus.setEnabled(true)
            var msg = "Focus on · \(settings.key(.toggle).display) to turn off"
            if settings.blockClicks && settings.doubleClickExit { msg += " · or double-click black" }
            hint(msg)
        } else {
            focus.setEnabled(false)
        }
    }

    @objc func toggle() {
        userSetEnabled(!focus.isEnabled)
    }

    @objc func quit() {
        focus.setEnabled(false)
        NSApp.terminate(nil)
    }

    @objc func followFocus() {
        automation.userSetEnabled(true, onBattery: power.onBattery)
        focus.setMode(.follow)
    }

    @objc func togglePin() {
        automation.userSetEnabled(true, onBattery: power.onBattery)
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
                return
            default:
                self.automation.userSetEnabled(true, onBattery: self.power.onBattery)
            }
            switch result {
            case .cancelled:
                break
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

    // MARK: - Automation

    /// Poll for video playback only when it could change anything.
    private func updateMediaPolling() {
        let relevant = settings.autoVideo == .always || (settings.autoVideo == .onBattery && power.onBattery)
        media.setActive(relevant)
    }

    /// Runs the automation policy with fresh inputs and applies its decision.
    private func evaluateAutomation() {
        automationTimer?.invalidate(); automationTimer = nil
        let video = settings.autoVideo == .off ? nil : media.videoApp()
        let (action, recheckAt) = automation.evaluate(
            videoPID: video?.processIdentifier, onBattery: power.onBattery,
            isEnabled: focus.isEnabled, now: ProcessInfo.processInfo.systemUptime)

        switch action {
        case .none:
            break
        case .enableForVideo(let pid):
            if let w = focus.mainWindow(ofPID: pid) { focus.setMode(.pin(w.id)) } else { focus.setEnabled(true) }
            let name = video?.localizedName ?? "Video"
            hint("▶︎ \(name) is playing · focus on · \(settings.key(.toggle).display) to turn off")
        case .enableForBattery:
            focus.setEnabled(true)
            hint("On battery · focus on · \(settings.key(.toggle).display) to turn off")
        case .disable:
            focus.setEnabled(false)
            hint(power.onBattery ? "Video ended · focus off" : "Plugged in · focus off")
        }

        if let at = recheckAt {
            let delay = max(0.1, at - ProcessInfo.processInfo.systemUptime)
            let t = Timer(timeInterval: delay, repeats: false) { [weak self] _ in self?.evaluateAutomation() }
            RunLoop.main.add(t, forMode: .common)
            automationTimer = t
        }
    }

    // MARK: - Power

    @objc func measurePower() {
        guard !meter.isMeasuring else { return }
        let wasEnabled = focus.isEnabled
        if !wasEnabled { focus.setEnabled(true) }
        hint("Measuring power savings for ~\(Int(PowerMeter.totalDuration)) s · keep using your Mac normally", duration: 4)
        meter.measure(setMask: { [weak self] on in
            on ? self?.focus.resume() : self?.focus.suspend()
        }, progress: { [weak self] msg in
            self?.hint(msg, duration: 3)
        }, completion: { [weak self] result in
            guard let self else { return }
            if !wasEnabled { self.focus.setEnabled(false) }
            switch result {
            case .success(let w):
                var msg = String(format: "Focus mode saves ≈ %.1f W", w)
                if let r = PowerMeter.read(), let mins = SavingsModel.extraMinutes(
                    remainingWh: r.remainingWh, drawWatts: max(r.watts - w, 0.6), savedWatts: w) {
                    msg += String(format: " · ≈ +%.0f min of battery", mins)
                }
                HUD.shared.show(msg, duration: 6)
            case .failure(let e):
                HUD.shared.show(e.localizedDescription, duration: 5)
            }
            self.menu.refresh()
        })
    }

    private func hint(_ s: String, duration: TimeInterval = 2.2) {
        if settings.showHints { HUD.shared.show(s, duration: duration) }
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
        if settingsWindow == nil {
            settingsWindow = makeWindow("PixelFocus Settings", SettingsView(meter: meter, measure: { [weak self] in
                self?.measurePower()
            }))
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    @objc func showOnboarding() {
        if onboardingWindow == nil {
            onboardingWindow = makeWindow("Welcome to PixelFocus", OnboardingView { [weak self] login, autoVideo, tryNow in
                guard let self else { return }
                self.settings.hasOnboarded = true
                self.settings.autoVideo = autoVideo ? .onBattery : .off
                if login != LoginItem.isEnabled { LoginItem.set(login) }
                self.onboardingWindow?.close()
                self.menu.refresh()
                if tryNow {
                    NSApp.hide(nil)   // give focus back to the user's app before blacking out
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self.userSetEnabled(true) }
                } else {
                    self.hint("PixelFocus is in your menu bar ↗")
                }
            })
        }
        NSApp.activate(ignoringOtherApps: true)
        onboardingWindow?.makeKeyAndOrderFront(nil)
    }
}
