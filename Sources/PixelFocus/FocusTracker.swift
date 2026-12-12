import AppKit
import PixelFocusCore

/// Focus time and break reminders: feeds `FocusPacer` (pure) with on/off, display sleep and the
/// seconds since your last input, and stores what it records in `FocusStats`.
///
/// Cost: one timer every 30 s while focus is on (input idle time is one cheap call, no
/// permission needed); whether a video is playing is only checked once you've been idle a while.
final class FocusTracker {
    /// Suggest a break after this many minutes of unbroken focus.
    var onBreakSuggested: ((Int) -> Void)?
    /// Whether a video is playing (watching counts as focus even without input).
    var isWatchingVideo: () -> Bool = { false }
    /// Seconds of focus counted in the session that just ended (focus turned off).
    var onSessionEnded: ((TimeInterval) -> Void)?
    var breakReminders = true

    private(set) var stats: FocusStats
    private var pacer = FocusPacer()
    private var timer: Timer?
    private var sessionSeconds: TimeInterval = 0
    private var displaysAsleep = false
    private var isOn = false
    private let defaults: UserDefaults
    private static let key = "focusStats"
    static let tickInterval: TimeInterval = 30

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        stats = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(FocusStats.self, from: $0) } ?? FocusStats()
        stats.convertLegacyKeys()   // saved before keys were always Gregorian
    }

    /// Stats including the stretch being counted right now (for the menu and `stats`).
    var liveStats: FocusStats { stats.including(sessionFrom: pacer.countingSince, now: Date()) }

    func focusChanged(on: Bool) {
        guard on != isOn else { return }
        isOn = on
        if on {
            sessionSeconds = 0
            if !displaysAsleep { start() }
        } else {
            stop()
            onSessionEnded?(sessionSeconds)
        }
    }

    /// A sleeping display isn't focus time.
    func displaysSleep(_ asleep: Bool) {
        guard asleep != displaysAsleep else { return }
        displaysAsleep = asleep
        guard isOn else { return }
        // The display sleeps after a stretch without input: count up to that input, not the wait.
        if asleep { stop(at: Date().addingTimeInterval(-Self.secondsSinceInput())) } else { start() }
    }

    private func start() {
        pacer.breakAfter = breakReminders ? 50 * 60 : 0
        handle(pacer.start(at: Date()))
        guard timer == nil else { return }
        let t = Timer(timeInterval: Self.tickInterval, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        t.tolerance = 5
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func stop(at end: Date = Date()) {
        timer?.invalidate(); timer = nil
        handle(pacer.stop(at: end))
    }

    private func tick() {
        pacer.breakAfter = breakReminders ? 50 * 60 : 0
        let idle = Self.secondsSinceInput()
        // Only ask about video once input has stopped (it's an IOKit query).
        let watching = idle >= pacer.activeWithin && isWatchingVideo()
        handle(pacer.tick(at: Date(), idle: idle, watching: watching))
    }

    private func handle(_ events: [FocusPacer.Event]) {
        var changed = false
        for e in events {
            switch e {
            case .record(let from, let to):
                stats.record(from: from, to: to)
                sessionSeconds += to.timeIntervalSince(from)
                changed = true
            case .suggestBreak(let minutes):
                onBreakSuggested?(minutes)
            }
        }
        if changed { defaults.set(try? JSONEncoder().encode(stats), forKey: Self.key) }
    }

    /// Seconds since the last keyboard, mouse or trackpad input (no permission needed).
    static func secondsSinceInput() -> TimeInterval {
        guard let any = CGEventType(rawValue: ~0) else { return 0 }
        let s = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: any)
        return s.isFinite && s >= 0 ? s : 0
    }
}
