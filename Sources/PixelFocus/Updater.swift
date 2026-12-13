import AppKit
import PixelFocusCore

/// Checks GitHub for a newer release and installs it in place.
///
/// Privacy: the only request is an anonymous GET of the public "latest release" JSON (and, when
/// the user agrees, the zip). The User-Agent says "PixelFocus/<version>" and nothing else; no
/// cookies or caches are kept (ephemeral session).
///
/// Installing: the zip is unpacked *next to* the running app (same volume, so the swap is a
/// rename), checked (bundle id, version, intact code signature and, for Developer ID builds,
/// the same signing team), then swapped in with
/// `replaceItemAt`. A tiny shell waits for this process to exit and opens the new copy, which
/// hands over to the login agent like any launch from Finder. Anything unexpected aborts before
/// the swap and leaves the installed app untouched.
final class Updater {
    enum State: Equatable {
        case idle, checking, downloading
        case available(ReleaseInfo)
    }

    private(set) var state: State = .idle { didSet { onChange?() } }
    var onChange: (() -> Void)?
    var onMessage: ((String) -> Void)?

    private let settings: Settings
    private var timer: Timer?
    private lazy var session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 20
        c.timeoutIntervalForResource = 300
        c.httpAdditionalHeaders = ["User-Agent": "PixelFocus/\(appVersion)", "Accept": "application/vnd.github+json"]
        return URLSession(configuration: c)
    }()

    init(settings: Settings) { self.settings = settings }

    var available: ReleaseInfo? { if case .available(let r) = state { return r } else { return nil } }

    /// Automatic checks: shortly after launch, then about once a day (the timer itself is cheap:
    /// it fires hourly with generous tolerance and returns at once unless a check is due).
    func start() {
        timer?.invalidate()
        let t = Timer(timeInterval: 3600, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.autoCheck() } }
        t.tolerance = 600
        RunLoop.main.add(t, forMode: .common)
        timer = t
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in self?.autoCheck() }
        DispatchQueue.global(qos: .utility).async { Self.removeStaleStaging() }
    }

    nonisolated private static let stagingPrefix = ".PixelFocus-update-"

    /// An update interrupted mid-way (crash, power loss, force quit) leaves its hidden staging
    /// folder, a whole copy of the app, beside the installed one. Removes those older than an
    /// hour (a younger one could belong to an update still unpacking).
    nonisolated static func removeStaleStaging(now: Date = Date()) {
        let fm = FileManager.default
        let parent = Bundle.main.bundleURL.deletingLastPathComponent()
        guard let items = try? fm.contentsOfDirectory(at: parent, includingPropertiesForKeys: [.creationDateKey]) else { return }
        for url in items where url.lastPathComponent.hasPrefix(stagingPrefix) {
            let created = (try? url.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .distantPast
            if now.timeIntervalSince(created) > 3600 { try? fm.removeItem(at: url) }
        }
    }

    private func autoCheck() {
        guard settings.autoCheckUpdates, state == .idle || available != nil,
              UpdateCheck.isDue(lastCheck: settings.lastUpdateCheck, now: Date()) else { return }
        check(userInitiated: false)
    }

    /// `userInitiated` checks report "up to date" and errors; automatic ones stay quiet unless
    /// there's something new.
    func check(userInitiated: Bool, completion: (@MainActor @Sendable (UpdateCheck.Outcome?) -> Void)? = nil) {
        guard state != .checking, state != .downloading else { return }
        let previous = state
        state = .checking
        // Held until the answer arrives (the updater lives as long as the app anyway).
        session.dataTask(with: UpdateCheck.latestURL) { data, response, error in
            DispatchQueue.main.async {
                let ok = (response as? HTTPURLResponse)?.statusCode == 200
                guard ok, let data, let release = ReleaseInfo.parse(data) else {
                    self.state = previous
                    Log.updates.error("update check failed: \(error?.localizedDescription ?? "unreadable release", privacy: .public)")
                    if userInitiated {
                        self.onMessage?(error == nil ? "Couldn't read the latest release from GitHub"
                                                     : "Couldn't check for updates · are you online?")
                    }
                    completion?(nil)
                    return
                }
                self.settings.lastUpdateCheck = Date()
                let outcome = UpdateCheck.outcome(current: appVersion, release: release)
                Log.updates.info("checked: \(release.tag, privacy: .public) is the latest")
                switch outcome {
                case .upToDate:
                    self.state = .idle
                    if userInitiated { self.onMessage?("PixelFocus \(appVersion) is up to date") }
                case .available(let r):
                    let isNew = self.available?.tag != r.tag
                    self.state = .available(r)
                    if isNew && !userInitiated { self.onMessage?("PixelFocus \(r.version?.description ?? r.tag) is available · see the menu") }
                }
                completion?(outcome)
            }
        }.resume()
    }

    /// Whether this copy can replace itself (an installed copy in a folder we can write to).
    var canInstallInPlace: Bool {
        LoginItem.isInstalledCopy
            && FileManager.default.isWritableFile(atPath: Bundle.main.bundleURL.deletingLastPathComponent().path)
    }

    /// Downloads, verifies and swaps in `release`. On success calls `relaunch`, which quits the
    /// app (non-zero under the login agent, so launchd starts the new copy; otherwise a helper
    /// opens it). On failure the installed app is left as it was.
    func install(_ release: ReleaseInfo, relaunch: @escaping @MainActor @Sendable () -> Void) {
        guard let asset = release.appZip, let version = release.version else {
            onMessage?("This release has no app download · opening the release page")
            NSWorkspace.shared.open(release.page)
            return
        }
        guard canInstallInPlace else {
            NSWorkspace.shared.open(release.page)
            return
        }
        state = .downloading
        onMessage?("Downloading PixelFocus \(version)…")
        session.downloadTask(with: asset.url) { tmp, response, error in
            // `tmp` is deleted when this handler returns, so move it out synchronously here.
            var zip: URL?
            if let tmp, (response as? HTTPURLResponse)?.statusCode == 200 {
                let dest = FileManager.default.temporaryDirectory.appendingPathComponent("PixelFocus-update-\(UUID().uuidString).zip")
                if (try? FileManager.default.moveItem(at: tmp, to: dest)) != nil { zip = dest }
            }
            let result: Result<URL, UpdateError> = zip.map { z in
                defer { try? FileManager.default.removeItem(at: z) }
                return Self.unpackAndVerify(zip: z, version: version)
            } ?? .failure(.download(error?.localizedDescription ?? "the download failed"))
            DispatchQueue.main.async {
                switch result.flatMap(Self.swapIn) {
                case .success:
                    Log.updates.notice("updated to \(version, privacy: .public), restarting")
                    self.onMessage?("Updated to \(version) · restarting…")
                    // Under the login agent, launchd kills leftover processes of the job when the
                    // app exits, so the app exits non-zero instead and KeepAlive restarts it.
                    if !LoginItem.isRunningUnderAgent { Self.scheduleRelaunch(Bundle.main.bundleURL) }
                    relaunch()
                case .failure(let e):
                    Log.updates.error("update failed: \(e.text, privacy: .public)")
                    self.state = .available(release)
                    self.onMessage?("Update failed: \(e.text)")
                }
            }
        }.resume()
    }

    enum UpdateError: Error {
        case download(String), invalid(String), swap(String)
        var text: String {
            switch self { case .download(let s), .invalid(let s), .swap(let s): return s }
        }
    }

    /// Unzips into a hidden folder beside the installed app and checks what came out.
    nonisolated private static func unpackAndVerify(zip: URL, version: AppVersion) -> Result<URL, UpdateError> {
        let fm = FileManager.default
        let parent = Bundle.main.bundleURL.deletingLastPathComponent()
        let staging = parent.appendingPathComponent(stagingPrefix + UUID().uuidString)
        func fail(_ s: String) -> Result<URL, UpdateError> { try? fm.removeItem(at: staging); return .failure(.invalid(s)) }

        guard run("/usr/bin/ditto", ["-x", "-k", zip.path, staging.path]) == 0 else { return fail("couldn't unpack the download") }
        let app = staging.appendingPathComponent("PixelFocus.app")
        guard let info = Bundle(url: app)?.infoDictionary,
              info["CFBundleIdentifier"] as? String == Bundle.main.bundleIdentifier else { return fail("the download isn't PixelFocus") }
        guard let v = (info["CFBundleShortVersionString"] as? String).flatMap(AppVersion.init), v == version else {
            return fail("the download's version doesn't match the release")
        }
        guard CodeSigning.isValid(app, requirement: nil) else { return fail("the download's code signature is broken") }
        // Developer ID builds only accept updates signed by the same team (see UpdateTrust).
        if let pinned = CodeSigning.updateRequirement, !CodeSigning.isValid(app, requirement: pinned) {
            return fail("the download isn't signed by the PixelFocus developer")
        }
        _ = run("/usr/bin/xattr", ["-dr", "com.apple.quarantine", app.path])
        return .success(app)
    }

    /// Atomically replaces the installed app with the verified one, then removes the staging folder.
    private static func swapIn(_ newApp: URL) -> Result<Void, UpdateError> {
        let staging = newApp.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: staging) }
        do {
            _ = try FileManager.default.replaceItemAt(Bundle.main.bundleURL, withItemAt: newApp)
            return .success(())
        } catch {
            return .failure(.swap(error.localizedDescription))
        }
    }

    /// Opens `app` again once this process has exited.
    private static func scheduleRelaunch(_ app: URL) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "while /bin/kill -0 \"$1\" 2>/dev/null; do /bin/sleep 0.2; done; /usr/bin/open \"$2\"",
                       "sh", String(getpid()), app.path]
        try? p.run()
    }

    @discardableResult
    nonisolated private static func run(_ tool: String, _ args: [String]) -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return -1 }
        p.waitUntilExit()
        return p.terminationStatus
    }
}
