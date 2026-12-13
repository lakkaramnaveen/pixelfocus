import AppKit
import PixelFocusCore

extension AppDelegate {
    // MARK: - Video focus

    @objc func focusVideoFromMenu() { focusVideo() }

    /// Lights only the video player. Target app: `pid`, else the app playing video, else the
    /// focused app. Without Accessibility access, falls back to pinning the whole window.
    func focusVideo(pid: Int32? = nil, automatic: Bool = false) {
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
    func rescanVideo(fullScan: Bool = false) {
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
    func updateVideoTracking() {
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
}
