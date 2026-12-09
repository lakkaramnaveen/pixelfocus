import Foundation

/// How long focus mode was on, per day, and the streak of days you reached the daily goal.
///
/// Stored as seconds per local calendar day. A session is split at midnight, so a late-night
/// session counts toward both days. Kept for about a year; older days are pruned.
public struct FocusStats: Codable, Equatable {
    /// Focused seconds per local day, keyed "yyyy-MM-dd" (Gregorian: `DayKeys`).
    public private(set) var days: [String: TimeInterval] = [:]
    /// `DayKeys.marker` once the keys are Gregorian; nil in data saved before that.
    public private(set) var keyCalendar: String? = DayKeys.marker

    /// A day counts toward the streak with at least one pomodoro (25 min) of focus.
    public static let dailyGoal: TimeInterval = 25 * 60
    /// Sessions longer than this are a clock jump (or a corrupted start), not focus.
    public static let maxSession: TimeInterval = 2 * 86_400
    static let keepDays = 400

    public init() {}

    public static func key(_ date: Date, calendar: Calendar = DayKeys.calendar) -> String {
        DayKeys.day(date, calendar: calendar)
    }

    /// Converts keys saved in the system calendar by older versions (once; Gregorian data is unchanged).
    public mutating func convertLegacyKeys(from old: Calendar = .current) {
        guard keyCalendar == nil else { return }
        days = DayKeys.convert(days, from: old)
        keyCalendar = DayKeys.marker
    }

    /// Adds a focus session, split across midnights.
    public mutating func record(from start: Date, to end: Date, calendar: Calendar = DayKeys.calendar) {
        guard end > start, end.timeIntervalSince(start) <= Self.maxSession else { return }
        var t = start
        while t < end {
            let dayStart = calendar.startOfDay(for: t)
            guard let next = calendar.date(byAdding: .day, value: 1, to: dayStart), next > t else { break }
            let segmentEnd = min(end, next)
            days[Self.key(t, calendar: calendar), default: 0] += segmentEnd.timeIntervalSince(t)
            t = segmentEnd
        }
        prune(now: end, calendar: calendar)
    }

    /// These stats plus a session still running since `start` (what the menu shows live).
    public func including(sessionFrom start: Date?, now: Date, calendar: Calendar = DayKeys.calendar) -> FocusStats {
        guard let start else { return self }
        var s = self
        s.record(from: start, to: now, calendar: calendar)
        return s
    }

    public func seconds(on date: Date, calendar: Calendar = DayKeys.calendar) -> TimeInterval {
        days[Self.key(date, calendar: calendar)] ?? 0
    }

    /// Total over the last `n` days, today included.
    public func seconds(lastDays n: Int, now: Date, calendar: Calendar = DayKeys.calendar) -> TimeInterval {
        (0..<max(0, n)).reduce(0) { sum, back in
            guard let d = calendar.date(byAdding: .day, value: -back, to: now) else { return sum }
            return sum + seconds(on: d, calendar: calendar)
        }
    }

    /// Consecutive days, ending today, with at least `dailyGoal` of focus. A streak isn't
    /// broken before the day is over: if today hasn't reached the goal yet, it counts from yesterday.
    public func streak(asOf now: Date, calendar: Calendar = DayKeys.calendar) -> Int {
        var day = now
        if seconds(on: day, calendar: calendar) < Self.dailyGoal {
            guard let y = calendar.date(byAdding: .day, value: -1, to: day) else { return 0 }
            day = y
        }
        var n = 0
        while seconds(on: day, calendar: calendar) >= Self.dailyGoal, n < Self.keepDays {
            n += 1
            guard let prev = calendar.date(byAdding: .day, value: -1, to: day) else { break }
            day = prev
        }
        return n
    }

    /// The longest run of goal days on record.
    public func bestStreak(calendar: Calendar = DayKeys.calendar) -> Int {
        let goalDays = days.filter { $0.value >= Self.dailyGoal }.keys.sorted()
        var best = 0, run = 0
        var previous: Date?
        for key in goalDays {
            guard let d = Self.date(key, calendar: calendar) else { continue }
            if let p = previous, let next = calendar.date(byAdding: .day, value: 1, to: p),
               calendar.isDate(next, inSameDayAs: d) { run += 1 } else { run = 1 }
            best = max(best, run)
            previous = d
        }
        return best
    }

    static func date(_ key: String, calendar: Calendar) -> Date? {
        let p = key.split(separator: "-").compactMap { Int($0) }
        guard p.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: p[0], month: p[1], day: p[2], hour: 12))
    }

    /// `pixelfocus stats`: today, streaks, and recent totals.
    public func reportLines(now: Date, calendar: Calendar = DayKeys.calendar) -> [String] {
        let today = seconds(on: now, calendar: calendar)
        let goal = today >= Self.dailyGoal ? "goal reached" : "\(Self.format(Self.dailyGoal - today)) to the daily goal"
        let week = seconds(lastDays: 7, now: now, calendar: calendar)
        let streak = streak(asOf: now, calendar: calendar)
        return [
            "Today:        \(Self.format(today)) (\(goal))",
            "Streak:       \(streak) day\(streak == 1 ? "" : "s") (best \(max(streak, bestStreak(calendar: calendar))))",
            "Last 7 days:  \(Self.format(week)) (about \(Self.format(week / 7)) a day)",
            "Last 30 days: \(Self.format(seconds(lastDays: 30, now: now, calendar: calendar)))",
        ]
    }

    /// How much is left today to reach the daily goal (0 once reached).
    public func remainingToGoal(now: Date, calendar: Calendar = DayKeys.calendar) -> TimeInterval {
        max(0, Self.dailyGoal - seconds(on: now, calendar: calendar))
    }

    /// "Focused today: 1 h 20 min · 3-day streak", or with the time still needed for the goal.
    public func summary(now: Date, calendar: Calendar = DayKeys.calendar) -> String {
        var line = "Focused today: \(Self.format(seconds(on: now, calendar: calendar)))"
        let streak = streak(asOf: now, calendar: calendar)
        let left = remainingToGoal(now: now, calendar: calendar)
        if streak > 0 { line += " · \(streak)-day streak" }
        if left > 0, streak > 0 || seconds(on: now, calendar: calendar) > 0 {
            line += " · \(Self.format(left)) to \(streak > 0 ? "keep it" : "start one")"
        }
        return line
    }

    /// Sessions shorter than this get no summary when focus turns off.
    public static let summaryMinimum: TimeInterval = 5 * 60

    /// Shown when focus turns off: "Focused 42 min · daily goal reached · 3-day streak", or nil
    /// for a short session. Call it with stats that already include the session.
    public func sessionSummary(seconds session: TimeInterval, now: Date, calendar: Calendar = DayKeys.calendar) -> String? {
        guard session.isFinite, session >= Self.summaryMinimum else { return nil }
        var parts = ["Focused \(Self.format(session))"]
        let today = seconds(on: now, calendar: calendar)
        if today >= Self.dailyGoal, today - session < Self.dailyGoal { parts.append("daily goal reached") }
        let streak = streak(asOf: now, calendar: calendar)
        if streak > 0 { parts.append("\(streak)-day streak") }
        return parts.joined(separator: " · ")
    }

    /// "0 min", "< 1 min", "45 min", "1 h", "2 h 5 min".
    public static func format(_ s: TimeInterval) -> String {
        guard s.isFinite, s > 0 else { return "0 min" }
        if s < 60 { return "< 1 min" }
        let m = Int(s / 60)
        if m < 60 { return "\(m) min" }
        return m % 60 == 0 ? "\(m / 60) h" : "\(m / 60) h \(m % 60) min"
    }

    private mutating func prune(now: Date, calendar: Calendar) {
        guard days.count > Self.keepDays,
              let cutoff = calendar.date(byAdding: .day, value: -Self.keepDays, to: now) else { return }
        let oldest = Self.key(cutoff, calendar: calendar)
        days = days.filter { $0.key >= oldest }   // "yyyy-MM-dd" sorts chronologically
    }
}
