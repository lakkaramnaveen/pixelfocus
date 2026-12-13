import Foundation

/// Keys for stored history, per day ("2026-12-08") and per hour ("2026-12-08T14"): always in the
/// Gregorian calendar, in the user's time zone, whatever calendar the system is set to.
///
/// Keys used to follow the system calendar, which breaks two ways outside the Gregorian one: the
/// year restarts (a Japanese era, the Chinese 60-year cycle), so "keep the newest days", which
/// compares keys as text, would drop the new days instead of the old; and a Chinese leap month
/// repeats a month number, so two different days shared one key.
public enum DayKeys {
    /// The calendar for keys and for day arithmetic on them.
    public static var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = .current
        return c
    }

    /// Stored next to data whose keys are Gregorian; data without it predates this and is converted once.
    public static let marker = "gregorian"

    public static func day(_ date: Date, calendar: Calendar = DayKeys.calendar) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    public static func hour(_ date: Date, calendar: Calendar = DayKeys.calendar) -> String {
        let c = calendar.dateComponents([.year, .month, .day, .hour], from: date)
        return String(format: "%04d-%02d-%02dT%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0, c.hour ?? 0)
    }

    /// Keys written in the `old` calendar (before keys were always Gregorian), rewritten as
    /// Gregorian ones; values that land on the same key are added up. Gregorian keys are returned
    /// as they are. A key `old` can't read is dropped. (Old keys never stored a leap month or an
    /// era: a day in a leap month counts as the month of that number, and the current era is assumed.)
    public static func convert(_ values: [String: Double], from old: Calendar,
                               to new: Calendar = DayKeys.calendar) -> [String: Double] {
        guard old.identifier != .gregorian else { return values }
        var out: [String: Double] = [:]
        for (key, value) in values {
            let parts = key.split(separator: "T", omittingEmptySubsequences: false)
            let ymd = parts[0].split(separator: "-").compactMap { Int($0) }
            guard ymd.count == 3 else { continue }
            let hour = parts.count == 2 ? Int(parts[1]) : nil
            if parts.count == 2, hour == nil { continue }
            var oldCal = old
            oldCal.timeZone = new.timeZone
            let comps = DateComponents(year: ymd[0], month: ymd[1], day: ymd[2], hour: hour ?? 12)
            guard let date = oldCal.date(from: comps) else { continue }
            out[hour == nil ? day(date, calendar: new) : Self.hour(date, calendar: new), default: 0] += value
        }
        return out
    }
}
