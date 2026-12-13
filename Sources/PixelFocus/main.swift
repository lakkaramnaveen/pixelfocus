import AppKit
import PixelFocusCore

// Entry point. The same binary is both the menu-bar app and the `pixelfocus` CLI:
// with a known command it talks to the running app (or launches it) and exits;
// otherwise it starts the app.

let bundleID = "com.pixelfocus.app"

func printHelp() {
    print(helpText)
}

let helpText: String = {
    """
    PixelFocus \(appVersion) — black out every pixel except what you're watching.

    Usage: pixelfocus <command>
      on | off | toggle   turn focus mode on / off
      on <minutes>        turn on, and off again after that long (e.g. on 25, on 1h)
      pin                 pin the current window (stays visible when you click away)
      follow              follow whichever window is focused (default)
      crop                drag to choose exactly which area stays visible
      video               light only the video player (needs Accessibility access)
      update [install]    check for a new version; "install" installs it without asking
      add                 add the focused window to the visible areas, or remove it if lit
      app <bundle-id> <window|video|off|remove> [darkness]
                          per-app rule, e.g. app com.apple.Terminal window 80
      login <on|off>      open at login (restarts PixelFocus if it ever crashes)
      deep-focus [minutes|end]
                          restricted session: only the front app works, Wi-Fi off
                          (no minutes = open the Deep Focus window; end asks to confirm)
      displays            list the displays, numbered, and whether each is blacked out
      display <n> <on|off>
                          black out display n, or leave it as is (e.g. display 2 off)
      darkness <50-100>   set blackout strength in percent
      auto-video <off|battery|always>
                          black out automatically while a video plays
      measure             measure how many watts focus mode saves (~32 s, on battery)
      savings             energy saved: now, today, last 7 days, this year, all time
      stats               focus time: today, streak, last 7 and 30 days
      doctor              check setup: signing, Accessibility, login, shortcuts, updates
      log [minutes]       what PixelFocus logged lately (default 60 min; never screen contents)
      status              print "on (follow|pin|crop|video)", "off" or "not running"
      settings            open Settings
      quit                quit the app

    The same commands work as links, e.g. from the Shortcuts app ("Open URLs"):
      pixelfocus://on   pixelfocus://video   pixelfocus://darkness?value=80

    Default shortcuts: ⌃⌥⌘B toggle · ⌃⌥⌘P pin · ⌃⌥⌘C crop · ⌃⌥⌘V video · ⌃⌥⌘A add/remove window · ⌃⌥⌘D deep focus · ⌃⌥⌘Q quit
    Double-click any black area to turn focus mode off.
    """
}()

/// Asks the running app for its state and waits briefly for the reply.
/// Sends a query (`status`, `doctor`) to the running app and waits up to 2 s for its answer.
func request(_ command: Command = .status) -> String? {
    let center = DistributedNotificationCenter.default()
    // Set by the observer, which runs on this (the main) thread while the run loop below spins.
    nonisolated(unsafe) var reply: String?
    // A name of its own, so no other app can listen in on the answer (see CommandChannel).
    let name = CommandChannel.newReplyName()
    let observer = center.addObserver(forName: name, object: nil, queue: nil) { reply = $0.object as? String }
    defer { center.removeObserver(observer) }
    CommandChannel.send(command, reply: name)
    let deadline = Date().addingTimeInterval(2)
    while reply == nil && Date() < deadline {
        RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.05))
    }
    return reply
}

func isAppRunning() -> Bool {
    NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
        .contains { $0.processIdentifier != getpid() }
}

/// Launches *this* bundle (not whichever copy Launch Services prefers) with the command.
func launch(_ cmd: Command) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    let target = enclosingAppURL.map { ["-n", $0.path] } ?? ["-b", bundleID]
    p.arguments = target + ["--args", "--launch-cmd", cmd.wireValue]
    try? p.run(); p.waitUntilExit()
    guard p.terminationStatus == 0 else { print("Could not launch PixelFocus.app — is it installed?"); exit(1) }
}

let args = Array(CommandLine.arguments.dropFirst())
var launchCommand: Command?

if let first = args.first {
    if first == "--launch-cmd" {
        launchCommand = Command(arguments: Array(args.dropFirst()))
    } else if ["-h", "--help", "help"].contains(first) {
        printHelp(); exit(0)
    } else if ["-v", "--version", "version"].contains(first) {
        print(appVersion); exit(0)
    } else if first == "log" {
        // Its own log only (see Log.swift), for a bug report. Not a `Command`: links can't ask.
        let minutes = args.count > 1 ? Int(args[1]) : 60
        guard let minutes, (1...10_080).contains(minutes), args.count <= 2 else {
            print("Usage: pixelfocus log [minutes]   (1 to 10080, default 60)"); exit(2)
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/log")
        p.arguments = ["show", "--last", "\(minutes)m", "--style", "compact", "--info",
                       "--predicate", "subsystem == \"\(Log.subsystem)\""]
        do { try p.run(); p.waitUntilExit() } catch { print("Couldn't run /usr/bin/log: \(error.localizedDescription)"); exit(1) }
        exit(p.terminationStatus)
    } else if !first.hasPrefix("-") {
        // CLI mode.
        guard let cmd = Command(arguments: args) else {
            if let word = args.first?.lowercased(), let lines = Command.usage(of: word, in: helpText) {
                print("Not a valid use of \(word): \(args.joined(separator: " "))\n\nUsage: pixelfocus <command>\n\(lines)")
            } else {
                print("Unknown or invalid command: \(args.joined(separator: " "))\n")
                printHelp()
            }
            exit(2)
        }
        let running = isAppRunning()
        switch cmd {
        case .status:
            print(running ? (request() ?? "unknown (no reply)") : "not running")
        case .savings:
            if running, let report = request(.savings) { print(report) }
            else {
                // Not running: the saved totals are still in the preferences.
                var model = UserDefaults.standard.data(forKey: "savingsModel")
                    .flatMap { try? JSONDecoder().decode(SavingsModel.self, from: $0) } ?? SavingsModel()
                model.convertLegacyKeys()
                print(model.reportLines(now: Date(), currentWatts: nil, fullChargeWh: PowerMeter.read()?.fullChargeWh)
                    .joined(separator: "\n"))
            }
        case .stats:
            if running, let report = request(.stats) { print(report) }
            else {
                // Not running: the stats are in the preferences.
                var stats = UserDefaults.standard.data(forKey: "focusStats")
                    .flatMap { try? JSONDecoder().decode(FocusStats.self, from: $0) } ?? FocusStats()
                stats.convertLegacyKeys()
                print(stats.reportLines(now: Date()).joined(separator: "\n"))
            }
        case .displays:
            if running, let list = request(.displays) { print(list) }
            else {
                // Not running: what it would do, from the preferences.
                let d = UserDefaults.standard
                print(ScreenInfo.listing(MainActor.assumeIsolated { ScreenInfo.current }, builtInOnly: d.bool(forKey: "builtInOnly"),
                                         uncovered: Set(d.array(forKey: "uncoveredDisplays") as? [String] ?? []))
                    .joined(separator: "\n"))
            }
        case .display(let index, let on):
            // Checked here, so a wrong number is said where it was typed (the app would only
            // show it on screen), and the display is named.
            let screens = MainActor.assumeIsolated { ScreenInfo.current }
            guard screens.indices.contains(index - 1) else {
                print("No display \(index): there \(screens.count == 1 ? "is 1" : "are \(screens.count)"). Their numbers: pixelfocus displays")
                exit(1)
            }
            let name = screens[index - 1].name.isEmpty ? "display \(index)" : screens[index - 1].name
            if running { CommandChannel.send(cmd) } else { launch(cmd) }
            print("PixelFocus: \(name) \(on ? "blacked out" : "left as is")\(running ? "" : " (launched)")")
        case .doctor:
            if running, let report = request(.doctor) { print(report) }
            else { print(DoctorReport.basic(running: false).lines().joined(separator: "\n")) }
        case .uninstall where !running:
            LoginItem.set(false)                  // never leave a login agent pointing at a deleted app
            print("PixelFocus: login item removed")
        case .login(let on) where !running:
            if let err = LoginItem.set(on) { print("Open at Login: \(err)"); exit(1) }
            print("PixelFocus: open at login \(on ? "on" : "off")\(LoginItem.needsApproval ? " (approve it in System Settings → General → Login Items)" : "")")
        case .off where !running, .quit where !running:
            print("PixelFocus is not running.")   // nothing to stop; don't launch just to quit
        default:
            if running {
                // Without a token (a copy from before tokens, still running mid-update) it's sent
                // as is: such a copy accepts it, a current one ignores it.
                CommandChannel.send(cmd)
                print("PixelFocus: \(cmd.wireValue)")
            } else {
                launch(cmd)
                print("PixelFocus: launched, \(cmd.wireValue)")
            }
        }
        exit(0)
    }
    // Other "-" flags (e.g. -NSDocumentRevisionsDebugMode from Xcode) fall through to the app.
}

// Started by the launch agent while another instance is still around: either that instance is
// handing over to us (it exits right after `launchctl kickstart`), or it was already running
// when the agent was registered (RunAtLoad). Give it a moment, then stay out of its way.
if LoginItem.isRunningUnderAgent {
    let deadline = Date().addingTimeInterval(2)
    // Run the loop while waiting: NSWorkspace's running-app list only updates on the main run loop.
    while isAppRunning() && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
    if isAppRunning() { exit(0) }   // exit 0: launchd won't restart us
}

// Single instance: if already running (e.g. started at login), forward and exit.
if Bundle.main.bundleIdentifier == bundleID, isAppRunning() {
    CommandChannel.send(launchCommand ?? .settings)
    exit(0)
}

// Crash protection: with Open at Login on, run under the launch agent so launchd restarts
// PixelFocus if it ever crashes. (Launch commands from the CLI run directly, unprotected.)
if Bundle.main.bundleIdentifier == bundleID, launchCommand == nil,
   LoginItem.handOverToAgent() {
    exit(0)
}

// Top-level code runs on the main thread.
MainActor.assumeIsolated {
    let app = NSApplication.shared
    FrontApp.start()   // before any other observer of app activations
    let delegate = AppDelegate(launchCommand: launchCommand)
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}
