import AppKit
import PixelFocusCore

extension AppDelegate {
    // MARK: - Timed focus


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

    func scheduleFocusTimer() {
        focusTimerFire?.invalidate()
        focusTimerFire = nil
        guard let timer = focusTimer else { return }
        let t = Timer(fire: timer.endsAt, interval: 0, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.checkFocusTimer() } }
        t.tolerance = 1
        RunLoop.main.add(t, forMode: .common)
        focusTimerFire = t
    }

    func cancelFocusTimer() {
        focusTimer = nil
        focusTimerFire?.invalidate()
        focusTimerFire = nil
    }

    /// Ends the session if its time is up; otherwise re-arms (after sleep the old timer is late).
    @objc func checkFocusTimer() {
        guard let timer = focusTimer else { return }
        guard timer.isExpired(at: Date()) else { scheduleFocusTimer(); return }
        cancelFocusTimer()
        guard focus.isEnabled, !deepFocus.isActive else { saveSession(); return }
        sessionEndPrefix = "Focus session done"
        userSetEnabled(false)   // shows the summary, with this prefix
        sessionEndPrefix = nil
    }
}
