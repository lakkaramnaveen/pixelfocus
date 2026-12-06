import AppKit
import SwiftUI

/// One app the user can allow during Deep Focus.
struct AppChoice: Identifiable, Hashable {
    let id: String            // bundle identifier
    let name: String
    let icon: NSImage?

    /// Running regular apps (not us), sorted with `preferred` first, then by name.
    static func running(preferred: String?) -> [AppChoice] {
        let me = Bundle.main.bundleIdentifier
        var seen = Set<String>()
        let apps = NSWorkspace.shared.runningApplications.compactMap { app -> AppChoice? in
            guard app.activationPolicy == .regular, let id = app.bundleIdentifier, id != me,
                  seen.insert(id).inserted else { return nil }
            return AppChoice(id: id, name: app.localizedName ?? id, icon: app.icon)
        }
        return apps.sorted { a, b in
            if (a.id == preferred) != (b.id == preferred) { return a.id == preferred }
            return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }
    }
}

/// "Start Deep Focus" window: which apps stay usable, for how long, and whether Wi-Fi goes off.
struct DeepFocusView: View {
    let apps: [AppChoice]
    var onStart: (_ allowed: [String], _ minutes: Int?, _ wifiOff: Bool) -> Void
    var onCancel: () -> Void

    @State private var selected: Set<String>
    /// 0 = until I end it (SwiftUI pickers can't tag nil cleanly).
    @State private var minutes: Int
    @State private var wifiOff: Bool

    init(apps: [AppChoice], preselected: String?, minutes: Int, wifiOff: Bool,
         onStart: @escaping (_ allowed: [String], _ minutes: Int?, _ wifiOff: Bool) -> Void,
         onCancel: @escaping () -> Void) {
        self.apps = apps
        self.onStart = onStart
        self.onCancel = onCancel
        _selected = State(initialValue: preselected.map { [$0] } ?? [])
        _minutes = State(initialValue: minutes)
        _wifiOff = State(initialValue: wifiOff)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Deep Focus").font(.title2.bold())
                Text("Only the apps you choose can be used. Every other app is hidden as soon as it opens, and the rest of the screen stays black.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Text("Allowed apps").font(.headline)
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(apps) { app in
                        Toggle(isOn: Binding(
                            get: { selected.contains(app.id) },
                            set: { on in if on { selected.insert(app.id) } else { selected.remove(app.id) } })) {
                            HStack(spacing: 8) {
                                if let icon = app.icon {
                                    Image(nsImage: icon).resizable().frame(width: 18, height: 18)
                                }
                                Text(app.name)
                            }
                        }
                        .toggleStyle(.checkbox)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
            }
            .frame(height: 180)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .controlBackgroundColor)))

            Picker("Duration", selection: $minutes) {
                Text("25 min").tag(25)
                Text("50 min").tag(50)
                Text("90 min").tag(90)
                Text("Until I end it").tag(0)
            }
            .pickerStyle(.segmented)

            Toggle("Turn off Wi-Fi during the session", isOn: $wifiOff)
                .disabled(WiFi.isOn == nil)
            if wifiOff {
                Text("Music streaming, calls, syncing and downloads stop until the session ends.")
                    .font(.caption).foregroundStyle(.orange)
            }

            Text("To end early, press \(Settings.shared.key(.deepFocus).display) again or use the menu bar icon (you'll be asked to confirm). The menu bar stays visible during the session. Wi-Fi comes back on when it ends. Force Quit (⌥⌘⎋) and password prompts always work.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Spacer()
                Button("Cancel", action: onCancel).keyboardShortcut(.cancelAction)
                Button("Start Deep Focus") {
                    // Keep the user's order: the first allowed app is where we return them.
                    let ordered = apps.map(\.id).filter(selected.contains)
                    onStart(ordered, minutes == 0 ? nil : minutes, wifiOff)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(selected.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 420)
    }
}
