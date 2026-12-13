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
    /// Whether automation last lit its video in picture-in-picture (switches only on changes).
    private var automationVideoInPiP = false
    /// Video mode: finds the player and keeps the lit area on it as the page scrolls.
    private let videoLocator = VideoLocator()
    private var videoRefreshTimer: Timer?
    private var videoScrollMonitor: Any?
    private var videoRescanWork: DispatchWorkItem?
    private var videoScanInFlight = false
    private var videoBackoff = RescanBackoff()
    /// Restricted "Deep Focus" sessions (allowed apps only, optional Wi-Fi off, timed).
    let deepFocus = DeepFocusController()
    private(set) lazy var updater = Updater(settings: settings)
    private var deepFocusWindow: NSWindow?
    /// Focus mode state before the session, restored when it ends (false for a resumed session).
    private var focusWasOnBeforeDeepFocus = false
    /// The pinned / video window being tracked, so a full-screen switch (which makes apps like
    /// Chrome replace their window) can be followed instead of treated as "window closed".
    private var trackedTarget: (pid: Int32, frame: CGRect, isVideo: Bool)?
    /// Video mode was entered because the front app's rule is "Video player only" (so it ends
    /// when another app comes to the front, and follows window switches inside the app).
    private var ruleVideoActive = false
    /// The user chose "Follow" while this app was in front: don't re-apply its video rule until
    /// another app comes to the front.
    private var ruleVideoDeclinedPID: pid_t?

    init(launchCommand: Command?) {
        self.launchCommand = launchCommand
        automation = AutomationPolicy(videoMode: Settings.shared.autoVideo,
                                      onBatteryAuto: Settings.shared.autoOnBattery)
        automation.batteryThreshold = Settings.shared.autoOnBatteryBelow
    }

    // MARK: - Lifecycle

    /// SIGTERM (launchd stopping the login agent, `kill`, `pkill`) quits like the menu's Quit: by
    /// default the process just died, skipping `applicationWillTerminate`, so a Deep Focus session
    /// left its apps hidden and Wi-Fi off.
    private var terminationSignal: DispatchSourceSignal?

    func applicationDidFinishLaunching(_ note: Notification) {
        signal(SIGTERM, SIG_IGN)
        let term = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        term.setEventHandler { Log.app.notice("SIGTERM: quitting"); NSApp.terminate(nil) }
        term.resume()
        terminationSignal = term
        menu = StatusMenu(app: self)
        Log.app.notice("launched \(appVersion, privacy: .public), \(NSScreen.screens.count) display(s), Accessibility \(VideoLocator.isTrusted ? "allowed" : "not allowed", privacy: .public)")

        focus.onStateChange = { [weak self] in self?.stateChanged() }
        // Once launch has settled, out of the way of anything restored at launch.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.focus.prewarm() }
        wireFocusTracker()
        // Deep Focus: a blocked app's picture-in-picture video must not stay lit. System PiP
        // (PIPAgent) can't be traced to its app, so it's dark during a session.
        focus.allowsPictureInPicture = { [weak self] w in
            guard let s = self?.deepFocus.session else { return true }
            guard let id = SystemWindowSource.bundleID(w.pid) else { return false }
            return s.allowedBundleIDs.contains(id)
        }
        focus.stepsAsideForOverview = { [weak self] in self?.deepFocus.session == nil }
        focus.onEvent = { [weak self] e in
            if e == .targetClosed { self?.targetClosed() }
            if e == .areaOffscreen { self?.hint("Display disconnected · its area is no longer lit") }
        }
        focus.onDoubleClickBlack = { [weak self] in
            guard let self, self.settings.doubleClickExit else { return }
            self.userSetEnabled(false)
        }
        meter.coverage = { [weak self] in self?.focus.builtInCoverage ?? 0 }
        // Keep the menu bar counter current as savings accumulate (and after a measurement).
        meter.$model.dropFirst().receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.menu.updateCounter() }.store(in: &cancellables)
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
                self.focus.tracker.breakReminders = self.settings.breakReminder
                self.applyAppRule()
                self.menu.refresh()
                self.automation.videoMode = self.settings.autoVideo
                self.automation.onBatteryAuto = self.settings.autoOnBattery
                self.automation.batteryThreshold = self.settings.autoOnBatteryBelow
                self.updateMediaPolling()
                self.evaluateAutomation()
            }.store(in: &cancellables)

        CommandChannel.makeToken()   // before listening: commands without it are ignored
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(remoteCommand(_:)), name: Notify.name, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(frontAppChanged), name: NSWorkspace.didActivateApplicationNotification, object: nil)
        // Timers don't count time asleep; a timed session must end on wake if it ran out meanwhile.
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(checkFocusTimer), name: NSWorkspace.didWakeNotification, object: nil)

        power.onChange = { [weak self] _ in
            self?.updateMediaPolling()
            self?.evaluateAutomation()
        }
        // Level changes only matter while a battery threshold is waiting to trigger.
        power.onLevelChange = { [weak self] in
            guard let self, self.settings.autoOnBattery, self.settings.autoOnBatteryBelow > 0,
                  self.power.onBattery, !self.focus.isEnabled else { return }
            self.evaluateAutomation()
        }
        power.start()
        media.onChange = { [weak self] in self?.evaluateAutomation() }
        media.isInPiP = { [weak self] pid in self?.focus.isPlayingInPiP(pid) ?? false }
        updateMediaPolling()

        deepFocus.onChange = { [weak self] in self?.deepFocusChanged() }
        deepFocus.onMessage = { msg in HUD.shared.show(msg, duration: 3) }
        deepFocus.restore()
        LoginItem.migrate()
        updater.onMessage = { msg in HUD.shared.show(msg, duration: 3) }
        updater.onChange = { [weak self] in self?.menu.refresh() }
        updater.start()
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.checkAccessibilityAfterUpdate() }

        if deepFocus.isActive {
            // Resumed session: its blackout matters more than onboarding or launch options.
            if let cmd = launchCommand { handle(cmd) }
        } else if let cmd = launchCommand {
            handle(cmd)
        } else if restoreSession() {
            // Back after a crash: the user's blackout matters more than launch options.
            Log.app.notice("restored the focus session from before (crash or forced quit)")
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
        Log.app.notice("quitting")
        isTerminating = true
        deepFocus.end()   // restores Wi-Fi; a crash instead is recovered on next launch
        focus.setEnabled(false)
        HotKeyCenter.shared.unregisterAll()
        // After an update: exit non-zero so the login agent (KeepAlive on unsuccessful exit)
        // starts the new copy; the kept session record brings the blackout back.
        if restartingForUpdate && LoginItem.isRunningUnderAgent { exit(75) }
    }

    // MARK: - Updates

    /// Remembers that this version has Accessibility access, or (once per version) explains
    /// that an update dropped it. See `AccessibilityReminder`.
    private func checkAccessibilityAfterUpdate() {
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

    /// Set while quitting to restart into a freshly installed update.
    private var restartingForUpdate = false

    @objc func checkForUpdates() {
        if let r = updater.available { confirmInstall(r); return }
        updater.check(userInitiated: true) { [weak self] outcome in
            if case .available(let r)? = outcome { self?.confirmInstall(r) }
        }
    }

    /// `pixelfocus update install`: no dialog, for scripts.
    private func installUpdateNow() {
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

    private func stateChanged() {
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

    // MARK: - Timed focus

    /// The running timed session (`pixelfocus on 25`), if any.
    private(set) var focusTimer: FocusTimer?
    private var focusTimerFire: Timer?

    /// Turns focus on for `minutes`, then off. Called again while on, it sets a new end time.
    func startFocusTimer(minutes: Int) {
        if deepFocus.isActive { showDeepFocusRemaining(); return }   // Deep Focus decides when it ends
        // The CLI checks this already; a Shortcuts variable can bypass the action's own range.
        guard FocusTimer.validMinutes(minutes) != nil else {
            hint("Choose between 1 and \(FocusTimer.validRange.upperBound) minutes"); return
        }
        let timer = FocusTimer(minutes: minutes, from: Date())
        focusTimer = timer
        // Always the user path, even when already on: if automation turned focus on (a video),
        // this makes it the user's session, so automation won't switch it off before the time is up.
        userSetEnabled(true)
        saveSession()
        scheduleFocusTimer()
        menu.refresh()
        hint("Focus on for \(DeepFocusSession.format(timer.remaining(at: Date()))) · \(settings.key(.toggle).display) to stop early")
    }

    @objc func startTimedFocusFromMenu(_ sender: NSMenuItem) { startFocusTimer(minutes: sender.tag) }

    private func scheduleFocusTimer() {
        focusTimerFire?.invalidate()
        focusTimerFire = nil
        guard let timer = focusTimer else { return }
        let t = Timer(fire: timer.endsAt, interval: 0, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.checkFocusTimer() } }
        t.tolerance = 1
        RunLoop.main.add(t, forMode: .common)
        focusTimerFire = t
    }

    private func cancelFocusTimer() {
        focusTimer = nil
        focusTimerFire?.invalidate()
        focusTimerFire = nil
    }

    /// Ends the session if its time is up; otherwise re-arms (after sleep the old timer is late).
    @objc private func checkFocusTimer() {
        guard let timer = focusTimer else { return }
        guard timer.isExpired(at: Date()) else { scheduleFocusTimer(); return }
        cancelFocusTimer()
        guard focus.isEnabled, !deepFocus.isActive else { saveSession(); return }
        sessionEndPrefix = "Focus session done"
        userSetEnabled(false)   // shows the summary, with this prefix
        sessionEndPrefix = nil
    }

    // MARK: - Crash recovery

    private static let sessionKey = "focusSession"
    private var savedSessionMode: FocusMode??
    private var savedTimerEnd: Date?

    /// Keeps a record of what's lit so a crash restart can put it back (see `FocusSessionRecord`).
    /// Writes only on real changes: a video's player rect moves while scrolling, so it's stored
    /// as "the whole window" and re-found after a restore.
    /// Keep the saved session on the way out (restarting into an update), so focus comes back.
    private var preserveSessionOnExit = false

    private func saveSession() {
        if preserveSessionOnExit { return }
        var mode: FocusMode? = focus.isEnabled ? focus.mode : nil
        if case .video(let id, _)? = mode { mode = .video(window: id, rect: nil) }
        let timerEnd = mode == nil ? nil : focusTimer?.endsAt
        guard savedSessionMode != .some(mode) || savedTimerEnd != timerEnd else { return }
        savedSessionMode = .some(mode)
        savedTimerEnd = timerEnd
        let d = UserDefaults.standard
        if let mode, let data = FocusSessionRecord(mode: mode, timerEndsAt: timerEnd).encoded() {
            d.set(data, forKey: Self.sessionKey)
        } else {
            d.removeObject(forKey: Self.sessionKey)
        }
    }

    /// After an unexpected exit, turns focus back on with the same windows and areas. Windows
    /// that are gone by now simply drop out (the resolver falls back to following focus).
    /// Returns whether a session was restored.
    private func restoreSession() -> Bool {
        let d = UserDefaults.standard
        guard var rec = FocusSessionRecord.decode(d.data(forKey: Self.sessionKey)) else { return false }
        guard rec.shouldRestore(now: Date()) else {
            d.removeObject(forKey: Self.sessionKey)   // it crashed right after the last restore
            return false
        }
        rec.restoredAt = Date()
        d.set(rec.encoded(), forKey: Self.sessionKey)
        savedSessionMode = .some(rec.mode)
        savedTimerEnd = rec.timerEndsAt
        focusTimer = rec.timerEndsAt.map(FocusTimer.init(endsAt:))   // shouldRestore checked it's still running
        automation.userSetEnabled(true, onBattery: power.onBattery)
        focus.setMode(rec.mode)
        scheduleFocusTimer()
        if case .video = rec.mode { rescanVideo(fullScan: true) }
        hint("PixelFocus restarted · focus restored")
        return true
    }

    // MARK: - Per-app rules

    @objc private func frontAppChanged() {
        if FrontApp.currentPID != ruleVideoDeclinedPID {
            ruleVideoDeclinedPID = nil
        }
        applyAppRule()
    }

    /// Applies the front app's rule (darkness, "don't black out", "video player only").
    /// Idempotent: safe to call on every state change.
    private func applyAppRule() {
        guard let front = FrontApp.current, front.processIdentifier != getpid() else { return }
        let rule = AppRules.rule(for: front.bundleIdentifier, in: settings.appRules)
        focus.opacityOverride = rule?.darkness
        focus.blackoutPaused = rule?.behavior == .noBlackout && !deepFocus.isActive   // Deep Focus always blacks out
        guard focus.isEnabled else { return }

        // Rule-driven video mode belongs to one app: leave it when another app comes forward.
        if ruleVideoActive, case .video(let id, _) = focus.mode,
           focus.windowInfo(id: id)?.pid != front.processIdentifier {
            ruleVideoActive = false
            focus.setMode(.follow)
            return   // setMode → stateChanged → applyAppRule again for the new app
        }
        if rule?.behavior == .videoPlayer, focus.mode == .follow, VideoLocator.isTrusted,
           ruleVideoDeclinedPID != front.processIdentifier, !videoScanInFlight {
            ruleVideoActive = true
            focusVideo(pid: front.processIdentifier, automatic: true)
        }
    }

    /// Menu: set the front app's behavior. representedObject = [bundleID, name, behavior raw value or ""].
    @objc func setAppBehavior(_ sender: NSMenuItem) {
        guard let v = sender.representedObject as? [String], v.count == 3 else { return }
        if v[2].isEmpty {
            settings.appRules.removeAll { $0.bundleID == v[0] }
        } else if let b = AppBehavior(rawValue: v[2]) {
            var rule = AppRules.rule(for: v[0], in: settings.appRules) ?? AppRule(bundleID: v[0], name: v[1], behavior: b)
            rule.behavior = b
            AppRules.upsert(rule, into: &settings.appRules)
        }
    }

    /// Menu: set the front app's darkness. representedObject = [bundleID, name, darkness or "" for default].
    @objc func setAppDarkness(_ sender: NSMenuItem) {
        guard let v = sender.representedObject as? [String], v.count == 3 else { return }
        var rule = AppRules.rule(for: v[0], in: settings.appRules)
            ?? AppRule(bundleID: v[0], name: v[1], behavior: .window)
        rule.darkness = Double(v[2])
        AppRules.upsert(rule, into: &settings.appRules)
    }

    private func rememberTarget() {
        guard focus.isEnabled else { trackedTarget = nil; return }
        switch focus.mode {
        case .pin(let id), .video(let id, _):
            if let w = focus.windowInfo(id: id) {
                var isVideo = false
                if case .video = focus.mode { isVideo = true }
                trackedTarget = (w.pid, w.frame, isVideo)
            }
        default:
            trackedTarget = nil
        }
    }

    /// The pinned / video window vanished. If it was a full-screen switch, follow the app's new
    /// window (re-finding the player in video mode); otherwise it really closed: follow focus.
    private func targetClosed() {
        guard let t = trackedTarget else {
            hint("Window closed · following the focused window")
            return
        }
        trackedTarget = nil
        // Wait for the full-screen animation (~0.7 s) to settle before looking at the new window.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            guard let self, self.focus.isEnabled, self.focus.mode == .follow else { return }
            let screens = NSScreen.screens.map(\.frame)
            guard let w = self.focus.mainWindow(ofPID: t.pid),
                  WindowSelector.isFullScreenLike(t.frame, screens: screens)
                    || WindowSelector.isFullScreenLike(w.frame, screens: screens) else {
                self.hint("Window closed · following the focused window")
                return
            }
            if t.isVideo, VideoLocator.isTrusted {
                self.focusVideo(pid: t.pid, automatic: true)
            } else {
                self.focus.setMode(.pin(w.id))
            }
        }
    }

    // MARK: - Commands (menu, shortcuts, CLI)

    private func perform(_ a: HotKeyAction) {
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
    @objc private func remoteCommand(_ n: Notification) {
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
    private func wireFocusTracker() {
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

    private func handle(_ command: Command) {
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
    private func startDeepFocusWithFrontmostApp(minutes: Int) {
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

    private func showDeepFocusRemaining() {
        HUD.shared.show("Deep Focus · \(deepFocus.remainingText ?? "") · to end early: \(settings.key(.deepFocus).display) or the menu bar icon", duration: 2.5)
    }

    /// Deliberate friction: ending early needs a confirmation in a real dialog.
    private func confirmEndDeepFocus(action: String) -> Bool {
        let a = NSAlert()
        a.messageText = "End Deep Focus early?"
        a.informativeText = "You have \(deepFocus.remainingText ?? "time") left. Staying with it is usually worth it."
        a.addButton(withTitle: "Keep Focusing")
        a.addButton(withTitle: action)
        return runAlert(a) == .alertSecondButtonReturn
    }

    /// Every dialog goes through here: above the blackout (an alert at the normal level would
    /// open *under* the mask and block the app invisibly), and in front.
    private func runAlert(_ a: NSAlert) -> NSApplication.ModalResponse {
        NSApp.activate(ignoringOtherApps: true)
        a.window.level = Levels.hud
        return a.runModal()
    }

    private func deepFocusChanged() {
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

    // MARK: - Video focus

    @objc func focusVideoFromMenu() { focusVideo() }

    /// Lights only the video player. Target app: `pid`, else the app playing video, else the
    /// focused app. Without Accessibility access, falls back to pinning the whole window.
    private func focusVideo(pid: Int32? = nil, automatic: Bool = false) {
        if !automatic { automation.userSetEnabled(true, onBattery: power.onBattery) }
        guard let target = pid ?? media.videoApp()?.processIdentifier ?? focus.focusedWindow()?.pid else {
            hint("Click the window with the video, then press \(settings.key(.video).display)")
            return
        }
        let windows = focus.windows(ofPID: target)
        guard let front = windows.first else {
            if !automatic { hint("No visible video window") }
            return
        }
        guard VideoLocator.isTrusted else {
            focus.setMode(.pin(front.id))
            if !automatic { VideoLocator.requestTrust() }
            hint("Allow PixelFocus in Accessibility settings to light only the player · whole window for now", duration: 4)
            return
        }
        UserDefaults.standard.set(appVersion, forKey: "accessibilityGrantedVersion")
        // Enter video mode synchronously (whole window lit) so state is consistent for
        // automation and the menu; the scan then narrows the hole to the player (~0.1 s).
        focus.setMode(.video(window: front.id, rect: nil))
        videoScanInFlight = true
        videoLocator.locate(pid: target, windows: windows, fullScan: true) { [weak self] hit in
            guard let self else { return }
            self.videoScanInFlight = false
            guard self.focus.isEnabled, case .video(front.id, _) = self.focus.mode else { return }
            if let hit, let w = windows.first(where: { $0.id == hit.windowID }) {
                self.focus.setMode(.video(window: hit.windowID, rect: Geometry.relative(hit.rect, to: w.frame)))
                if !automatic { self.hint("▶︎ Video focus · \(self.settings.key(.toggle).display) to turn off") }
            } else if !automatic {
                // Stay in video mode: periodic rescans pick the player up once the page shows one.
                self.hint("No video player found · showing the whole window")
            }
        }
    }

    /// Re-locates the player in the current video window (page scrolled, resized, navigated).
    private func rescanVideo(fullScan: Bool = false) {
        guard focus.isEnabled, case .video(let id, let current) = focus.mode else { return }
        guard !videoScanInFlight else { return }   // its completion schedules the next check
        guard let win = focus.windowInfo(id: id) else {
            // Window minimized or on another Space: keep checking, ever more slowly.
            scheduleVideoRescan(after: videoBackoff.next(found: false))
            return
        }
        // Rule-driven video mode follows window switches inside the app (e.g. another Chrome window).
        if ruleVideoActive, let main = focus.mainWindow(ofPID: win.pid), main.id != id,
           FrontApp.currentPID == win.pid {
            focusVideo(pid: win.pid, automatic: true)
            return
        }
        videoScanInFlight = true
        videoLocator.locate(pid: win.pid, windows: [win], fullScan: fullScan) { [weak self] hit in
            guard let self else { return }
            self.videoScanInFlight = false
            // The user may have switched modes while we were scanning.
            guard self.focus.isEnabled, case .video(id, _) = self.focus.mode else { return }
            let rel = hit.map { Geometry.relative($0.rect, to: win.frame) }
            if !Self.nearlyEqual(rel, current) { self.focus.setMode(.video(window: id, rect: rel)) }
            self.scheduleVideoRescan(after: self.videoBackoff.next(found: hit != nil))
        }
    }

    /// One-shot, so the interval can follow `RescanBackoff`.
    private func scheduleVideoRescan(after delay: TimeInterval) {
        videoRefreshTimer?.invalidate()
        let t = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.videoRefreshTimer = nil
                self?.rescanVideo()
            }
        }
        t.tolerance = delay * 0.25
        RunLoop.main.add(t, forMode: .common)
        videoRefreshTimer = t
    }

    /// Runs only while video mode is on: a slow periodic rescan, plus a quick one after the user
    /// scrolls or clicks in the video window. While scrolling, the whole window is shown so the
    /// moving player is never hidden under the black.
    private func updateVideoTracking() {
        var activeID: UInt32?
        if focus.isEnabled, case .video(let id, _) = focus.mode { activeID = id }

        guard activeID != nil else {
            if videoRefreshTimer != nil || videoScrollMonitor != nil {
                videoRefreshTimer?.invalidate(); videoRefreshTimer = nil
                if let m = videoScrollMonitor { NSEvent.removeMonitor(m) }
                videoScrollMonitor = nil
                videoRescanWork?.cancel(); videoRescanWork = nil
                videoLocator.reset()
            }
            return
        }
        if videoRefreshTimer == nil && !videoScanInFlight {
            videoBackoff.reset()
            scheduleVideoRescan(after: videoBackoff.current)
        }
        if videoScrollMonitor == nil {
            videoScrollMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.scrollWheel, .leftMouseUp]) { [weak self] e in
                guard let self, self.focus.isEnabled, case .video(let id, let rect) = self.focus.mode,
                      let win = self.focus.windowInfo(id: id) else { return }
                // Scrolls only matter inside the video window; with an app rule active, a click
                // anywhere may have switched to another window of that app.
                let inside = win.frame.contains(NSEvent.mouseLocation)
                guard inside || (self.ruleVideoActive && e.type == .leftMouseUp) else { return }
                if e.type == .scrollWheel, rect != nil { self.focus.setMode(.video(window: id, rect: nil)) }
                self.videoRescanWork?.cancel()
                // A click may have switched tabs: re-read the page. A scroll only moves the player.
                let full = e.type == .leftMouseUp
                self.videoBackoff.reset()
                let work = DispatchWorkItem { [weak self] in self?.rescanVideo(fullScan: full) }
                self.videoRescanWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
            }
        }
    }

    private static func nearlyEqual(_ a: CGRect?, _ b: CGRect?) -> Bool {
        switch (a, b) {
        case (nil, nil): return true
        case let (a?, b?):
            return abs(a.minX - b.minX) < 2 && abs(a.minY - b.minY) < 2
                && abs(a.width - b.width) < 2 && abs(a.height - b.height) < 2
        default: return false
        }
    }

    /// Menu slider: applied immediately (the menu's tracking run loop would delay the settings
    /// observer until the menu closes, and the dimming should follow the drag live).
    func setDarkness(_ v: Double) {
        guard abs(settings.opacity - v) > 0.001 else { return }
        settings.opacity = v
        focus.invalidate()
    }

    @objc func setMenuBarCounter(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let c = MenuBarCounter(rawValue: raw) {
            settings.menuBarCounter = c
            menu.updateCounter()
        }
    }

    @objc func toggleKeepMenuBar() { settings.keepMenuBar.toggle() }

    /// The menu's "Black Out Displays" items (tag: the display's number, from 1).
    @objc func toggleDisplay(_ sender: NSMenuItem) {
        let screens = ScreenInfo.current
        guard screens.indices.contains(sender.tag - 1) else { return }
        let s = screens[sender.tag - 1]
        setDisplay(sender.tag, on: !s.isCovered(builtInOnly: settings.builtInOnly, uncovered: settings.uncoveredDisplays))
    }

    /// Blacks out display `index` (1-based, as listed) or leaves it as is. Returns an error message.
    @discardableResult
    func setDisplay(_ index: Int, on: Bool) -> String? {
        let screens = ScreenInfo.current
        guard screens.indices.contains(index - 1) else { return "No display \(index) (there are \(screens.count))" }
        let screen = screens[index - 1]
        guard !screen.id.isEmpty else { return "macOS gives no identity for display \(index)" }
        let r = ScreenInfo.setting(screen, covered: on, among: screens,
                                   builtInOnly: settings.builtInOnly, uncovered: settings.uncoveredDisplays)
        if r.builtInOnly != settings.builtInOnly { settings.builtInOnly = r.builtInOnly }
        if r.uncovered != settings.uncoveredDisplays { settings.uncoveredDisplays = r.uncovered }
        hint("\(screen.name.isEmpty ? "Display \(index)" : screen.name): \(on ? "blacked out" : "left as is")")
        return nil
    }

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
        guard !deepFocus.isActive else { return }   // the session owns the screen until it ends
        let video = settings.autoVideo == .off ? nil : media.videoApp()
        let (action, recheckAt) = automation.evaluate(
            videoPID: video?.processIdentifier, onBattery: power.onBattery,
            isEnabled: focus.isEnabled, now: ProcessInfo.processInfo.systemUptime, batteryPercent: power.percent)

        switch action {
        case .none:
            // Automation's video session: follow the video into and out of picture-in-picture.
            // Only on a change, so a mode you picked yourself meanwhile isn't overridden.
            if case .video(let pid)? = automation.reason, focus.isEnabled {
                let inPiP = focus.isPlayingInPiP(pid)
                if inPiP != automationVideoInPiP { lightVideo(pid: pid, announce: false) }
            }
        case .enableForVideo(let pid):
            lightVideo(pid: pid, announce: true, name: video?.localizedName)
        case .enableForBattery:
            focus.setEnabled(true)
            hint("On battery · focus on · \(settings.key(.toggle).display) to turn off")
        case .disable:
            focus.setEnabled(false)
            hint(power.onBattery ? "Video ended · focus off" : "Plugged in · focus off")
        }

        if let at = recheckAt {
            let delay = max(0.1, at - ProcessInfo.processInfo.systemUptime)
            let t = Timer(timeInterval: delay, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.evaluateAutomation() } }
            t.tolerance = min(1, delay * 0.1)   // seconds away: let macOS group the wake-up with others
            RunLoop.main.add(t, forMode: .common)
            automationTimer = t
        }
    }

    /// What automation lights for a playing video. In picture-in-picture the PiP window is lit
    /// in every mode, so follow the window you're working in; otherwise light the player (or
    /// pin its window). Only switches when the right mode isn't already on.
    private func lightVideo(pid: Int32, announce: Bool, name: String? = nil) {
        let inPiP = focus.isPlayingInPiP(pid)
        automationVideoInPiP = inPiP
        if inPiP {
            focus.setMode(.follow)
            if !announce { hint("▶︎ Picture in picture · the rest stays dark") }
        } else if settings.videoOnly && VideoLocator.isTrusted {
            focusVideo(pid: pid, automatic: true)
        } else if let w = focus.mainWindow(ofPID: pid) {
            focus.setMode(.pin(w.id))
        } else {
            focus.setEnabled(true)
        }
        if announce {
            hint("▶︎ \(name ?? "Video") is playing\(inPiP ? " in picture in picture" : "") · focus on · \(settings.key(.toggle).display) to turn off")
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

    /// Quitting turns focus off; that's not the moment for a session summary.
    private var isTerminating = false
    /// Put in front of the session summary while a timed session turns focus off.
    private var sessionEndPrefix: String?

    private func hint(_ s: String, duration: TimeInterval = 2.2) {
        if settings.showHints { HUD.shared.show(s, duration: duration) }
    }

    /// Shortcuts another app already owns (for `pixelfocus doctor`).
    private var shortcutConflicts: [HotKeyAction] = []

    private func reportHotKeyConflicts(_ failed: [HotKeyAction]) {
        shortcutConflicts = failed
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

    /// Drops our reference when the window closes, so its SwiftUI view (and the view's timers,
    /// like the 1 s Accessibility check) are freed instead of firing in the background forever.
    /// Deferred one turn: never release a window from inside its own close.
    private func releaseOnClose(_ w: NSWindow, clear: @escaping @MainActor @Sendable () -> Void) {
        final class Box { var token: NSObjectProtocol? }
        let box = Box()
        box.token = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { _ in
            MainActor.assumeIsolated {
                if let t = box.token { NotificationCenter.default.removeObserver(t) }
                box.token = nil
                DispatchQueue.main.async { clear() }
            }
        }
    }

    @objc func showSettings() {
        if settingsWindow == nil {
            let w = makeWindow("PixelFocus Settings", SettingsView(meter: meter, measure: { [weak self] in
                self?.measurePower()
            }))
            settingsWindow = w
            releaseOnClose(w) { [weak self] in self?.settingsWindow = nil }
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
            if let w = onboardingWindow { releaseOnClose(w) { [weak self] in self?.onboardingWindow = nil } }
        }
        NSApp.activate(ignoringOtherApps: true)
        onboardingWindow?.makeKeyAndOrderFront(nil)
    }
}
