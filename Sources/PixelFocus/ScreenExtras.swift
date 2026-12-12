import AppKit

extension NSScreen {
    var displayID: CGDirectDisplayID? {
        deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
    }

    /// The laptop's own panel. Only its backlight runs on the battery, so power
    /// estimates consider this screen alone.
    var isBuiltIn: Bool { displayID.map { CGDisplayIsBuiltin($0) != 0 } ?? false }

    static var builtIn: NSScreen? { screens.first { $0.isBuiltIn } }

    /// The display's UUID: the same across reboots, reconnecting and rearranging (unlike its
    /// number or position), so a display switched off stays off.
    var displayUUID: String? {
        guard let id = displayID, let uuid = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue() else { return nil }
        return CFUUIDCreateString(nil, uuid) as String
    }
}
