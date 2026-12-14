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
        // Another keyboard layout: the default shortcuts follow their letters (see `onLayout`).
        DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String), object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                let c = HotKeyCenter.shared
                guard !c.refs.isEmpty else { return }   // suspended while recording: resumed later
                c.register(c.current)
            }
        }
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
        let letters = KeyboardLayout.current()
        for (action, stored) in keys {
            let key = action.onLayout(stored) { letters[$0] }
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

/// Which key types which letter on the keyboard layout in use.
enum KeyboardLayout {
    /// Uppercased letter → virtual key code, for the keys that type a letter with ⌘ held.
    /// Empty if the layout can't be read (then the US positions are used).
    static func current() -> [String: UInt32] {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let ptr = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return [:] }
        let data = Unmanaged<CFData>.fromOpaque(ptr).takeUnretainedValue() as Data
        var map: [String: UInt32] = [:]
        data.withUnsafeBytes { raw in
            guard let layout = raw.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return }
            for code in UInt16(0)..<128 {
                var dead: UInt32 = 0, length = 0
                var chars = [UniChar](repeating: 0, count: 4)
                // With ⌘ held, as every default has it: "Dvorak – QWERTY ⌘" types QWERTY then.
                let status = UCKeyTranslate(layout, code, UInt16(kUCKeyActionDisplay), UInt32((cmdKey >> 8) & 0xFF), UInt32(LMGetKbdType()),
                                            OptionBits(kUCKeyTranslateNoDeadKeysBit), &dead, chars.count, &length, &chars)
                guard status == noErr, length == 1 else { continue }
                let letter = String(utf16CodeUnits: chars, count: 1).uppercased()
                guard letter.count == 1, letter.first!.isLetter, map[letter] == nil else { continue }
                map[letter] = UInt32(code)   // the first key that types it (not a keypad copy)
            }
        }
        return map
    }
}
