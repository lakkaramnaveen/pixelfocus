import AppKit
import PixelFocusCore

/// Builds the menu-bar menu. Rebuilt on every open (`menuNeedsUpdate`), so it always shows
/// the current mode and the user's current shortcuts, with no state to keep in sync.
final class StatusMenu: NSObject, NSMenuDelegate {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    /// No rebuilding while open: it would replace the darkness slider mid-drag. The menu is
    /// rebuilt every time it opens anyway (`menuNeedsUpdate`).
    private var isOpen = false
    private weak var app: AppDelegate?

    init(app: AppDelegate) {
        self.app = app
        super.init()
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        statusItem.button?.setAccessibilityLabel("PixelFocus")
        refresh()
        rebuild(menu)
    }

    func menuNeedsUpdate(_ menu: NSMenu) { rebuild(menu) }
    func menuWillOpen(_ menu: NSMenu) { isOpen = true }
    func menuDidClose(_ menu: NSMenu) { isOpen = false }

    /// Updates the icon and counter. The menu itself is built when it opens (`menuNeedsUpdate`),
    /// so state changes (which come often in video mode) cost no menu rebuild or window query.
    func refresh() {
        guard let app else { return }
        let on = app.focus.isEnabled
        statusItem.button?.image = NSImage(systemSymbolName: on ? "rectangle.inset.filled" : "rectangle.dashed",
                                           accessibilityDescription: on ? "PixelFocus on" : "PixelFocus off")
        statusItem.button?.toolTip = "PixelFocus: \(app.focus.statusDescription)"
        updateCounter()
    }

    /// The energy counter next to the icon. Hidden until savings have been measured, so it never
    /// shows a misleading zero.
    func updateCounter() {
        guard let app, let button = statusItem.button else { return }
        let meter = app.meter
        var text: String?
        if meter.isCalibrated {
            switch Settings.shared.menuBarCounter {
            case .allTime: text = EnergyFormat.format(meter.totals.allTime)
            case .today: text = EnergyFormat.format(meter.totals.today)
            case .now: text = meter.currentSavingsWatts.map { String(format: "%.1f W", $0) }
            case .off: text = nil
            }
        }
        if let text {
            button.title = " " + text
            button.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize - 1, weight: .regular)
            button.imagePosition = .imageLeading
        } else {
            button.title = ""
            button.imagePosition = .imageOnly
        }
    }

    /// "Turn On For ▸ 25 / 50 / 90 min" when off; "Turn Off In ▸ …" while on (shows the time left
    /// when a timed session is running; picking a length sets a new end time).
    private func timerItem(app: AppDelegate, on: Bool) -> NSMenuItem {
        var title = on ? "Turn Off In" : "Turn On For"
        if on, let t = app.focusTimer { title += " · \(t.remainingText(at: Date()))" }
        let parent = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let sub = NSMenu()
        for m in FocusTimer.presetMinutes {
            let i = NSMenuItem(title: DeepFocusSession.format(TimeInterval(m * 60)),
                               action: #selector(AppDelegate.startTimedFocusFromMenu(_:)), keyEquivalent: "")
            i.target = app
            i.tag = m
            sub.addItem(i)
        }
        parent.submenu = sub
        parent.toolTip = "Focus mode turns itself off when the time is up. Also: pixelfocus on 25"
        return parent
    }

    private func rebuild(_ menu: NSMenu) {
        guard let app else { return }
        let s = Settings.shared
        let focus = app.focus
        let on = focus.isEnabled
        menu.removeAllItems()

        menu.addItem(item(on ? "Turn Off Focus Mode" : "Turn On Focus Mode", #selector(AppDelegate.toggle), s.key(.toggle)))
        if !app.deepFocus.isActive { menu.addItem(timerItem(app: app, on: on)) }
        let stats = focus.tracker.liveStats
        let now = Date()
        if !stats.days.isEmpty || on {
            let line = NSMenuItem(title: stats.summary(now: now), action: nil, keyEquivalent: "")
            line.isEnabled = false
            line.toolTip = "Last 7 days: \(FocusStats.format(stats.seconds(lastDays: 7, now: now))). "
                + "A day counts toward the streak with \(FocusStats.format(FocusStats.dailyGoal)) of focus."
            menu.addItem(line)
        }
        menu.addItem(.separator())

        var isPin = false, isCrop = false, isVideo = false, isMulti = false
        switch focus.mode {
        case .pin: isPin = true
        case .crop: isCrop = true
        case .video: isVideo = true
        case .multi: isMulti = true
        case .follow: break
        }

        let follow = item("Follow Focused Window", #selector(AppDelegate.followFocus))
        follow.state = on && focus.mode == .follow ? .on : .off
        menu.addItem(follow)
        let pin = item(isPin ? "Unpin Window" : "Pin Current Window", #selector(AppDelegate.togglePin), s.key(.pin))
        pin.state = on && isPin ? .on : .off
        menu.addItem(pin)
        let crop = item(isCrop ? "Re-crop Area…" : "Crop Visible Area…", #selector(AppDelegate.startCrop), s.key(.crop))
        crop.state = on && isCrop ? .on : .off
        menu.addItem(crop)
        let video = item("Focus on Video", #selector(AppDelegate.focusVideoFromMenu), s.key(.video))
        video.state = on && isVideo ? .on : .off
        video.toolTip = "Light only the playing video player"
        menu.addItem(video)
        let lit = on && focus.focusedWindow().map { focus.mode.targets.contains(.window($0.id)) } == true
        var addTitle = lit ? "Remove Current Window" : "Add Current Window"
        if on, case .multi(let t) = focus.mode { addTitle += " (\(t.count) visible)" }
        let add = item(addTitle, #selector(AppDelegate.addCurrentWindow), s.key(.addWindow))
        add.state = on && isMulti ? .on : .off
        add.toolTip = "Keep several windows or areas lit at once (press again on a lit window to remove it). Or hold ⇧ in Crop to pick several."
        menu.addItem(add)

        menu.addItem(.separator())
        if app.deepFocus.isActive {
            let info = NSMenuItem(title: "Deep Focus · \(app.deepFocus.remainingText ?? "")", action: nil, keyEquivalent: "")
            info.isEnabled = false
            menu.addItem(info)
            menu.addItem(item("End Deep Focus Early…", #selector(AppDelegate.endDeepFocusEarly)))
        } else {
            let df = item("Deep Focus…", #selector(AppDelegate.showDeepFocus), s.key(.deepFocus))
            df.toolTip = "Only chosen apps, no Wi-Fi, for a set time"
            menu.addItem(df)
        }

        addAppRuleItems(to: menu, app: app)
        addPowerItems(to: menu, app: app)

        menu.addItem(.separator())
        let darkness = NSMenuItem()
        darkness.view = DarknessSliderView(value: s.opacity) { [weak app] v in app?.setDarkness(v) }
        menu.addItem(darkness)
        let mb = item("Keep Menu Bar Visible", #selector(AppDelegate.toggleKeepMenuBar))
        mb.state = s.keepMenuBar ? .on : .off
        menu.addItem(mb)
        // More than one display: each can be left as it is (a presentation, a second screen
        // you're watching), with a checkmark for those blacked out.
        let screens = ScreenInfo.current
        if screens.count > 1 {
            let parent = NSMenuItem(title: "Black Out Displays", action: nil, keyEquivalent: "")
            let sub = NSMenu()
            for (i, screen) in screens.enumerated() {
                let d = item(screen.name.isEmpty ? "Display \(i + 1)" : screen.name, #selector(AppDelegate.toggleDisplay(_:)))
                d.tag = i + 1
                d.state = screen.isCovered(builtInOnly: s.builtInOnly, uncovered: s.uncoveredDisplays) ? .on : .off
                d.toolTip = screen.isBuiltIn ? "This Mac's display" : "\(Int(screen.frame.width))×\(Int(screen.frame.height))"
                sub.addItem(d)
            }
            parent.submenu = sub
            menu.addItem(parent)
        }
        let login = item("Open at Login", #selector(AppDelegate.toggleLogin))
        login.state = LoginItem.isEnabled ? .on : .off
        menu.addItem(login)

        menu.addItem(.separator())
        let settings = item("Settings…", #selector(AppDelegate.showSettings))
        settings.keyEquivalent = ","
        menu.addItem(settings)
        menu.addItem(item("Welcome Guide", #selector(AppDelegate.showOnboarding)))
        switch app.updater.state {
        case .available(let r):
            menu.addItem(item("Update to \(r.version?.description ?? r.tag)…", #selector(AppDelegate.checkForUpdates)))
        case .checking:
            let i = NSMenuItem(title: "Checking for Updates…", action: nil, keyEquivalent: ""); i.isEnabled = false
            menu.addItem(i)
        case .downloading:
            let i = NSMenuItem(title: "Downloading Update…", action: nil, keyEquivalent: ""); i.isEnabled = false
            menu.addItem(i)
        case .idle:
            menu.addItem(item("Check for Updates…", #selector(AppDelegate.checkForUpdates)))
        }
        menu.addItem(.separator())
        menu.addItem(item("Quit PixelFocus", #selector(AppDelegate.quit), s.key(.quit)))
    }

    /// "For Google Chrome ▸" — customize the app in front (opening our menu doesn't change it).
    private func addAppRuleItems(to menu: NSMenu, app: AppDelegate) {
        guard let front = FrontApp.current, front.processIdentifier != getpid(),
              let id = front.bundleIdentifier else { return }
        let name = front.localizedName ?? id
        let rule = AppRules.rule(for: id, in: Settings.shared.appRules)
        let sub = NSMenu()

        let standard = item("Default (whole window)", #selector(AppDelegate.setAppBehavior(_:)))
        standard.representedObject = [id, name, ""]
        standard.state = rule == nil ? .on : .off
        sub.addItem(standard)
        for b in AppBehavior.allCases {
            let i = item(b.title, #selector(AppDelegate.setAppBehavior(_:)))
            i.representedObject = [id, name, b.rawValue]
            i.state = rule?.behavior == b ? .on : .off
            if b == .videoPlayer && !VideoLocator.isTrusted { i.toolTip = "Needs Accessibility access (Settings → Video)" }
            sub.addItem(i)
        }
        sub.addItem(.separator())
        let header = NSMenuItem(title: "Darkness for \(name)", action: nil, keyEquivalent: "")
        header.isEnabled = false
        sub.addItem(header)
        let levels = [("Default", "")] + [1.0, 0.9, 0.8, 0.7, 0.6, 0.5].map { ("\(Int($0 * 100))%", "\($0)") }
        for (title, value) in levels {
            let i = item(title, #selector(AppDelegate.setAppDarkness(_:)))
            i.representedObject = [id, name, value]
            let current = rule?.darkness.map { "\($0)" } ?? ""
            i.state = current == value ? .on : .off
            i.indentationLevel = 1
            sub.addItem(i)
        }

        let parent = NSMenuItem(title: "For \(name)", action: nil, keyEquivalent: "")
        parent.image = front.icon.map { icon in
            NSImage(size: NSSize(width: 16, height: 16), flipped: false) { r in icon.draw(in: r); return true }
        }
        parent.submenu = sub
        menu.addItem(.separator())
        menu.addItem(parent)
    }

    /// Live battery draw and measured savings (hidden on Macs without a battery).
    private func addPowerItems(to menu: NSMenu, app: AppDelegate) {
        guard let r = PowerMeter.read() else { return }
        let meter = app.meter
        menu.addItem(.separator())
        func info(_ t: String) {
            let i = NSMenuItem(title: t, action: nil, keyEquivalent: "")
            i.isEnabled = false
            menu.addItem(i)
        }
        if r.onBattery {
            info(String(format: "Battery draw: %.1f W", r.watts))
            if let saved = meter.currentSavingsWatts {
                var line = String(format: "Saving ≈ %.1f W", saved)
                if let m = SavingsModel.extraMinutes(remainingWh: r.remainingWh, drawWatts: r.watts, savedWatts: saved) {
                    line += String(format: " · +%.0f min battery", m)
                }
                info(line)
            }
        } else {
            info("On power adapter")
        }
        if meter.isCalibrated {
            let t = meter.totals
            let saved = NSMenuItem(title: "Energy Saved: \(EnergyFormat.format(t.allTime))", action: nil, keyEquivalent: "")
            let sub = NSMenu()
            func row(_ label: String, _ wh: Double) {
                let i = NSMenuItem(title: "\(label)\t\(EnergyFormat.format(wh))", action: nil, keyEquivalent: "")
                i.isEnabled = false
                sub.addItem(i)
            }
            row("This hour", t.thisHour)
            row("Today", t.today)
            row("Last 7 days", t.week)
            row("Last 30 days", t.month)
            row("This year", t.year)
            row("All time", t.allTime)
            if let c = EnergyFormat.charges(t.allTime, fullChargeWh: r.fullChargeWh) {
                let i = NSMenuItem(title: "\(c) of this Mac's battery", action: nil, keyEquivalent: "")
                i.isEnabled = false
                sub.addItem(.separator())
                sub.addItem(i)
            }
            sub.addItem(.separator())
            let header = NSMenuItem(title: "Show in Menu Bar", action: nil, keyEquivalent: "")
            header.isEnabled = false
            sub.addItem(header)
            for c in MenuBarCounter.allCases {
                let i = item(c.title, #selector(AppDelegate.setMenuBarCounter(_:)))
                i.representedObject = c.rawValue
                i.state = Settings.shared.menuBarCounter == c ? .on : .off
                i.indentationLevel = 1
                sub.addItem(i)
            }
            saved.submenu = sub
            menu.addItem(saved)
        } else {
            info("Measure once to start counting energy saved")
        }
        let measure = item(meter.model.wattsPerFullCoverage == nil ? "Measure Power Savings…" : "Re-measure Power Savings…",
                           #selector(AppDelegate.measurePower))
        measure.isEnabled = r.onBattery && !meter.isMeasuring
        if !r.onBattery { measure.toolTip = "Unplug the charger to measure" }
        menu.addItem(measure)
    }

    /// Menu item that shows `key` as its shortcut (display only; the real shortcut is global).
    private func item(_ title: String, _ action: Selector, _ key: HotKey? = nil) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: "")
        i.target = app
        if let key, key.key.count == 1 {
            i.keyEquivalent = key.key.lowercased()
            var m: NSEvent.ModifierFlags = []
            if key.modifiers & CarbonMods.cmd != 0 { m.insert(.command) }
            if key.modifiers & CarbonMods.option != 0 { m.insert(.option) }
            if key.modifiers & CarbonMods.control != 0 { m.insert(.control) }
            if key.modifiers & CarbonMods.shift != 0 { m.insert(.shift) }
            i.keyEquivalentModifierMask = m
        }
        return i
    }
}

/// Control Center–style darkness slider for the menu: drag to dim the black areas live.
final class DarknessSliderView: NSView {
    private let slider: NSSlider
    private let onChange: (Double) -> Void

    init(value: Double, onChange: @escaping (Double) -> Void) {
        self.onChange = onChange
        slider = NSSlider(value: value, minValue: 0.5, maxValue: 1.0, target: nil, action: nil)
        super.init(frame: NSRect(x: 0, y: 0, width: 260, height: 52))

        let title = NSTextField(labelWithString: "Darkness")
        title.font = .menuFont(ofSize: 0).bold
        title.textColor = .labelColor
        let low = NSImageView(image: NSImage(systemSymbolName: "circle.lefthalf.filled", accessibilityDescription: "Lighter") ?? NSImage())
        let high = NSImageView(image: NSImage(systemSymbolName: "circle.fill", accessibilityDescription: "Darker") ?? NSImage())
        [low, high].forEach { $0.contentTintColor = .secondaryLabelColor; $0.symbolConfiguration = .init(pointSize: 11, weight: .regular) }

        slider.isContinuous = true
        slider.target = self
        slider.action = #selector(changed)
        slider.controlSize = .regular
        slider.setAccessibilityLabel("Darkness")

        for v in [title, low, slider, high] { v.translatesAutoresizingMaskIntoConstraints = false; addSubview(v) }
        NSLayoutConstraint.activate([
            title.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            title.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            low.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            low.centerYAnchor.constraint(equalTo: slider.centerYAnchor),
            slider.leadingAnchor.constraint(equalTo: low.trailingAnchor, constant: 6),
            slider.trailingAnchor.constraint(equalTo: high.leadingAnchor, constant: -6),
            slider.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 4),
            high.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            high.centerYAnchor.constraint(equalTo: slider.centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { nil }

    @objc private func changed() {
        // Snap to 5% steps like the Settings slider.
        onChange((slider.doubleValue * 20).rounded() / 20)
    }
}

private extension NSFont {
    var bold: NSFont { NSFontManager.shared.convert(self, toHaveTrait: .boldFontMask) }
}
