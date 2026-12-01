import Carbon.HIToolbox
import PixelFocusCore

/// System-wide shortcuts via Carbon (works without Accessibility permission).
final class HotKeyCenter {
    static let shared = HotKeyCenter()
    var handler: ((HotKeyAction) -> Void)?
    private var refs: [EventHotKeyRef] = []
    private var installed = false
    private var current: [HotKeyAction: HotKey] = [:]

    private func installHandler() {
        guard !installed else { return }
        installed = true
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var hk = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &hk)
            if let action = HotKeyAction.from(id: hk.id) {
                DispatchQueue.main.async { HotKeyCenter.shared.handler?(action) }
            }
            return noErr
        }, 1, &spec, nil, nil)
    }

    /// Registers shortcuts; returns the actions whose shortcut couldn't be registered (taken by another app).
    @discardableResult
    func register(_ keys: [HotKeyAction: HotKey]) -> [HotKeyAction] {
        installHandler()
        unregisterAll()
        current = keys
        var failed: [HotKeyAction] = []
        for (action, key) in keys {
            var ref: EventHotKeyRef?
            let id = EventHotKeyID(signature: OSType(0x50584C46), id: action.id) // 'PXLF'
            let status = RegisterEventHotKey(key.keyCode, key.modifiers, id, GetApplicationEventTarget(), 0, &ref)
            if status == noErr, let ref { refs.append(ref) } else { failed.append(action) }
        }
        return failed
    }

    func unregisterAll() {
        refs.forEach { UnregisterEventHotKey($0) }
        refs.removeAll()
    }

    /// Temporarily disable shortcuts (while recording a new one).
    func suspend() { unregisterAll() }
    func resume() { register(current) }
}
