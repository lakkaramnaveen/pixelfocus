import AppKit
import SwiftUI
import Combine
import PixelFocusCore

/// Composition root: wires settings, shortcuts, the CLI channel, power events and UI
/// to the `FocusController`, which owns the actual blackout.
final class AppDelegate: NSObject, NSApplicationDelegate {
    let settings = Settings.shared
    private(set) lazy var focus = FocusController(settings: settings)
    let cropper = CropSelector()
    let power = PowerMonitor()
    let meter = PowerMeter()
    let media = MediaMonitor()
    var menu: StatusMenu!
    private var cancellables = Set<AnyCancellable>()
    var settingsWindow: NSWindow?
    var onboardingWindow: NSWindow?
    private let launchCommand: Command?
    /// Decides automatic on/off (video playing, battery). See `AutomationPolicy` for the rules.
    var automation: AutomationPolicy
    var automationTimer: Timer?
    /// Whether automation last lit its video in picture-in-picture (switches only on changes).
    var automationVideoInPiP = false
    /// Video mode: finds the player and keeps the lit area on it as the page scrolls.
    let videoLocator = VideoLocator()
    var videoRefreshTimer: Timer?
    var videoScrollMonitor: Any?
    var videoRescanWork: DispatchWorkItem?
    var videoScanInFlight = false
    var videoBackoff = RescanBackoff()
    /// Restricted "Deep Focus" sessions (allowed apps only, optional Wi-Fi off, timed).
    let deepFocus = DeepFocusController()
    private(set) lazy var updater = Updater(settings: settings)
    var deepFocusWindow: NSWindow?
    /// Focus mode state before the session, restored when it ends (false for a resumed session).
    var focusWasOnBeforeDeepFocus = false
    /// The pinned / video window being tracked, so a full-screen switch (which makes apps like
    /// Chrome replace their window) can be followed instead of treated as "window closed".
    var trackedTarget: (pid: Int32, frame: CGRect, isVideo: Bool)?
    /// Video mode was entered because the front app's rule is "Video player only" (so it ends
    /// when another app comes to the front, and follows window switches inside the app).
    var ruleVideoActive = false
    /// The user chose "Follow" while this app was in front: don't re-apply its video rule until
    /// another app comes to the front.
    var ruleVideoDeclinedPID: pid_t?

    init(launchCommand: Command?) {
        self.launchCommand = launchCommand
        automation = AutomationPolicy(videoMode: Settings.shared.autoVideo,
                                      onBatteryAuto: Settings.shared.autoOnBattery)
        automation.batteryThreshold = Settings.shared.autoOnBatteryBelow
    }

    // State for the parts in AppDelegate+*.swift (extensions can't hold stored properties).
    /// Set while quitting to restart into a freshly installed update.
    var restartingForUpdate = false
    /// The running timed session (`pixelfocus on 25`), if any.
    var focusTimer: FocusTimer?
    var focusTimerFire: Timer?
    static let sessionKey = "focusSession"
    var savedSessionMode: FocusMode??
    var savedTimerEnd: Date?
    /// Keeps a record of what's lit so a crash restart can put it back (see `FocusSessionRecord`).
    /// Writes only on real changes: a video's player rect moves while scrolling, so it's stored
    /// as "the whole window" and re-found after a restore.
    /// Keep the saved session on the way out (restarting into an update), so focus comes back.
    var preserveSessionOnExit = false
    /// Quitting turns focus off; that's not the moment for a session summary.
    var isTerminating = false
    /// Put in front of the session summary while a timed session turns focus off.
    var sessionEndPrefix: String?
    /// Shortcuts another app already owns (for `pixelfocus doctor`).
    var shortcutConflicts: [HotKeyAction] = []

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
        // Nor clock changes (set by hand, or corrected by the network after a wake): the end is a
        // time of day, so recheck it, or a session the clock skipped past ran on.
        NotificationCenter.default.addObserver(
            self, selector: #selector(checkFocusTimer), name: .NSSystemClockDidChange, object: nil)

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
}
