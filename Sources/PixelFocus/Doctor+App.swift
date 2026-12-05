import AppKit
import PixelFocusCore

extension DoctorReport {
    /// What any process running this binary can tell (used by the CLI when the app isn't running).
    static func basic(running: Bool) -> DoctorReport {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        var arch = "arm64"
        #if arch(x86_64)
        arch = "x86_64"
        #endif
        return DoctorReport(version: appVersion, appPath: enclosingAppURL?.path ?? Bundle.main.bundlePath,
                            signing: CodeSigning.reportSigning,
                            macOS: "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)", architecture: arch,
                            running: running, openAtLogin: LoginItem.isEnabled,
                            autoUpdateCheck: Settings.shared.autoCheckUpdates,
                            lastUpdateCheck: Settings.shared.lastUpdateCheck)
    }
}
