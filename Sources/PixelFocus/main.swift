import AppKit

// Entry point. The same binary is both the menu-bar app and the `pixelfocus` CLI:
// with a known command it talks to the running app (or launches it) and exits;
// otherwise it starts the app.

let bundleID = "com.pixelfocus.app"
let cliCommands: Set<String> = ["on", "off", "toggle", "pin", "follow", "crop", "settings", "status", "quit", "uninstall"]

func printHelp() {
    print("""
    PixelFocus \(appVersion) — black out every pixel except what you're watching.

    Usage: pixelfocus <command>
      on | off | toggle   turn focus mode on / off
      pin                 pin the current window (stays visible when you click away)
      follow              follow whichever window is focused (default)
      crop                drag to choose exactly which area stays visible
      settings            open Settings
      status              print "on (follow|pin|crop)", "off" or "not running"
      quit                quit the app
      uninstall           remove login item and quit (used by uninstall.sh)

    Default shortcuts: ⌃⌥⌘B toggle · ⌃⌥⌘P pin · ⌃⌥⌘C crop · ⌃⌥⌘Q quit
    Double-click any black area to turn focus mode off.
    """)
}

/// Asks the running app for its state and waits briefly for the reply.
func requestStatus() -> String? {
    let center = DistributedNotificationCenter.default()
    var reply: String?
    let token = center.addObserver(forName: Notify.reply, object: nil, queue: nil) { reply = $0.object as? String }
    defer { center.removeObserver(token) }
    center.postNotificationName(Notify.name, object: "status", userInfo: nil, deliverImmediately: true)
    let deadline = Date().addingTimeInterval(2)
    while reply == nil && Date() < deadline {
        RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.05))
    }
    return reply
}

let args = Array(CommandLine.arguments.dropFirst())
var launchCommand: String?

if let first = args.first {
    if first == "--launch-cmd" {
        launchCommand = args.dropFirst().first
    } else if ["-h", "--help", "help"].contains(first) {
        printHelp(); exit(0)
    } else if ["-v", "--version", "version"].contains(first) {
        print(appVersion); exit(0)
    } else if cliCommands.contains(first) {
        let running = !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .filter { $0.processIdentifier != getpid() }.isEmpty
        if first == "status" {
            guard running else { print("not running"); exit(0) }
            print(requestStatus() ?? "unknown (no reply)")
            exit(0)
        }
        if running {
            DistributedNotificationCenter.default().postNotificationName(
                Notify.name, object: first, userInfo: nil, deliverImmediately: true)
            print("PixelFocus: \(first)")
        } else if first == "off" || first == "quit" {
            print("PixelFocus is not running.")
        } else {
            // Launch *this* bundle (not whichever copy Launch Services prefers) and hand it the command.
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            let target = enclosingAppURL.map { ["-n", $0.path] } ?? ["-b", bundleID]
            p.arguments = target + ["--args", "--launch-cmd", first]
            try? p.run(); p.waitUntilExit()
            if p.terminationStatus != 0 { print("Could not launch PixelFocus.app — is it installed?"); exit(1) }
            print("PixelFocus: launched, \(first)")
        }
        exit(0)
    } else if !first.hasPrefix("-") {
        print("Unknown command '\(first)'.\n"); printHelp(); exit(2)
    }
}

// Single instance: if already running (e.g. started at login), just ask it to show Settings.
if Bundle.main.bundleIdentifier == bundleID,
   NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
       .contains(where: { $0.processIdentifier != getpid() }) {
    DistributedNotificationCenter.default().postNotificationName(
        Notify.name, object: launchCommand ?? "settings", userInfo: nil, deliverImmediately: true)
    exit(0)
}

let app = NSApplication.shared
let delegate = AppDelegate(launchCommand: launchCommand)
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
