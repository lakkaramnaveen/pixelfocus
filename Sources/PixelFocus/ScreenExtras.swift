import AppKit

extension NSScreen {
    var displayID: CGDirectDisplayID? {
        deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
    }

    /// The laptop's own panel. Only its backlight runs on the battery, so power
    /// estimates consider this screen alone.
    var isBuiltIn: Bool { displayID.map { CGDisplayIsBuiltin($0) != 0 } ?? false }

    static var builtIn: NSScreen? { screens.first { $0.isBuiltIn } }
}
