import AppKit
import PixelFocusCore

extension AppDelegate {
    // MARK: - Updates

    /// Remembers that this version has Accessibility access, or (once per version) explains
    /// that an update dropped it. See `AccessibilityReminder`.
    func checkAccessibilityAfterUpdate() {
        let d = UserDefaults.standard
        if VideoLocator.isTrusted {
            d.set(appVersion, forKey: "accessibilityGrantedVersion")
            return
        }
        // Dev builds (build/, Xcode) are never granted access; only nag installed copies.
        guard LoginItem.isInstalledCopy else { return }
        guard AccessibilityReminder.shouldRemind(trusted: false,
                                                 grantedVersion: d.string(forKey: "accessibilityGrantedVersion"),
                                                 current: appVersion,
                                                 remindedVersion: d.string(forKey: "accessibilityRemindedVersion")) else { return }
        d.set(appVersion, forKey: "accessibilityRemindedVersion")
        let alert = NSAlert()
        alert.messageText = "Allow Accessibility again"
        alert.informativeText = "PixelFocus was updated, and macOS doesn't carry Accessibility access over to the new version (it may still look switched on in System Settings). Without it, video focus lights the whole window instead of just the player.\n\nFix It removes the old entry and asks again."
        alert.addButton(withTitle: "Fix It")
        alert.addButton(withTitle: "Later")
        guard runAlert(alert) == .alertFirstButtonReturn else { return }
        VideoLocator.resetStaleTrust()
        VideoLocator.requestTrust()
        VideoLocator.openAccessibilitySettings()
    }


    @objc func checkForUpdates() {
        if let r = updater.available { confirmInstall(r); return }
        updater.check(userInitiated: true) { [weak self] outcome in
            if case .available(let r)? = outcome { self?.confirmInstall(r) }
        }
    }

    /// `pixelfocus update install`: no dialog, for scripts.
    func installUpdateNow() {
        updater.check(userInitiated: true) { [weak self] outcome in
            guard let self, case .available(let r)? = outcome else { return }
            self.startInstall(r)
        }
    }

    private func confirmInstall(_ r: ReleaseInfo) {
        let version = r.version?.description ?? r.tag
        let alert = NSAlert()
        alert.messageText = "PixelFocus \(version) is available"
        var info = "You have \(appVersion)."
        let notes = UpdateCheck.summary(of: r.notes)
        if !notes.isEmpty { info += "\n\n" + notes }
        if updater.canInstallInPlace {
            info += "\n\nPixelFocus restarts after installing. macOS may ask you to allow Accessibility again (for video focus)."
            alert.addButton(withTitle: "Install and Restart")
        } else {
            alert.addButton(withTitle: "Open Download Page")
        }
        alert.addButton(withTitle: "Later")
        alert.informativeText = info
        guard runAlert(alert) == .alertFirstButtonReturn else { return }
        startInstall(r)
    }

    private func startInstall(_ r: ReleaseInfo) {
        if deepFocus.isActive {
            hint("Install the update after Deep Focus ends")
            return
        }
        updater.install(r) { [weak self] in
            guard let self else { return }
            self.restartingForUpdate = true
            self.preserveSessionOnExit = true
            let d = UserDefaults.standard
            if let rec = FocusSessionRecord.forDeliberateRestart(d.data(forKey: Self.sessionKey)) {
                d.set(rec, forKey: Self.sessionKey)
            }
            NSApp.terminate(nil)
        }
    }

    func stateChanged() {
        meter.focusChanged()
        let level = focus.isEnabled ? Levels.appWindowWhileFocused : .normal
        settingsWindow?.level = level
        onboardingWindow?.level = level
        menu.refresh()
        updateVideoTracking()
        rememberTarget()
        if case .video = focus.mode {} else { ruleVideoActive = false }
        applyAppRule()
        if !focus.isEnabled, focusTimer != nil { cancelFocusTimer() }   // any "off" ends a timed session
        saveSession()
    }
}
