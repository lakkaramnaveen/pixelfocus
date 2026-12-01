import CoreWLAN
import Foundation

/// Wi-Fi radio on/off. CoreWLAN first; `networksetup` as a fallback (it covers setups where
/// CoreWLAN refuses without an authorization prompt). Neither needs root for an admin user,
/// unless "Require administrator authorization to turn Wi-Fi on or off" is enabled.
enum WiFi {
    private static var interface: CWInterface? { CWWiFiClient.shared().interface() }

    /// nil when the Mac has no Wi-Fi hardware.
    static var isOn: Bool? { interface.map { $0.powerOn() } }

    /// Returns an error message, or nil on success.
    @discardableResult
    static func setPower(_ on: Bool) -> String? {
        guard let iface = interface else { return "No Wi-Fi hardware" }
        if iface.powerOn() == on { return nil }
        do {
            try iface.setPower(on)
            return nil
        } catch {
            let name = iface.interfaceName ?? "en0"
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/sbin/networksetup")
            p.arguments = ["-setairportpower", name, on ? "on" : "off"]
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            do { try p.run(); p.waitUntilExit() } catch { return error.localizedDescription }
            return iface.powerOn() == on ? nil : "macOS didn't allow changing Wi-Fi"
        }
    }
}
