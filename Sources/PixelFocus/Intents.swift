import AppIntents
import AppKit
import PixelFocusCore

// Shortcuts, Siri and Focus-filter actions. Each runs inside the app and goes through the same
// command handler as the `pixelfocus` CLI, so the behavior is identical. The build turns these
// declarations into Contents/Resources/Metadata.appintents (see build.sh), which is how macOS
// discovers them.

@MainActor
private func run(_ command: Command) -> String? {
    (NSApp.delegate as? AppDelegate)?.perform(command)
}

// MARK: - Focus filter

/// Settings → Focus → (a Focus) → Focus Filters → PixelFocus.
struct PixelFocusFocusFilter: SetFocusFilterIntent {
    static let title: LocalizedStringResource = "Black out the screen"
    static var description: IntentDescription? { IntentDescription(
        "Turns PixelFocus on while this Focus is on, and off again when it ends (unless you had it on already).") }

    /// Defaults are what macOS sends when the Focus ends, so "off" must be the default.
    @Parameter(title: "Black out everything except what you're using", default: false)
    var blackOut: Bool

    @Parameter(title: "Light only the playing video", default: false)
    var videoOnly: Bool

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: blackOut ? (videoOnly ? "Black out · video only" : "Black out") : "Off")
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        (NSApp.delegate as? AppDelegate)?.applyFocusFilter(blackOut: blackOut, video: videoOnly)
        return .result()
    }
}

// MARK: - Shortcuts actions

struct TurnOnIntent: AppIntent {
    static let title: LocalizedStringResource = "Turn On PixelFocus"
    static var description: IntentDescription? { IntentDescription("Blacks out everything except the window you're using.") }
    @MainActor func perform() async throws -> some IntentResult { _ = run(.on); return .result() }
}

struct TurnOnForIntent: AppIntent {
    static let title: LocalizedStringResource = "Turn On PixelFocus for a While"
    static var description: IntentDescription? { IntentDescription("Blacks out everything except the window you're using, then turns off when the time is up.") }

    @Parameter(title: "Minutes", default: 25, inclusiveRange: (1, 720))
    var minutes: Int

    static var parameterSummary: some ParameterSummary { Summary("Turn on PixelFocus for \(\.$minutes) minutes") }

    @MainActor func perform() async throws -> some IntentResult {
        _ = run(.onFor(minutes: minutes)); return .result()
    }
}

struct TurnOffIntent: AppIntent {
    static let title: LocalizedStringResource = "Turn Off PixelFocus"
    @MainActor func perform() async throws -> some IntentResult { _ = run(.off); return .result() }
}

struct ToggleIntent: AppIntent {
    static let title: LocalizedStringResource = "Toggle PixelFocus"
    @MainActor func perform() async throws -> some IntentResult { _ = run(.toggle); return .result() }
}

struct FocusOnVideoIntent: AppIntent {
    static let title: LocalizedStringResource = "Focus on Video"
    static var description: IntentDescription? { IntentDescription("Lights only the playing video player; everything else goes black.") }
    @MainActor func perform() async throws -> some IntentResult { _ = run(.video); return .result() }
}

struct StartDeepFocusIntent: AppIntent {
    static let title: LocalizedStringResource = "Start Deep Focus"
    static var description: IntentDescription? { IntentDescription("Only the app in front stays usable for the chosen time.") }

    @Parameter(title: "Minutes", default: 50, inclusiveRange: (1, 720))
    var minutes: Int

    @MainActor func perform() async throws -> some IntentResult {
        _ = run(.deepFocus(minutes: minutes)); return .result()
    }
}

struct EndDeepFocusIntent: AppIntent {
    static let title: LocalizedStringResource = "End Deep Focus"
    static var description: IntentDescription? { IntentDescription("Asks for confirmation, like the menu.") }
    @MainActor func perform() async throws -> some IntentResult { _ = run(.deepFocusEnd); return .result() }
}

struct StatusIntent: AppIntent {
    static let title: LocalizedStringResource = "Get PixelFocus Status"
    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<String> {
        .result(value: run(.status) ?? "unknown")
    }
}

struct SavingsIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Energy Saved"
    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<String> {
        .result(value: run(.savings) ?? "unknown")
    }
}

struct FocusStatsIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Focus Stats"
    static var description: IntentDescription? { IntentDescription("Focus time today, your streak, and the last 7 and 30 days.") }
    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<String> {
        .result(value: run(.stats) ?? "unknown")
    }
}

/// Ready-made Siri / Spotlight phrases (no setup needed).
struct PixelFocusShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: TurnOnIntent(), phrases: ["Turn on \(.applicationName)", "Start \(.applicationName)"],
                    shortTitle: "Turn On", systemImageName: "rectangle.inset.filled")
        AppShortcut(intent: TurnOffIntent(), phrases: ["Turn off \(.applicationName)", "Stop \(.applicationName)"],
                    shortTitle: "Turn Off", systemImageName: "rectangle")
        AppShortcut(intent: TurnOnForIntent(), phrases: ["Start a focus session with \(.applicationName)"],
                    shortTitle: "Focus for a While", systemImageName: "timer")
        AppShortcut(intent: FocusOnVideoIntent(), phrases: ["Focus on video with \(.applicationName)"],
                    shortTitle: "Focus on Video", systemImageName: "play.rectangle")
        AppShortcut(intent: StartDeepFocusIntent(), phrases: ["Start Deep Focus with \(.applicationName)"],
                    shortTitle: "Deep Focus", systemImageName: "moon")
        AppShortcut(intent: FocusStatsIntent(), phrases: ["How long did I focus with \(.applicationName)"],
                    shortTitle: "Focus Stats", systemImageName: "flame")
        AppShortcut(intent: SavingsIntent(), phrases: ["How much energy did \(.applicationName) save"],
                    shortTitle: "Energy Saved", systemImageName: "bolt")
    }
}
