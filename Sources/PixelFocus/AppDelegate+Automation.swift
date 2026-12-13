import AppKit
import PixelFocusCore

extension AppDelegate {
    // MARK: - Automation

    /// Poll for video playback only when it could change anything.
    func updateMediaPolling() {
        let relevant = settings.autoVideo == .always || (settings.autoVideo == .onBattery && power.onBattery)
        media.setActive(relevant)
    }

    /// Runs the automation policy with fresh inputs and applies its decision.
    func evaluateAutomation() {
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
}
