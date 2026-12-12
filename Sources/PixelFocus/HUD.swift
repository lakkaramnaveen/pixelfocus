import AppKit

/// Small transient message near the bottom of the main screen (never takes focus or clicks).
final class HUD {
    static let shared = HUD()
    private var panel: NSPanel?
    private var hideWork: DispatchWorkItem?

    func show(_ text: String, duration: TimeInterval = 2.2) {
        // Spoken with VoiceOver: the panel itself is never focused, so it wouldn't be read.
        if NSWorkspace.shared.isVoiceOverEnabled {
            NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                                 userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
        }
        guard let screen = NSScreen.main else { return }
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 15, weight: .medium)
        label.textColor = .white
        label.alignment = .center
        label.sizeToFit()
        let size = NSSize(width: label.frame.width + 40, height: label.frame.height + 22)
        let frame = NSRect(x: screen.frame.midX - size.width / 2, y: screen.frame.minY + 120,
                           width: size.width, height: size.height)

        let p = panel ?? {
            let p = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
            p.isOpaque = false
            p.backgroundColor = .clear
            p.level = Levels.hud
            p.ignoresMouseEvents = true
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            p.hasShadow = true
            p.isReleasedWhenClosed = false
            return p
        }()
        panel = p
        let bg = NSView(frame: NSRect(origin: .zero, size: size))
        bg.wantsLayer = true
        bg.layer?.backgroundColor = NSColor(white: 0.12, alpha: 0.92).cgColor
        bg.layer?.cornerRadius = size.height / 2
        label.frame.origin = NSPoint(x: 20, y: 11)
        bg.addSubview(label)
        p.contentView = bg
        p.setFrame(frame, display: true)
        p.alphaValue = 1
        p.orderFrontRegardless()

        hideWork?.cancel()
        let work = DispatchWorkItem { [weak p] in
            MainActor.assumeIsolated {
                guard let p else { return }
                NSAnimationContext.runAnimationGroup({ $0.duration = 0.35; p.animator().alphaValue = 0 },
                                                     completionHandler: { [weak p] in MainActor.assumeIsolated { p?.orderOut(nil) } })
            }
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
    }
}
