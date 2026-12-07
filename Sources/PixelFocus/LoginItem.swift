import Foundation
import ServiceManagement

/// "Open at Login", as a per-user launch agent in ~/Library/LaunchAgents.
///
/// - `RunAtLoad` starts PixelFocus at login.
/// - `KeepAlive {SuccessfulExit: false}` makes launchd restart it if it ever crashes (important
///   during Deep Focus), while a normal quit (exit 0) is respected.
///
/// Why not `SMAppService`: `.mainApp` can't restart after a crash, and `.agent` pins the job to the
/// code signature it was registered with. Ad-hoc builds get a new signature on every build, so
/// after an update launchd refuses to spawn it (EX_CONFIG / OS_REASON_CODESIGNING). A plain plist
/// pointing at the installed binary keeps working across updates. Older versions used
/// `SMAppService`; `migrate()` moves those users over.
enum LoginItem {
    static let agentLabel = "com.pixelfocus.app.login"
    /// Label of the SMAppService agent registered by 1.6 development builds (cleaned up on launch).
    private static let legacyAgentLabel = "com.pixelfocus.app.agent"

    private static var plistURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(agentLabel).plist")
    }
    private static var domain: String { "gui/\(getuid())" }

    static var isEnabled: Bool { FileManager.default.fileExists(atPath: plistURL.path) }
    /// Kept for callers written for SMAppService; a launch agent never needs approval up front.
    static var needsApproval: Bool { false }

    /// True when this process was started by our launch agent (so launchd watches over it).
    static var isRunningUnderAgent: Bool {
        ProcessInfo.processInfo.environment["XPC_SERVICE_NAME"] == agentLabel
    }

    /// Returns an error message, or nil on success.
    @discardableResult
    static func set(_ on: Bool) -> String? {
        removeLegacyRegistrations()
        if on {
            guard let exe = enclosingAppURL?.appendingPathComponent("Contents/MacOS/PixelFocus").path else {
                return "Can't find PixelFocus.app"
            }
            do {
                try FileManager.default.createDirectory(at: plistURL.deletingLastPathComponent(),
                                                        withIntermediateDirectories: true)
                let plist: [String: Any] = [
                    "Label": agentLabel,
                    "ProgramArguments": [exe],
                    "AssociatedBundleIdentifiers": [bundleID],
                    "RunAtLoad": true,
                    "KeepAlive": ["SuccessfulExit": false],
                    "ThrottleInterval": 10,
                    "ProcessType": "Interactive",
                    "LimitLoadToSessionType": "Aqua",
                ]
                let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
                try data.write(to: plistURL, options: .atomic)
            } catch {
                return error.localizedDescription
            }
            // Running as the agent's job: it's loaded already, and reloading it would kill us.
            if isRunningUnderAgent { return nil }
            launchctl("bootout", "\(domain)/\(agentLabel)")   // reload if it was already loaded
            // Loading runs it now (RunAtLoad); that instance steps aside while this one is running.
            return launchctl("bootstrap", domain, plistURL.path) == 0 ? nil : "launchctl couldn't load the login agent"
        } else {
            // `bootout` stops the job's process, and when this app was started by the agent
            // (after login, or handed over from Finder), that process is us: it would die on the
            // spot, mid-Deep Focus included. Removing the plist is enough for the next login; the
            // job unloads at logout, and a normal quit (exit 0) isn't restarted meanwhile.
            if !isRunningUnderAgent { launchctl("bootout", "\(domain)/\(agentLabel)") }
            try? FileManager.default.removeItem(at: plistURL)
            return nil
        }
    }

    /// Moves users of older versions (SMAppService login item) to the launch agent, and points
    /// the agent at this copy if the app was moved. Only from the installed copy.
    static func migrate() {
        guard isInstalledCopy, !isRunningUnderAgent else { return }
        let oldPlist = plistURL.deletingLastPathComponent().appendingPathComponent("\(legacyAgentLabel).plist")
        let legacy = SMAppService.mainApp.status == .enabled || legacyAgent.status == .enabled
                     || legacyAgent.status == .requiresApproval || FileManager.default.fileExists(atPath: oldPlist.path)
        if legacy {
            set(true)
        } else if isEnabled, agentProgramPath != enclosingAppURL?.appendingPathComponent("Contents/MacOS/PixelFocus").path {
            set(true)
        }
    }

    /// Hands this session over to the agent so a crash gets restarted. Returns true only once
    /// the agent's instance is actually running (the caller should then exit). If launchd can't
    /// start it for any reason, returns false and this instance keeps running: never zero copies.
    static func handOverToAgent() -> Bool {
        migrate()   // first launch after upgrading from an SMAppService login item
        guard isEnabled, !isRunningUnderAgent, isInstalledCopy else { return false }
        if launchctl("kickstart", "\(domain)/\(agentLabel)") != 0 {
            // Not loaded (e.g. after a manual bootout): load it, which also starts it.
            guard launchctl("bootstrap", domain, plistURL.path) == 0 else { return false }
        }
        // Ask launchd, not NSWorkspace: the agent's instance only registers as an app after it
        // starts up, and it holds off starting up until this instance has left.
        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline {
            if let pid = agentPID(), pid != getpid() { return true }
            Thread.sleep(forTimeInterval: 0.05)
        }
        return false
    }

    static func openSystemSettings() { SMAppService.openSystemSettingsLoginItems() }

    // MARK: - Helpers

    /// Only the installed app hands over: the agent launches the installed copy, so a
    /// development build (e.g. `make run` from build/) must keep running as itself.
    static var isInstalledCopy: Bool {
        guard let app = enclosingAppURL?.standardizedFileURL else { return false }
        let parent = app.deletingLastPathComponent().path
        let home = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path
        return parent == "/Applications" || parent == home
    }

    private static var agentProgramPath: String? {
        guard let data = try? Data(contentsOf: plistURL),
              let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { return nil }
        return (dict["ProgramArguments"] as? [String])?.first
    }

    /// The SMAppService agent used briefly in development builds of 1.6.
    private static var legacyAgent: SMAppService { SMAppService.agent(plistName: "\(legacyAgentLabel).plist") }

    private static func removeLegacyRegistrations() {
        do {
            if SMAppService.mainApp.status != .notRegistered { try SMAppService.mainApp.unregister() }
        } catch { NSLog("PixelFocus: couldn't remove old login item: \(error)") }
        do {
            if legacyAgent.status != .notRegistered { try legacyAgent.unregister() }
        } catch { NSLog("PixelFocus: couldn't remove old login agent: \(error)") }
        // A plain plist under the old label (also from 1.6 development builds).
        let oldPlist = plistURL.deletingLastPathComponent().appendingPathComponent("\(legacyAgentLabel).plist")
        if FileManager.default.fileExists(atPath: oldPlist.path) {
            launchctl("bootout", "\(domain)/\(legacyAgentLabel)")
            try? FileManager.default.removeItem(at: oldPlist)
        }
    }

    /// PID of the agent's running instance, from launchd.
    static func agentPID() -> pid_t? {
        let p = Process()
        let out = Pipe()
        p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        p.arguments = ["print", "\(domain)/\(agentLabel)"]
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0, let text = String(data: data, encoding: .utf8) else { return nil }
        // The job's own "pid = N" is the first one at one tab of indentation.
        for line in text.split(separator: "\n") where line.hasPrefix("\tpid = ") {
            return pid_t(line.dropFirst("\tpid = ".count).trimmingCharacters(in: .whitespaces))
        }
        return nil
    }

    @discardableResult
    private static func launchctl(_ args: String...) -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run(); p.waitUntilExit() } catch { return -1 }
        return p.terminationStatus
    }
}
