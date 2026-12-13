import AppKit
import SwiftUI
import PixelFocusCore

extension AppDelegate {
    // MARK: - Windows

    func makeWindow(_ title: String, _ view: some View) -> NSWindow {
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
