import AppKit
import Carbon.HIToolbox

enum Notify {
    static let name = Notification.Name("com.pixelfocus.command")
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    static weak var shared: AppDelegate?

    private var statusItem: NSStatusItem!
    private var overlays: [OverlayWindow] = []
    private var timer: Timer?
    private var hotKeyRef: EventHotKeyRef?

    private(set) var enabled = false
    private var pinnedID: CGWindowID?
    private var lastHole: NSRect?
    private var opacity: CGFloat = UserDefaults.standard.object(forKey: "opacity") as? CGFloat ?? 1.0

    private var toggleItem: NSMenuItem!
    private var pinItem: NSMenuItem!
    private var opacityItems: [NSMenuItem] = []

    func applicationDidFinishLaunching(_ note: Notification) {
        AppDelegate.shared = self
        setupStatusItem()
        registerHotKey()

        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(remoteCommand(_:)), name: Notify.name, object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(screensChanged),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(refreshNow),
            name: NSWorkspace.didActivateApplicationNotification, object: nil)
    }

    // MARK: Menu

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        updateIcon()

        let menu = NSMenu()
        toggleItem = NSMenuItem(title: "Enable Focus Mode", action: #selector(toggle), keyEquivalent: "b")
        toggleItem.keyEquivalentModifierMask = [.control, .option, .command]
        menu.addItem(toggleItem)

        pinItem = NSMenuItem(title: "Pin Current Window", action: #selector(togglePin), keyEquivalent: "")
        menu.addItem(pinItem)
        menu.addItem(.separator())

        let header = NSMenuItem(title: "Blackout Strength", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        for (label, value) in [("100% (max battery)", 1.0), ("90%", 0.9), ("75%", 0.75)] {
            let item = NSMenuItem(title: label, action: #selector(setOpacity(_:)), keyEquivalent: "")
            item.representedObject = value
            item.state = abs(opacity - value) < 0.01 ? .on : .off
            opacityItems.append(item)
            menu.addItem(item)
        }
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit PixelFocus", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        for item in menu.items where item.action != nil && item.target == nil
            && item.action != #selector(NSApplication.terminate(_:)) {
            item.target = self
        }
        statusItem.menu = menu
    }

    private func updateIcon() {
        let name = enabled ? "rectangle.inset.filled" : "rectangle.dashed"
        statusItem.button?.image = NSImage(systemSymbolName: name, accessibilityDescription: "PixelFocus")
        toggleItem?.title = enabled ? "Disable Focus Mode" : "Enable Focus Mode"
        pinItem?.title = pinnedID == nil ? "Pin Current Window" : "Unpin Window (follow focus)"
    }

    // MARK: Hotkey (Carbon — no Accessibility permission required)

    private func registerHotKey() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
            DispatchQueue.main.async { AppDelegate.shared?.toggle() }
            return noErr
        }, 1, &spec, nil, nil)
        let id = EventHotKeyID(signature: OSType(0x50584C46), id: 1) // 'PXLF'
        RegisterEventHotKey(UInt32(kVK_ANSI_B), UInt32(cmdKey | optionKey | controlKey),
                            id, GetApplicationEventTarget(), 0, &hotKeyRef)
    }

    // MARK: Actions

    @objc func toggle() { setEnabled(!enabled) }

    @objc private func remoteCommand(_ note: Notification) {
        switch note.object as? String {
        case "on": setEnabled(true)
        case "off": setEnabled(false)
        default: toggle()
        }
    }

    @objc private func togglePin() {
        if pinnedID != nil {
            pinnedID = nil
        } else {
            pinnedID = WindowTracker.focusedWindow()?.id
            if !enabled { setEnabled(true) }
        }
        updateIcon()
        refreshNow()
    }

    @objc private func setOpacity(_ sender: NSMenuItem) {
        guard let v = sender.representedObject as? Double else { return }
        opacity = v
        UserDefaults.standard.set(v, forKey: "opacity")
        opacityItems.forEach { $0.state = ($0 === sender) ? .on : .off }
        refreshNow()
    }

    func setEnabled(_ on: Bool) {
        guard on != enabled else { return }
        enabled = on
        if on {
            buildOverlays()
            lastHole = nil
            refreshNow()
            overlays.forEach { $0.orderFrontRegardless() }
            // ~8 Hz keeps the hole glued to a moving window while staying cheap on CPU.
            let t = Timer(timeInterval: 0.12, repeats: true) { [weak self] _ in self?.refresh() }
            t.tolerance = 0.05
            RunLoop.main.add(t, forMode: .common)
            timer = t
        } else {
            timer?.invalidate(); timer = nil
            overlays.forEach { $0.orderOut(nil) }
            overlays.removeAll()
            pinnedID = nil
        }
        updateIcon()
    }

    // MARK: Overlay management

    private func buildOverlays() {
        overlays.forEach { $0.orderOut(nil) }
        overlays = NSScreen.screens.map { OverlayWindow(screen: $0) }
    }

    @objc private func screensChanged() {
        guard enabled else { return }
        buildOverlays()
        lastHole = nil
        refreshNow()
        overlays.forEach { $0.orderFrontRegardless() }
    }

    @objc private func refreshNow() { lastHole = .infinite; refresh() }

    private func refresh() {
        guard enabled else { return }
        var target: TrackedWindow?
        if let pid = pinnedID {
            target = WindowTracker.window(id: pid)
        }
        if target == nil {
            target = WindowTracker.focusedWindow()
        }
        // If nothing resolvable (e.g. our own menu is open), keep the previous hole.
        let hole = target?.frame ?? (lastHole == .infinite ? nil : lastHole)
        if hole == lastHole { return }
        lastHole = hole
        overlays.forEach { $0.update(hole: hole, opacity: opacity) }
    }
}
