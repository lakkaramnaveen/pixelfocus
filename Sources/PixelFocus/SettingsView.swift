import Combine
import SwiftUI
import AppKit
import PixelFocusCore

// MARK: - Shortcut recorder

struct HotKeyRecorder: View {
    let action: HotKeyAction
    @ObservedObject var settings = Settings.shared
    @State private var recording = false
    @State private var monitor: Any?
    @State private var error: String?

    var body: some View {
        HStack {
            Text(action.title)
            Spacer()
            if let error { Text(error).font(.caption).foregroundStyle(.red) }
            Button(recording ? "Press shortcut…" : settings.key(action).display) {
                recording ? stop() : start()
            }
            .frame(minWidth: 120)
            .help("Click, then press a key combination with ⌘, ⌃ or ⌥. Esc cancels.")
        }
        .onDisappear { stop() }
    }

    private func start() {
        error = nil
        recording = true
        HotKeyCenter.shared.suspend()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            if e.keyCode == 53 && e.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty {
                stop(); return nil
            }
            let key = HotKey(keyCode: UInt32(e.keyCode), modifiers: carbonMods(e.modifierFlags), key: keyLabel(e))
            if !key.isValid {
                error = "Include ⌘, ⌃ or ⌥"
                NSSound.beep()
                return nil
            }
            if let clash = settings.hotKeys.first(where: { $0.key != action && $0.value.triggersSame(as: key) }) {
                error = "Used by “\(clash.key.title)”"
                NSSound.beep()
                return nil
            }
            settings.hotKeys[action] = key
            stop()
            return nil
        }
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if recording { recording = false; HotKeyCenter.shared.resume() }
    }
}

func carbonMods(_ f: NSEvent.ModifierFlags) -> UInt32 {
    var m: UInt32 = 0
    if f.contains(.command) { m |= CarbonMods.cmd }
    if f.contains(.option) { m |= CarbonMods.option }
    if f.contains(.control) { m |= CarbonMods.control }
    if f.contains(.shift) { m |= CarbonMods.shift }
    return m
}

func keyLabel(_ e: NSEvent) -> String {
    let special: [UInt16: String] = [
        49: "Space", 36: "↩", 48: "⇥", 51: "⌫", 53: "⎋", 123: "←", 124: "→", 125: "↓", 126: "↑",
        122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8",
        101: "F9", 109: "F10", 103: "F11", 111: "F12",
    ]
    if let s = special[e.keyCode] { return s }
    return (e.charactersIgnoringModifiers ?? "?").uppercased()
}

// MARK: - Settings

struct SettingsView: View {
    @ObservedObject var settings = Settings.shared
    @ObservedObject var meter: PowerMeter
    var measure: () -> Void
    /// Mirrors SMAppService status; re-read on appear since it can change in System Settings.
    @State private var loginStatus = LoginItem.isEnabled
    @State private var loginError: String?

    private var loginBinding: Binding<Bool> {
        Binding(get: { loginStatus }, set: { on in
            loginError = LoginItem.set(on)
            loginStatus = LoginItem.isEnabled
        })
    }

    var body: some View {
        Form {
            Section("General") {
                Toggle("Open PixelFocus at login", isOn: loginBinding)
                if LoginItem.needsApproval {
                    HStack {
                        Text("Approve PixelFocus in System Settings › Login Items.").font(.caption)
                        Button("Open") { LoginItem.openSystemSettings() }
                    }
                }
                if let loginError { Text(loginError).font(.caption).foregroundStyle(.red) }
                Toggle("Turn on focus mode when PixelFocus starts", isOn: $settings.enableOnLaunch)
                Toggle("Show on-screen hints", isOn: $settings.showHints)
                Toggle("Suggest a break after 50 minutes of focus", isOn: $settings.breakReminder)
                    .help("One gentle hint after 50 minutes without a pause. Walking away for 5 minutes counts as a break.")
                Toggle("Check for updates automatically", isOn: $settings.autoCheckUpdates)
                    .help("About once a day, asks GitHub for the latest release. Nothing about you is sent.")
            }

            Section("Automation") {
                Picker("Black out when a video plays", selection: $settings.autoVideo) {
                    ForEach(AutoVideoMode.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Text("Keeps the player window lit and turns off 20 s after the video stops. Turning focus mode off yourself pauses this until the video ends.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Turn on when on battery, off when plugged in", isOn: $settings.autoOnBattery)
                Picker("Start at", selection: $settings.autoOnBatteryBelow) {
                    ForEach(Settings.batteryThresholds, id: \.self) { Text($0 == 0 ? "As soon as I unplug" : "\($0)% battery or less").tag($0) }
                }
                .disabled(!settings.autoOnBattery)
            }

            Section("Video") {
                Toggle("Automatic video focus lights only the player, not the whole window", isOn: $settings.videoOnly)
                Text("\(settings.key(.video).display) (Focus on Video) always lights just the player. Works in Safari, Chrome, Edge, Brave, Arc and most video sites; the lit area follows the player as you scroll. Picture-in-picture videos always stay lit.")
                    .font(.caption).foregroundStyle(.secondary)
                AccessibilityStatus()
            }

            AppRulesSection()

            if PowerMeter.hasBattery {
                Section("Power savings") {
                    if let w = meter.model.wattsPerFullCoverage {
                        LabeledContent("Measured saving", value: String(format: "%.1f W at full blackout", w))
                    } else {
                        Text("Not measured yet. Unplug, play a video, and click Measure.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    if let last = meter.lastMeasurement { Text(last).font(.caption).foregroundStyle(.secondary) }
                    if meter.isCalibrated {
                        let t = meter.totals
                        LabeledContent("This hour", value: EnergyFormat.format(t.thisHour))
                        LabeledContent("Today", value: EnergyFormat.format(t.today))
                        LabeledContent("Last 7 days", value: EnergyFormat.format(t.week))
                        LabeledContent("Last 30 days", value: EnergyFormat.format(t.month))
                        LabeledContent("This year", value: EnergyFormat.format(t.year))
                        LabeledContent("All time", value: EnergyFormat.format(t.allTime))
                        if let c = EnergyFormat.charges(t.allTime, fullChargeWh: PowerMeter.read()?.fullChargeWh) {
                            Text("\(c) of this Mac's battery").font(.caption).foregroundStyle(.secondary)
                        }
                        SavingsChart(series: meter.model.dailySeries(days: 30, now: Date()))
                    }
                    Picker("Menu bar shows", selection: $settings.menuBarCounter) {
                        ForEach(MenuBarCounter.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    HStack {
                        Button(meter.isMeasuring ? "Measuring…" : "Measure (~32 s)") { measure() }
                            .disabled(meter.isMeasuring)
                        Spacer()
                        Button("Reset") { meter.resetStats() }
                    }
                    Text("Savings depend on brightness and content; re-measure after big changes. Energy saved is counted on battery and on the charger.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }

            Section("Blackout") {
                VStack(alignment: .leading) {
                    HStack { Text("Darkness"); Spacer(); Text("\(Int(settings.opacity * 100))%").monospacedDigit() }
                    Slider(value: $settings.opacity, in: 0.5...1.0, step: 0.05)
                    Text("100% saves the most power on mini-LED / OLED displays.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                VStack(alignment: .leading) {
                    HStack { Text("Margin around window"); Spacer(); Text("\(Int(settings.padding)) pt").monospacedDigit() }
                    Slider(value: $settings.padding, in: 0...40, step: 2)
                }
                Toggle("Keep menu bar visible (clock, battery, Wi-Fi)", isOn: $settings.keepMenuBar)
                Toggle("Black out only the built-in display", isOn: $settings.builtInOnly)
                    .help("External monitors stay normal: they don't run on the battery. With the lid closed, nothing is blacked out.")
                DisplayToggles(settings: settings)
                Toggle("Match rounded window corners", isOn: $settings.roundCorners)
                    .help("Blacks out the desktop that would show through the window's rounded corners.")
                Toggle("Show the Dock when you point at it", isOn: $settings.revealDock)
                    .help("Move the pointer to the Dock's edge: the Dock lights up until you move away.")
                Toggle("Animate switching windows", isOn: $settings.animations)
                    .help("The lit area slides to the next window and the blackout fades in and out. Off while dragging, and when Reduce Motion is on.")
                Picker("Clicks on black area", selection: $settings.blockClicks) {
                    Text("Blocked (safer)").tag(true)
                    Text("Pass through").tag(false)
                }
                Toggle("Double-click black area to turn off", isOn: $settings.doubleClickExit)
                    .disabled(!settings.blockClicks)
            }

            Section("Keyboard shortcuts (work from any app)") {
                ForEach(HotKeyAction.allCases, id: \.self) { HotKeyRecorder(action: $0) }
                Button("Restore default shortcuts") { settings.resetHotKeys() }
            }

            Section {
                HStack {
                    Text("PixelFocus \(appVersion)").foregroundStyle(.secondary)
                    Spacer()
                    Button("Reset all settings") { settings.resetAll() }
                    Button("Quit PixelFocus") { NSApp.terminate(nil) }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 560, height: 700)   // the grouped form scrolls; never taller than the screen
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { loginStatus = LoginItem.isEnabled }
    }
}

// MARK: - Onboarding

struct OnboardingView: View {
    var onDone: (_ openAtLogin: Bool, _ autoVideo: Bool, _ tryNow: Bool) -> Void
    @State private var openAtLogin = true
    @State private var autoVideo = true
    @ObservedObject var settings = Settings.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                Image(systemName: "rectangle.inset.filled")
                    .font(.system(size: 40)).foregroundStyle(.tint)
                VStack(alignment: .leading) {
                    Text("Welcome to PixelFocus").font(.title2.bold())
                    Text("Black out everything except what you're watching.").foregroundStyle(.secondary)
                }
            }
            VStack(alignment: .leading, spacing: 10) {
                row("rectangle.inset.filled", "Focus", "Only the window in front stays lit. Switch windows and the light follows.", .toggle)
                row("pin.fill", "Pin", "Keep one window (like a video tab) lit even when you click away.", .pin)
                row("crop", "Crop", "Drag a rectangle to keep just the video area lit. It moves with its window.", .crop)
                row("xmark.circle", "Quit", "Quits the app instantly. Double-click any black area to turn off.", .quit)
            }
            Text("PixelFocus lives in your menu bar. Black pixels let the mini-LED display switch off its backlight zones, which saves battery.")
                .font(.callout).foregroundStyle(.secondary)
            Toggle("Open PixelFocus at login", isOn: $openAtLogin)
            Toggle("Black out automatically when a video plays on battery", isOn: $autoVideo)
            HStack {
                Spacer()
                Button("Done") { onDone(openAtLogin, autoVideo, false) }
                Button("Try it now") { onDone(openAtLogin, autoVideo, true) }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(26)
        .frame(width: 520)
    }

    private func row(_ icon: String, _ title: String, _ text: String, _ a: HotKeyAction) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon).frame(width: 22).foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(title).bold()
                    Text(settings.key(a).display)
                        .font(.system(.caption, design: .monospaced))
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(RoundedRectangle(cornerRadius: 4).fill(Color.secondary.opacity(0.15)))
                }
                Text(text).font(.callout).foregroundStyle(.secondary)
            }
        }
    }
}

/// Shows whether Accessibility access is granted (needed to find the video player), and
/// re-checks every second while visible so it flips to "granted" as soon as the user allows it.
struct AccessibilityStatus: View {
    @State private var trusted = VideoLocator.isTrusted
    private let tick = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        HStack {
            Image(systemName: trusted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(trusted ? .green : .orange)
            Text(trusted ? "Accessibility access granted" : "Needs Accessibility access to find the player")
            Spacer()
            if !trusted {
                Button("Grant Access…") {
                    VideoLocator.requestTrust()
                    VideoLocator.openAccessibilitySettings()
                }
            }
        }
        .onReceive(tick) { _ in trusted = VideoLocator.isTrusted }
    }
}

/// Settings → Apps: per-app behavior and darkness.
struct AppRulesSection: View {
    @ObservedObject var settings = Settings.shared

    var body: some View {
        Section("Apps") {
            Text("Customize focus mode per app. Also from the menu bar: For ‹app› ▸.")
                .font(.caption).foregroundStyle(.secondary)
            ForEach(settings.appRules) { rule in
                HStack(spacing: 8) {
                    appIcon(rule.bundleID)
                    Text(rule.name).lineLimit(1)
                    Spacer()
                    Picker("", selection: behaviorBinding(rule)) {
                        ForEach(AppBehavior.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .labelsHidden().frame(width: 160)
                    Picker("", selection: darknessBinding(rule)) {
                        Text("Default").tag(0.0)
                        ForEach([1.0, 0.9, 0.8, 0.7, 0.6, 0.5], id: \.self) { Text("\(Int($0 * 100))%").tag($0) }
                    }
                    .labelsHidden().frame(width: 90)
                    .disabled(rule.behavior == .noBlackout)
                    Button { settings.appRules.removeAll { $0.bundleID == rule.bundleID } } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.borderless).help("Remove")
                }
            }
            Menu("Add App…") {
                let have = Set(settings.appRules.map(\.bundleID))
                ForEach(AppChoice.running(preferred: nil).filter { !have.contains($0.id) }) { app in
                    Button("\(app.name) — \(AppRules.suggested(for: app.id).title)") {
                        AppRules.upsert(AppRule(bundleID: app.id, name: app.name,
                                                behavior: AppRules.suggested(for: app.id)), into: &settings.appRules)
                    }
                }
            }
            .fixedSize()
        }
    }

    private func behaviorBinding(_ rule: AppRule) -> Binding<AppBehavior> {
        Binding(get: { AppRules.rule(for: rule.bundleID, in: settings.appRules)?.behavior ?? rule.behavior },
                set: { b in
                    var r = AppRules.rule(for: rule.bundleID, in: settings.appRules) ?? rule
                    r.behavior = b
                    AppRules.upsert(r, into: &settings.appRules)
                })
    }

    /// 0 stands for "Default" (Picker tags can't be nil cleanly).
    private func darknessBinding(_ rule: AppRule) -> Binding<Double> {
        Binding(get: { AppRules.rule(for: rule.bundleID, in: settings.appRules)?.darkness ?? 0 },
                set: { v in
                    var r = AppRules.rule(for: rule.bundleID, in: settings.appRules) ?? rule
                    r.darkness = v == 0 ? nil : v
                    AppRules.upsert(r, into: &settings.appRules)
                })
    }

    @ViewBuilder private func appIcon(_ bundleID: String) -> some View {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: 18, height: 18)
        } else {
            Image(systemName: "app").frame(width: 18, height: 18)
        }
    }
}

/// With more than one display: a switch per display (also in the menu: Black Out Displays).
private struct DisplayToggles: View {
    @ObservedObject var settings: Settings
    @State private var screens = ScreenInfo.current

    var body: some View {
        Group {
            if screens.count > 1 {
                ForEach(Array(screens.enumerated()), id: \.offset) { i, screen in
                    Toggle(isOn: Binding(
                        get: { screen.isCovered(builtInOnly: settings.builtInOnly, uncovered: settings.uncoveredDisplays) },
                        set: { on in
                            let r = ScreenInfo.setting(screen, covered: on, among: screens,
                                                       builtInOnly: settings.builtInOnly, uncovered: settings.uncoveredDisplays)
                            settings.builtInOnly = r.builtInOnly
                            settings.uncoveredDisplays = r.uncovered
                        })) {
                        Text("Black out \(screen.name.isEmpty ? "display \(i + 1)" : screen.name)")
                    }
                    .disabled(screen.id.isEmpty)
                    .padding(.leading, 16)
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
            screens = ScreenInfo.current
        }
    }
}
