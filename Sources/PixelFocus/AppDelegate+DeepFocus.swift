import AppKit
import SwiftUI
import PixelFocusCore

extension AppDelegate {
    // MARK: - Deep Focus

    @objc func showDeepFocus() {
        guard !deepFocus.isActive else { showDeepFocusRemaining(); return }
        // Remember what the user was in before our window takes focus; it's the natural default.
        let front = FrontApp.current
        let preferred = front?.processIdentifier == getpid() ? nil : front?.bundleIdentifier
        deepFocusWindow?.close()
        let view = DeepFocusView(
            apps: AppChoice.running(preferred: preferred), preselected: preferred,
            minutes: settings.deepFocusMinutes, wifiOff: settings.deepFocusWiFiOff,
            onStart: { [weak self] allowed, minutes, wifiOff in
                guard let self else { return }
                self.settings.deepFocusMinutes = minutes ?? 0
                self.settings.deepFocusWiFiOff = wifiOff
                self.deepFocusWindow?.close()
                self.startDeepFocus(allowed: allowed, minutes: minutes, wifiOff: wifiOff)
            },
            onCancel: { [weak self] in self?.deepFocusWindow?.close() })
        deepFocusWindow = makeWindow("Deep Focus", view)
        NSApp.activate(ignoringOtherApps: true)
        deepFocusWindow?.makeKeyAndOrderFront(nil)
    }

    /// CLI / URL / Shortcuts: `pixelfocus deep-focus 50` locks to whatever app is in front.
    func startDeepFocusWithFrontmostApp(minutes: Int) {
        guard DeepFocusSession.validMinutes(minutes) != nil else {
            hint("Choose between 1 and 720 minutes"); return
        }
        guard let front = FrontApp.current, front.processIdentifier != getpid(),
              let id = front.bundleIdentifier else {
            hint("Bring the app you want to use to the front first")
            return
        }
        startDeepFocus(allowed: [id], minutes: minutes, wifiOff: settings.deepFocusWiFiOff)
    }

    private func startDeepFocus(allowed: [String], minutes: Int?, wifiOff: Bool) {
        automationTimer?.invalidate(); automationTimer = nil
        focusWasOnBeforeDeepFocus = focus.isEnabled
        deepFocus.start(allowedBundleIDs: allowed, minutes: minutes, wifiOff: wifiOff)
        focus.setMode(.follow)   // only allowed apps can be in front, so "follow" keeps them lit
        let names = allowed.compactMap { id in
            NSWorkspace.shared.runningApplications.first { $0.bundleIdentifier == id }?.localizedName
        }
        HUD.shared.show("Deep Focus · \(names.joined(separator: ", ")) · \(deepFocus.remainingText ?? "")"
                        + (deepFocus.session?.wifiOff == true ? " · Wi-Fi off" : ""), duration: 3)
    }

    @objc func endDeepFocusEarly() {
        guard deepFocus.isActive, confirmEndDeepFocus(action: "End Now") else { return }
        deepFocus.end(message: "Deep Focus ended")
    }

    func showDeepFocusRemaining() {
        HUD.shared.show("Deep Focus · \(deepFocus.remainingText ?? "") · to end early: \(settings.key(.deepFocus).display) or the menu bar icon", duration: 2.5)
    }

    /// Deliberate friction: ending early needs a confirmation in a real dialog.
    func confirmEndDeepFocus(action: String) -> Bool {
        let a = NSAlert()
        a.messageText = "End Deep Focus early?"
        a.informativeText = "You have \(deepFocus.remainingText ?? "time") left. Staying with it is usually worth it."
        a.addButton(withTitle: "Keep Focusing")
        a.addButton(withTitle: action)
        return runAlert(a) == .alertSecondButtonReturn
    }

    /// Every dialog goes through here: above the blackout (an alert at the normal level would
    /// open *under* the mask and block the app invisibly), and in front.
    func runAlert(_ a: NSAlert) -> NSApplication.ModalResponse {
        NSApp.activate(ignoringOtherApps: true)
        a.window.level = Levels.hud
        return a.runModal()
    }

    func deepFocusChanged() {
        // The menu bar (with End Deep Focus Early…) must never be blacked out mid-session.
        focus.forceMenuBar = deepFocus.isActive
        if !deepFocus.isActive {
            // Session over: put focus mode back how it was, then hand control back to automation.
            if !focusWasOnBeforeDeepFocus { focus.setEnabled(false) }
            focusWasOnBeforeDeepFocus = false
            evaluateAutomation()
        } else if !focus.isEnabled {
            focus.setMode(.follow)
        }
        menu.refresh()
    }
}
