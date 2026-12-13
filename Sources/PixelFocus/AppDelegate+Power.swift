import AppKit
import PixelFocusCore

extension AppDelegate {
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


    func hint(_ s: String, duration: TimeInterval = 2.2) {
        if settings.showHints { HUD.shared.show(s, duration: duration) }
    }


    func reportHotKeyConflicts(_ failed: [HotKeyAction]) {
        shortcutConflicts = failed
        guard !failed.isEmpty else { return }
        let names = failed.map { "\(settings.key($0).display) (\($0.title))" }.joined(separator: ", ")
        HUD.shared.show("Shortcut already used by another app: \(names). Change it in Settings.", duration: 5)
    }
}
