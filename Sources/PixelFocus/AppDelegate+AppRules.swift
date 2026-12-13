import AppKit
import PixelFocusCore

extension AppDelegate {
    // MARK: - Per-app rules

    @objc func frontAppChanged() {
        if FrontApp.currentPID != ruleVideoDeclinedPID {
            ruleVideoDeclinedPID = nil
        }
        applyAppRule()
    }

    /// Applies the front app's rule (darkness, "don't black out", "video player only").
    /// Idempotent: safe to call on every state change.
    func applyAppRule() {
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

    func rememberTarget() {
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
    func targetClosed() {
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
}
