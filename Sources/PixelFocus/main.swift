import AppKit
import PixelFocusCore

// Entry point. The same binary is both the menu-bar app and the `pixelfocus` CLI:
// with a known command it talks to the running app (or launches it) and exits;
// otherwise it starts the app.

let bundleID = "com.pixelfocus.app"

func printHelp() {
    print("""
    PixelFocus \(appVersion) — black out every pixel except what you're watching.

    Usage: pixelfocus <command>
      on | off | toggle   turn focus mode on / off
      pin                 pin the current window (stays visible when you click away)
      follow              follow whichever window is focused (default)
      crop                drag to choose exactly which area stays visible
      video               light only the video player (needs Accessibility access)
      deep-focus [minutes|end]
                          restricted session: only the front app works, Wi-Fi off
                          (no minutes = open the Deep Focus window)
      darkness <50-100>   set blackout strength in percent
      auto-video <off|battery|always>
                          black out automatically while a video plays
      measure             measure how many watts focus mode saves (~32 s, on battery)
      status              print "on (follow|pin|crop|video)", "off" or "not running"
      settings            open Settings
      quit                quit the app

    The same commands work as links, e.g. from the Shortcuts app ("Open URLs"):
      pixelfocus://on   pixelfocus://video   pixelfocus://darkness?value=80

    Default shortcuts: ⌃⌥⌘B toggle · ⌃⌥⌘P pin · ⌃⌥⌘C crop · ⌃⌥⌘V video · ⌃⌥⌘D deep focus · ⌃⌥⌘Q quit
    Double-click any black area to turn focus mode off.
    """)
}

/// Asks the running app for its state and waits briefly for the reply.
func requestStatus() -> String? {
    let center = DistributedNotificationCenter.default()
    var reply: String?
    let token = center.addObserver(forName: Notify.reply, object: nil, queue: nil) { reply = $0.object as? String }
    defer { center.removeObserver(token) }
    center.postNotificationName(Notify.name, object: Command.status.wireValue, userInfo: nil, deliverImmediately: true)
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

let args = Array(CommandLine.arguments.dropFirst())
var launchCommand: Command?

if let first = args.first {
    if first == "--launch-cmd" {
        launchCommand = Command(arguments: Array(args.dropFirst()))
    } else if ["-h", "--help", "help"].contains(first) {
        printHelp(); exit(0)
    } else if ["-v", "--version", "version"].contains(first) {
        print(appVersion); exit(0)
    } else if !first.hasPrefix("-") {
        // CLI mode.
        guard let cmd = Command(arguments: args) else {
            print("Unknown or invalid command: \(args.joined(separator: " "))\n")
            printHelp(); exit(2)
        }
        let running = isAppRunning()
        switch cmd {
        case .status:
            print(running ? (requestStatus() ?? "unknown (no reply)") : "not running")
        case .off where !running, .quit where !running, .uninstall where !running:
            print("PixelFocus is not running.")   // nothing to stop; don't launch just to quit
        default:
            if running {
                DistributedNotificationCenter.default().postNotificationName(
                    Notify.name, object: cmd.wireValue, userInfo: nil, deliverImmediately: true)
                print("PixelFocus: \(cmd.wireValue)")
            } else {
                // Launch *this* bundle (not whichever copy Launch Services prefers) with the command.
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
                let target = enclosingAppURL.map { ["-n", $0.path] } ?? ["-b", bundleID]
                p.arguments = target + ["--args", "--launch-cmd", cmd.wireValue]
                try? p.run(); p.waitUntilExit()
                guard p.terminationStatus == 0 else { print("Could not launch PixelFocus.app — is it installed?"); exit(1) }
                print("PixelFocus: launched, \(cmd.wireValue)")
            }
        }
        exit(0)
    }
    // Other "-" flags (e.g. -NSDocumentRevisionsDebugMode from Xcode) fall through to the app.
}

// Single instance: if already running (e.g. started at login), forward and exit.
if Bundle.main.bundleIdentifier == bundleID, isAppRunning() {
    DistributedNotificationCenter.default().postNotificationName(
        Notify.name, object: (launchCommand ?? .settings).wireValue, userInfo: nil, deliverImmediately: true)
    exit(0)
}

let app = NSApplication.shared
let delegate = AppDelegate(launchCommand: launchCommand)
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
