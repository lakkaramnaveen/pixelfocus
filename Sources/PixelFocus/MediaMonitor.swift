import AppKit
import IOKit.pwr_mgt
import PixelFocusCore

/// Detects which app is playing video, from display-sleep power assertions
/// (Chrome registers "Video Wake Lock", Safari/WebKit and players do the same).
///
/// macOS has no public notification for assertion changes (verified: the private
/// `assertions.anychange` key does not fire), so this polls `IOPMCopyAssertionsByProcess`,
/// a cheap in-memory query to powerd, only while video automation is enabled.
final class MediaMonitor {
    var onChange: (() -> Void)?
    private var timer: Timer?
    private var lastPID: Int32?

    static let pollInterval: TimeInterval = 3

    func setActive(_ active: Bool) {
        if active, timer == nil {
            let t = Timer(timeInterval: Self.pollInterval, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.poll() } }
            t.tolerance = 1
            RunLoop.main.add(t, forMode: .common)
            timer = t
            poll()
        } else if !active {
            timer?.invalidate(); timer = nil
            lastPID = nil
            lastInPiP = false
        }
    }

    /// The regular (Dock) app currently playing video, preferring the frontmost one.
    func videoApp() -> NSRunningApplication? {
        var raw: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&raw) == kIOReturnSuccess,
              let dict = raw?.takeRetainedValue() as? [NSNumber: [[String: Any]]] else { return nil }
        let byPID = Dictionary(dict.map { ($0.key.int32Value, $0.value) }, uniquingKeysWith: +)
        let apps = MediaAssertions.displaySleepPIDs(byPID)
            .compactMap(Self.guiApp(for:))
            .filter { $0.processIdentifier != getpid() }
        let front = FrontApp.current
        return apps.first { $0 == front } ?? apps.min { $0.processIdentifier < $1.processIdentifier }
    }

    /// Set by the app: whether the given playing app's video is in picture-in-picture.
    var isInPiP: ((Int32) -> Bool)?
    private var lastInPiP = false

    private func poll() {
        let pid = videoApp()?.processIdentifier
        let inPiP = pid.map { isInPiP?($0) ?? false } ?? false
        if pid != lastPID || inPiP != lastInPiP {
            lastPID = pid
            lastInPiP = inPiP
            onChange?()
        }
    }

    /// Maps a PID to the user-facing app: the process itself if it's a regular app, otherwise
    /// the regular app whose bundle contains its executable (browser helper processes).
    /// Command-line tools (caffeinate) and menu-bar utilities (Amphetamine) are ignored.
    static func guiApp(for pid: Int32) -> NSRunningApplication? {
        if let app = NSRunningApplication(processIdentifier: pid), app.activationPolicy == .regular { return app }
        var buf = [CChar](repeating: 0, count: 4096)
        guard proc_pidpath(pid, &buf, UInt32(buf.count)) > 0 else { return nil }
        let path = String(cString: buf)
        return NSWorkspace.shared.runningApplications.first { app in
            guard app.activationPolicy == .regular, let url = app.bundleURL else { return false }
            return path.hasPrefix(url.path + "/")
        }
    }
}
