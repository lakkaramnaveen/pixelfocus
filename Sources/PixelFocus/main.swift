import AppKit

// CLI control: `PixelFocus toggle|on|off` signals the running menu-bar instance.
let args = CommandLine.arguments.dropFirst()
if let cmd = args.first {
    switch cmd {
    case "toggle", "on", "off":
        DistributedNotificationCenter.default().postNotificationName(
            Notify.name, object: cmd, userInfo: nil, deliverImmediately: true)
        print("PixelFocus: sent '\(cmd)'")
        exit(0)
    case "-h", "--help", "help":
        print("""
        PixelFocus — black out every pixel except the window you're watching.
        Usage:
          PixelFocus            launch menu-bar app
          PixelFocus toggle     toggle focus mode in running app
          PixelFocus on|off     force focus mode on/off
        Hotkey: Control+Option+Command+B
        """)
        exit(0)
    default:
        break
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
