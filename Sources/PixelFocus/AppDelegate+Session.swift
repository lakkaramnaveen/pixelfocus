import AppKit
import PixelFocusCore

extension AppDelegate {
    // MARK: - Crash recovery



    func saveSession() {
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
    func restoreSession() -> Bool {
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
}
