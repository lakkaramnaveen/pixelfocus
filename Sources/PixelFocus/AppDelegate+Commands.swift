import AppKit
import PixelFocusCore

extension AppDelegate {
    // MARK: - Commands (menu, shortcuts, CLI)

    func perform(_ a: HotKeyAction) {
        switch a {
        case .toggle: toggle()
        case .pin: togglePin()
        case .crop: startCrop()
        case .video: focusVideo()
        case .addWindow: addCurrentWindow()
        case .deepFocus: deepFocus.isActive ? endDeepFocusEarly() : showDeepFocus()
        case .quit: quit()
        }
    }

    /// From the `pixelfocus` command or a second launch, with this launch's token (any other app
    /// can post here too: see `CommandChannel`). Queries are answered on the name it asked for.
    @objc func remoteCommand(_ n: Notification) {
        guard CommandChannel.isAuthorized(n) else { Log.commands.error("ignored a command without PixelFocus's token"); return }
        guard let s = n.object as? String, let cmd = Command(arguments: [s]) else { Log.commands.error("ignored an unreadable command"); return }
        Log.commands.info("command \(cmd.wireValue.split(separator: ":").first.map(String.init) ?? "", privacy: .public)")
        if let text = queryText(cmd) {
            if let reply = CommandChannel.replyName(n) {
                DistributedNotificationCenter.default().postNotificationName(reply, object: text, userInfo: nil, deliverImmediately: true)
            }
            return
        }
        handle(cmd)
    }

    /// Single entry point for the CLI, URL scheme and launch arguments.
    /// Runs a command for an App Intent (Shortcuts, Siri, Focus filter) and returns the text a
    /// query command would have sent to the CLI.
    func perform(_ command: Command) -> String? {
        if let text = queryText(command) { return text }
        handle(command)
        return nil
    }

    /// Focus stats: session summary when focus turns off, break reminder, video counts as focus.
    func wireFocusTracker() {
        let t = focus.tracker
        t.breakReminders = settings.breakReminder
        t.isWatchingVideo = { [weak self] in self?.media.videoApp() != nil }
        t.onBreakSuggested = { minutes in
            // Its own setting: shown even with hints turned off.
            HUD.shared.show("\(minutes) min of focus · time for a short break", duration: 6)
        }
        t.onSessionEnded = { [weak self] seconds in
            guard let self, !self.isTerminating else { return }
            // One message: a timed session's "done" and the summary would otherwise replace each other.
            let parts = [self.sessionEndPrefix, t.liveStats.sessionSummary(seconds: seconds, now: Date())].compactMap { $0 }
            guard !parts.isEmpty else { return }
            self.hint(parts.joined(separator: " · "), duration: parts.count > 1 || self.sessionEndPrefix == nil ? 4 : 2.2)
        }
    }

    /// "on (follow)", plus "· 12 min left" for a timed session or "· deep focus, 20 min" during Deep Focus.
    var focusStatusLine: String {
        var status = focus.statusDescription
        if deepFocus.isActive { status += " · deep focus, \(deepFocus.remainingText ?? "")" }
        else if focus.isEnabled, let t = focusTimer { status += " · \(t.remainingText(at: Date()))" }
        return status
    }

    /// Answers for the query commands (status, doctor, savings); nil for actions.
    private func queryText(_ command: Command) -> String? {
        switch command {
        case .status:
            return focusStatusLine
        case .stats:
            return focus.tracker.liveStats.reportLines(now: Date()).joined(separator: "\n")
        case .doctor:
            var r = DoctorReport.basic(running: true)
            r.accessibilityAllowed = VideoLocator.isTrusted
            r.underLoginAgent = LoginItem.isRunningUnderAgent
            r.focus = focusStatusLine
            r.displays = NSScreen.screens.count
            r.shortcutConflicts = shortcutConflicts.map { "\(settings.key($0).display) (\($0.title))" }
            r.savingsCalibrated = PowerMeter.hasBattery ? meter.isCalibrated : nil
            r.updateAvailable = updater.available.map { $0.version?.description ?? $0.tag }
            return r.lines().joined(separator: "\n")
        case .displays:
            return ScreenInfo.listing(ScreenInfo.current, builtInOnly: settings.builtInOnly,
                                      uncovered: settings.uncoveredDisplays).joined(separator: "\n")
        case .savings:
            return meter.model.reportLines(now: Date(), currentWatts: meter.currentSavingsWatts,
                                           fullChargeWh: PowerMeter.read()?.fullChargeWh).joined(separator: "\n")
        default:
            return nil
        }
    }

    /// The macOS Focus filter changed (see FocusFilterPolicy).
    func applyFocusFilter(blackOut: Bool, video: Bool) {
        let key = "focusFilterOwnsSession"
        let decision = FocusFilterPolicy.decide(blackOut: blackOut, video: video, isOn: focus.isEnabled,
                                                turnedOnByFilter: UserDefaults.standard.bool(forKey: key))
        UserDefaults.standard.set(decision.turnedOnByFilter, forKey: key)
        switch decision.action {
        case .turnOn(let video): video ? focusVideo() : userSetEnabled(true)
        case .turnOff: userSetEnabled(false)
        case .nothing: break
        }
    }

    func handle(_ command: Command) {
        switch command {
        case .on: userSetEnabled(true)
        case .onFor(let minutes): startFocusTimer(minutes: minutes)
        case .off: userSetEnabled(false)
        case .toggle: toggle()
        case .pin: if case .pin = focus.mode, focus.isEnabled {} else { togglePin() }
        case .follow: followFocus()
        case .crop: startCrop()
        case .video: focusVideo()
        case .add: addCurrentWindow()
        case .deepFocus(let minutes):
            if deepFocus.isActive { showDeepFocusRemaining() }
            else if let minutes { startDeepFocusWithFrontmostApp(minutes: minutes) }
            else { showDeepFocus() }
        case .deepFocusEnd:
            // Same friction as the menu: a command or link shouldn't make Deep Focus trivial to
            // escape. Scripts and tests can opt out with `defaults write com.pixelfocus.app
            // deepFocusConfirmEnd -bool false`.
            guard deepFocus.isActive else { return }
            if UserDefaults.standard.object(forKey: "deepFocusConfirmEnd") as? Bool != false,
               !confirmEndDeepFocus(action: "End Deep Focus") { return }
            deepFocus.end(message: "Deep Focus ended")
        case .appRule(let id, let behavior, let darkness):
            if let behavior {
                let name = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
                    .map { FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: "") } ?? id
                var rule = AppRules.rule(for: id, in: settings.appRules) ?? AppRule(bundleID: id, name: name, behavior: behavior)
                rule.behavior = behavior
                rule.darkness = darkness
                AppRules.upsert(rule, into: &settings.appRules)
            } else {
                settings.appRules.removeAll { $0.bundleID == id }
            }
        case .login(let on):
            if let err = LoginItem.set(on) { HUD.shared.show("Open at Login: \(err)", duration: 4) }
            else if LoginItem.needsApproval { LoginItem.openSystemSettings() }
            menu.refresh()
        case .settings: showSettings()
        case .measure: measurePower()
        case .update(let install):
            if install { installUpdateNow() } else { checkForUpdates() }
        case .darkness(let d): settings.opacity = d
        case .autoVideo(let m): settings.autoVideo = m
        case .display(let i, let on):
            if let err = setDisplay(i, on: on) { HUD.shared.show(err, duration: 3) }
        case .status, .doctor, .savings, .stats, .displays:
            break   // answered by `remoteCommand` to the asker only, never broadcast
        case .quit: quit()
        case .uninstall:
            // Confirm first: removing the login item and then having the user keep focusing
            // would leave PixelFocus running but no longer starting at login.
            if deepFocus.isActive, !confirmEndDeepFocus(action: "Uninstall") { return }
            deepFocus.end()
            LoginItem.set(false)
            quit()
        }
    }

    /// Every *user-initiated* on/off goes through here so automation knows not to fight it.
    func userSetEnabled(_ on: Bool) {
        if !on && deepFocus.isActive { showDeepFocusRemaining(); return }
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
        if deepFocus.isActive {
            guard confirmEndDeepFocus(action: "Quit PixelFocus") else { return }
        }
        focus.setEnabled(false)
        NSApp.terminate(nil)
    }

    @objc func followFocus() {
        automation.userSetEnabled(true, onBattery: power.onBattery)
        ruleVideoDeclinedPID = FrontApp.currentPID
        ruleVideoActive = false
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
        let previousApp = FrontApp.current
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
                if case .crop(let anchor, let rect) = self.cropTarget(for: r) {
                    self.focus.setMode(.crop(anchor: anchor, rect: rect))
                }
                self.hint("Area cropped · \(self.settings.key(.crop).display) to re-crop · \(self.settings.key(.toggle).display) to turn off")
            case .multi(let picks):
                self.focus.resume()
                let targets = picks.map { pick -> FocusTarget in
                    switch pick {
                    case .window(let w): return .window(w.id)
                    case .rect(let r): return self.cropTarget(for: r)
                    }
                }
                self.focus.setMode(.multi(targets))
                self.hint("\(targets.count) areas visible · \(self.settings.key(.addWindow).display) adds the current window")
            }
        }
    }

    /// A dragged rectangle, anchored to the window underneath when it lies mostly inside one,
    /// so the area moves with that window; otherwise fixed on screen.
    private func cropTarget(for r: NSRect) -> FocusTarget {
        if let w = focus.window(at: CGPoint(x: r.midX, y: r.midY)), Geometry.coverage(of: r, in: w.frame) > 0.6 {
            return .crop(anchor: w.id, rect: Geometry.relative(r, to: w.frame))
        }
        return .crop(anchor: nil, rect: r)
    }

    /// Adds the focused window to what's visible (pin → two windows, crop → crop + window…), or
    /// takes it back out when it's already lit. In follow mode it simply pins the window.
    @objc func addCurrentWindow() {
        guard let w = focus.focusedWindow() else {
            hint("Click the window you want to add, then press \(settings.key(.addWindow).display)")
            return
        }
        let current: FocusMode = focus.isEnabled ? focus.mode : .follow
        let (next, added) = current.togglingWindow(w.id)
        automation.userSetEnabled(true, onBattery: power.onBattery)
        focus.setMode(next)
        let key = settings.key(.addWindow).display
        switch (next, added) {
        case (.pin, true):
            hint("Window pinned · switch to another window and press \(key) to add it")
        case (.multi(let t), true):
            hint("\(t.count) areas visible · \(key) on a lit window removes it")
        case (.follow, false):
            hint("Window removed · following the focused window")
        default:
            hint("Window removed · \(next.targets.count) area\(next.targets.count == 1 ? "" : "s") visible")
        }
    }
}
