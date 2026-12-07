import Foundation

/// Decides what counts as focus time and when to suggest a break. Pure: the app feeds it
/// "focus on/off" and periodic ticks with the seconds since the last keyboard or mouse input,
/// and carries out the events it returns.
///
/// - Walking away doesn't count: after `idleAfter` without input, the time since your last
///   input is dropped, unless a video is playing (watching is focus too). Counting resumes on
///   the next input.
/// - Break reminder: after `breakAfter` of focus with no real pause, one reminder (held back
///   while you're only watching a video). A pause of `breakLength` (idle, or focus off) is a
///   break and starts the count again.
public struct FocusPacer: Equatable {
    public enum Event: Equatable {
        /// Add this stretch to the stats.
        case record(from: Date, to: Date)
        /// Suggest a break after this many minutes of focus.
        case suggestBreak(minutes: Int)
    }

    public var idleAfter: TimeInterval = 5 * 60
    /// Input this recent counts as "back".
    public var activeWithin: TimeInterval = 10
    /// 0 = no break reminders.
    public var breakAfter: TimeInterval = 50 * 60
    public var breakLength: TimeInterval = 5 * 60

    public private(set) var isOn = false
    /// Start of the stretch being counted (nil while off, idle or asleep).
    public private(set) var countingSince: Date?
    /// Start of focus without a real break (for the reminder).
    public private(set) var unbrokenSince: Date?
    /// When the last stretch ended (focus off, idle or sleep), to tell a break from a blip.
    private var pausedAt: Date?
    private var reminded = false

    public init() {}

    public mutating func start(at now: Date) -> [Event] {
        guard !isOn else { return [] }
        isOn = true
        resume(at: now)
        return []
    }

    /// Focus off (or the displays went to sleep): records the stretch so far.
    public mutating func stop(at now: Date) -> [Event] {
        guard isOn else { return [] }
        isOn = false
        return pause(until: now)
    }

    /// Call every ~30 s while on. `idle`: seconds since the last input; `watching`: a video plays.
    public mutating func tick(at now: Date, idle: TimeInterval, watching: Bool) -> [Event] {
        guard isOn else { return [] }
        var events: [Event] = []
        if let since = countingSince {
            if idle >= idleAfter && !watching {
                // Count up to the last input, not the minutes spent away.
                events += pause(until: now.addingTimeInterval(-idle))
                return events
            }
            // Checkpoint what's certain (up to the last input, or now while a video plays), so a
            // crash or force quit loses at most one tick instead of the whole session.
            let mark = watching ? now : now.addingTimeInterval(-max(0, idle))
            if mark > since {
                events.append(.record(from: since, to: mark))
                countingSince = mark
            }
        } else if idle < activeWithin || watching {
            resume(at: now)
        }
        // Not in the middle of a film: the reminder waits until you're back at the keyboard or mouse.
        let passivelyWatching = watching && idle >= activeWithin
        if countingSince != nil, breakAfter > 0, !reminded, !passivelyWatching,
           let u = unbrokenSince, now.timeIntervalSince(u) >= breakAfter {
            reminded = true
            events.append(.suggestBreak(minutes: Int(now.timeIntervalSince(u) / 60)))
        }
        return events
    }

    private mutating func resume(at now: Date) {
        countingSince = now
        if let p = pausedAt, now.timeIntervalSince(p) < breakLength, unbrokenSince != nil {
            // A short pause: still the same unbroken stretch.
        } else {
            unbrokenSince = now
            reminded = false
        }
        pausedAt = nil
    }

    private mutating func pause(until end: Date) -> [Event] {
        guard let start = countingSince else { return [] }
        countingSince = nil
        pausedAt = max(start, end)
        return end > start ? [.record(from: start, to: end)] : []
    }
}
