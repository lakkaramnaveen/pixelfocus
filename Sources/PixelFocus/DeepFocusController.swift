import AppKit
import PixelFocusCore

/// Enforces a Deep Focus session: only the allowed apps may come to the front (others are
/// hidden the moment they activate or launch), Wi-Fi stays off if requested, and the session
/// ends on time.
///
/// Safety properties:
/// - System UI (password prompts, Force Quit, notifications) is always allowed, so the session
///   can never lock the user out (see `DeepFocusSession.systemAllowed`).
/// - The session is persisted, so a crash or restart neither loses it nor leaves Wi-Fi off for
///   good: on the next launch it resumes, or ends and restores Wi-Fi if time ran out.
/// - Wi-Fi is turned back on only if *we* turned it off.
///
/// Hiding uses `NSRunningApplication.hide()`, which needs no permission. We never quit apps,
/// so nothing is lost.
final class DeepFocusController {
    private(set) var session: DeepFocusSession?
    var isActive: Bool { session != nil }

    /// Session started, ended, or the remaining time ticked over.
    var onChange: (() -> Void)?
    /// User-facing messages (blocked app, Wi-Fi errors, session ended).
    var onMessage: ((String) -> Void)?

    private let defaultsKey = "deepFocusSession"
    private let selfID = Bundle.main.bundleIdentifier
    private var tokens: [NSObjectProtocol] = []
    private var timer: Timer?
    private var lastReturn: Date = .distantPast
    private var lastBlockedMessage: Date = .distantPast
    /// Apps we hid, so they can be brought back (without stealing focus) when the session ends.
    /// Saved with the session: if PixelFocus restarts mid-session (crash, update), the apps it
    /// hid before are still un-hidden at the end. (Process IDs stay valid while those apps run.)
    private var hiddenByUs = Set<pid_t>() {
        didSet {
            if hiddenByUs.isEmpty { UserDefaults.standard.removeObject(forKey: hiddenKey) }
            else { UserDefaults.standard.set(hiddenByUs.map(Int.init), forKey: hiddenKey) }
        }
    }
    private let hiddenKey = "deepFocusHiddenPIDs"

    var remainingText: String? {
        guard let s = session else { return nil }
        return s.remaining(at: Date()).map { "\(DeepFocusSession.format($0)) left" } ?? "until you end it"
    }

    // MARK: - Lifecycle

    /// Call once at launch: resumes an interrupted session or cleans up an expired one.
    func restore() {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey),
              let s = try? JSONDecoder().decode(DeepFocusSession.self, from: data) else { return }
        guard s.isPlausible else {
            // Corrupted record: drop it, but still turn Wi-Fi back on if it says we turned it off.
            if s.shouldRestoreWiFi { WiFi.setPower(true) }
            UserDefaults.standard.removeObject(forKey: defaultsKey)
            UserDefaults.standard.removeObject(forKey: hiddenKey)
            return
        }
        session = s
        let saved = (UserDefaults.standard.array(forKey: hiddenKey) as? [Int]) ?? []
        hiddenByUs = Set(saved.compactMap { pid_t(exactly: $0) }.filter { $0 > 0 })
        if s.isExpired(at: Date()) {
            end(message: "Deep Focus ended while PixelFocus wasn't running")
        } else {
            beginEnforcing()
            onMessage?("Deep Focus resumed · \(remainingText ?? "")")
        }
    }

    func start(allowedBundleIDs: [String], minutes: Int?, wifiOff: Bool) {
        guard !isActive, !allowedBundleIDs.isEmpty else { return }
        let wasOn = WiFi.isOn ?? false
        let s = DeepFocusSession(allowedBundleIDs: allowedBundleIDs, startedAt: Date(), minutes: minutes,
                                 wifiOff: wifiOff && wasOn, wifiWasOn: wasOn)
        session = s
        wifiEnforcementFailed = false
        persist()   // before touching Wi-Fi, so a crash right after can still restore it
        if s.wifiOff, let err = WiFi.setPower(false) { onMessage?("Couldn't turn off Wi-Fi: \(err)") }
        beginEnforcing()
    }

    func end(message: String? = nil) {
        guard let s = session else { return }
        if s.shouldRestoreWiFi, let err = WiFi.setPower(true) { onMessage?("Couldn't turn Wi-Fi back on: \(err)") }
        session = nil
        UserDefaults.standard.removeObject(forKey: defaultsKey)
        stopEnforcing()
        for app in NSWorkspace.shared.runningApplications where hiddenByUs.contains(app.processIdentifier) {
            app.unhide()
        }
        hiddenByUs.removeAll()
        if let message { onMessage?(message) }
        onChange?()
    }

    // MARK: - Enforcement

    private func beginEnforcing() {
        stopEnforcing()
        let nc = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.didLaunchApplicationNotification,
                     NSWorkspace.didUnhideApplicationNotification] {
            tokens.append(nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] n in
                let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                MainActor.assumeIsolated {
                    self?.check(app, activated: name == NSWorkspace.didActivateApplicationNotification)
                }
            })
        }
        tokens.append(nc.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        })
        // The clock set forward past the end: end now, not at the next 5 s tick.
        tokens.append(NotificationCenter.default.addObserver(forName: .NSSystemClockDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        })
        hideDisallowedApps()
        returnToAllowedApp()

        // Coarse timer: expiry, the menu's minutes, and keeping Wi-Fi off if it was switched back on.
        let t = Timer(timeInterval: 5, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        t.tolerance = 1
        RunLoop.main.add(t, forMode: .common)
        timer = t
        onChange?()
    }

    private func stopEnforcing() {
        // From both centres (the clock-change one is on the default centre; removing a token a
        // centre doesn't hold does nothing).
        tokens.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0); NotificationCenter.default.removeObserver($0) }
        tokens = []
        timer?.invalidate(); timer = nil
    }

    private var lastMinute: Int?
    private var wifiEnforcementFailed = false
    private func tick() {
        guard let s = session else { return }
        if s.isExpired(at: Date()) {
            end(message: "Deep Focus complete · nice work")
            return
        }
        if s.wifiOff, !wifiEnforcementFailed, WiFi.isOn == true {
            if let err = WiFi.setPower(false) {
                // e.g. "require administrator authorization" is on: say so once, don't retry every 5 s.
                wifiEnforcementFailed = true
                onMessage?("Couldn't keep Wi-Fi off: \(err)")
            } else {
                onMessage?("Wi-Fi stays off during Deep Focus")
            }
        }
        let minute = s.remaining(at: Date()).map { Int(min($0, 1e7) / 60) }
        if minute != lastMinute { lastMinute = minute; onChange?() }
    }

    private func allows(_ app: NSRunningApplication) -> Bool {
        session?.allows(bundleID: app.bundleIdentifier, selfBundleID: selfID) ?? true
    }

    private func check(_ app: NSRunningApplication?, activated: Bool) {
        guard isActive, let app, app.activationPolicy == .regular, !allows(app) else { return }
        hide(app)
        if activated { returnToAllowedApp() }
        if Date().timeIntervalSince(lastBlockedMessage) > 3 {
            lastBlockedMessage = Date()
            onMessage?("\(app.localizedName ?? "That app") is blocked during Deep Focus · \(remainingText ?? "")")
        }
    }

    private func hideDisallowedApps() {
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular && !allows(app) {
            hide(app)
        }
    }

    private func hide(_ app: NSRunningApplication) {
        if !app.isHidden, !hiddenByUs.contains(app.processIdentifier) { hiddenByUs.insert(app.processIdentifier) }
        app.hide()
    }

    /// Brings an allowed app back to the front. `openApplication` is used because, since
    /// macOS 14, `activate()` from a background app is often ignored.
    private func returnToAllowedApp() {
        guard let s = session, Date().timeIntervalSince(lastReturn) > 0.4 else { return }
        lastReturn = Date()
        let running = NSWorkspace.shared.runningApplications
        let url: URL
        if let target = s.allowedBundleIDs.lazy.compactMap({ id in running.first { $0.bundleIdentifier == id } }).first,
           let u = target.bundleURL {
            if target.isActive { return }
            target.unhide()
            url = u
        } else if let u = s.allowedBundleIDs.lazy.compactMap({ NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }).first {
            // Every allowed app was quit: relaunch the first one rather than leave a black screen.
            url = u
        } else {
            return
        }
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.activates = true
        NSWorkspace.shared.openApplication(at: url, configuration: cfg)
    }

    private func persist() {
        guard let s = session, let data = try? JSONEncoder().encode(s) else { return }
        UserDefaults.standard.set(data, forKey: defaultsKey)
    }
}
