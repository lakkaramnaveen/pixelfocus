import Foundation

/// One reading from the AppleSmartBattery IORegistry entry (readable without admin rights).
public struct BatteryReading: Equatable, Sendable {
    /// Power drawn from the battery in watts (0 when on AC).
    public var watts: Double
    public var onBattery: Bool
    /// Energy left in watt-hours.
    public var remainingWh: Double
    /// Energy in a full charge at today's battery health, in watt-hours (nil if unknown).
    public var fullChargeWh: Double?

    public init(watts: Double, onBattery: Bool, remainingWh: Double, fullChargeWh: Double? = nil) {
        self.watts = watts; self.onBattery = onBattery; self.remainingWh = remainingWh
        self.fullChargeWh = fullChargeWh
    }

    /// Parses IORegistry properties. `InstantAmperage` is a signed mA value that `ioreg` prints as
    /// unsigned (e.g. 18446744073709548989 == -2627 mA); negative means discharging.
    public static func parse(_ p: [String: Any]) -> BatteryReading? {
        guard let mV = number(p["Voltage"]), mV > 0 else { return nil }
        let mA = number(p["InstantAmperage"]) ?? number(p["Amperage"]) ?? 0
        let external = (p["ExternalConnected"] as? Bool) ?? false
        let capacity_mAh = number(p["AppleRawCurrentCapacity"]) ?? 0
        let discharging = !external && mA < 0
        let full = number(p["AppleRawMaxCapacity"]).flatMap { $0 > 0 ? Double($0) * Double(mV) / 1_000_000 : nil }
        return BatteryReading(
            watts: discharging ? Double(-mA) * Double(mV) / 1_000_000 : 0,
            onBattery: !external,
            remainingWh: Double(capacity_mAh) * Double(mV) / 1_000_000,
            fullChargeWh: full)
    }

    /// Reinterprets any integer representation as signed 64-bit (two's complement).
    static func number(_ v: Any?) -> Int64? {
        switch v {
        case let n as Int64: return n
        case let n as UInt64: return Int64(bitPattern: n)
        case let n as Int: return Int64(n)
        case let n as NSNumber: return n.int64Value
        default: return nil
        }
    }
}

/// Learns how many watts blacking out the built-in display saves, and keeps daily totals.
///
/// Savings are measured, not guessed: a calibration toggles the mask on and off under the same
/// workload and compares battery draw. The result is normalized per unit of *coverage* (the
/// fraction of the built-in display that is black), so later estimates scale with how much of
/// the screen is actually blacked out. Mini-LED savings also depend on brightness, so the
/// stored value describes the brightness at calibration time.
public struct SavingsModel: Codable, Equatable {
    /// Watts saved when 100% of the built-in display is black (nil until calibrated).
    public private(set) var wattsPerFullCoverage: Double?
    public private(set) var calibrations = 0
    /// Watt-hours saved, keyed by local day ("2026-11-30"). About two years are kept.
    public private(set) var savedWhByDay: [String: Double] = [:]
    /// Watt-hours saved, keyed by local hour ("2026-11-30T14"). The last 48 hours are kept.
    public private(set) var savedWhByHour: [String: Double] = [:]
    /// Everything ever saved; never trimmed.
    public private(set) var lifetimeWh: Double = 0
    /// `DayKeys.marker` once the keys are Gregorian; nil in data saved before that.
    public private(set) var keyCalendar: String? = DayKeys.marker

    public static let keepDays = 800
    public static let keepHours = 48

    public init() {}

    // Older versions stored only `savedWhByDay`; decode what's there and derive the rest.
    private enum CodingKeys: String, CodingKey {
        case wattsPerFullCoverage, calibrations, savedWhByDay, savedWhByHour, lifetimeWh, keyCalendar
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // Keep only sane numbers: a corrupted value must not turn every total into NaN.
        func sane(_ v: Double) -> Bool { v.isFinite && v >= 0 && v < 1e9 }
        wattsPerFullCoverage = try c.decodeIfPresent(Double.self, forKey: .wattsPerFullCoverage).flatMap { sane($0) && $0 < 1000 ? $0 : nil }
        calibrations = max(0, try c.decodeIfPresent(Int.self, forKey: .calibrations) ?? 0)
        savedWhByDay = (try c.decodeIfPresent([String: Double].self, forKey: .savedWhByDay) ?? [:]).filter { sane($0.value) }
        savedWhByHour = (try c.decodeIfPresent([String: Double].self, forKey: .savedWhByHour) ?? [:]).filter { sane($0.value) }
        lifetimeWh = try c.decodeIfPresent(Double.self, forKey: .lifetimeWh).flatMap { sane($0) ? $0 : nil }
            ?? savedWhByDay.values.reduce(0, +)
        keyCalendar = try c.decodeIfPresent(String.self, forKey: .keyCalendar)
    }

    /// Converts keys saved in the system calendar by older versions (once; Gregorian data is unchanged).
    public mutating func convertLegacyKeys(from old: Calendar = .current) {
        guard keyCalendar == nil else { return }
        savedWhByDay = DayKeys.convert(savedWhByDay, from: old)
        savedWhByHour = DayKeys.convert(savedWhByHour, from: old)
        keyCalendar = DayKeys.marker
    }

    public static let minSamples = 3
    public static let minCoverage = 0.05

    /// Mean draw with the mask on vs off → watts saved per full coverage. Nil if the
    /// measurement is unusable (too few samples, almost nothing blacked out).
    public static func measure(onSamples: [Double], offSamples: [Double], coverage: Double) -> Double? {
        guard onSamples.count >= minSamples, offSamples.count >= minSamples,
              coverage >= minCoverage else { return nil }
        let on = onSamples.reduce(0, +) / Double(onSamples.count)
        let off = offSamples.reduce(0, +) / Double(offSamples.count)
        return max(0, off - on) / coverage
    }

    /// Folds a new calibration into a running average (all calibrations weighted equally).
    public mutating func record(wattsPerFullCoverage w: Double) {
        let n = Double(calibrations)
        wattsPerFullCoverage = ((wattsPerFullCoverage ?? 0) * n + w) / (n + 1)
        calibrations += 1
    }

    public func estimatedSavings(coverage: Double) -> Double? {
        wattsPerFullCoverage.map { $0 * max(0, min(1, coverage)) }
    }

    public mutating func addSaved(watts: Double, seconds: Double, at date: Date, calendar: Calendar = DayKeys.calendar) {
        guard watts > 0, seconds > 0 else { return }
        let wh = watts * seconds / 3600
        savedWhByDay[Self.dayKey(date, calendar: calendar), default: 0] += wh
        savedWhByHour[Self.hourKey(date, calendar: calendar), default: 0] += wh
        lifetimeWh += wh
        // Keys sort chronologically, so trimming drops the oldest.
        while savedWhByDay.count > Self.keepDays, let oldest = savedWhByDay.keys.min() { savedWhByDay[oldest] = nil }
        while savedWhByHour.count > Self.keepHours, let oldest = savedWhByHour.keys.min() { savedWhByHour[oldest] = nil }
    }

    public func savedWh(day: String) -> Double { savedWhByDay[day] ?? 0 }

    /// The current clock hour.
    public func savedThisHour(now: Date, calendar: Calendar = DayKeys.calendar) -> Double {
        savedWhByHour[Self.hourKey(now, calendar: calendar)] ?? 0
    }

    /// The last `days` calendar days including today (1 = today).
    public func savedWh(lastDays days: Int, now: Date, calendar: Calendar = DayKeys.calendar) -> Double {
        guard days > 0, let first = calendar.date(byAdding: .day, value: -(days - 1), to: now) else { return 0 }
        let from = Self.dayKey(first, calendar: calendar)
        return savedWhByDay.filter { $0.key >= from }.values.reduce(0, +)
    }

    /// The calendar year containing `now`.
    public func savedThisYear(now: Date, calendar: Calendar = DayKeys.calendar) -> Double {
        let prefix = String(format: "%04d-", calendar.component(.year, from: now))
        return savedWhByDay.filter { $0.key.hasPrefix(prefix) }.values.reduce(0, +)
    }

    public var totalSavedWh: Double { lifetimeWh }

    public mutating func reset() { self = SavingsModel() }

    /// Extra battery minutes thanks to the savings: remaining / draw vs remaining / (draw + saved).
    public static func extraMinutes(remainingWh: Double, drawWatts: Double, savedWatts: Double) -> Double? {
        guard remainingWh > 0, drawWatts > 0.5, savedWatts > 0 else { return nil }
        return (remainingWh / drawWatts - remainingWh / (drawWatts + savedWatts)) * 60
    }

    public static func dayKey(_ date: Date, calendar: Calendar = DayKeys.calendar) -> String {
        DayKeys.day(date, calendar: calendar)
    }

    public static func hourKey(_ date: Date, calendar: Calendar = DayKeys.calendar) -> String {
        DayKeys.hour(date, calendar: calendar)
    }
}

/// Human-friendly energy amounts.
public enum EnergyFormat {
    /// "350 mWh", "4.2 Wh", "38 Wh", "1.25 kWh".
    public static func format(_ wh: Double) -> String {
        let v = max(0, wh)
        if v < 1 { return String(format: "%.0f mWh", v * 1000) }
        if v < 10 { return String(format: "%.1f Wh", v) }
        if v < 1000 { return String(format: "%.0f Wh", v) }
        return String(format: "%.2f kWh", v / 1000)
    }

    /// "≈ 12% of a full charge" or "≈ 3.4 full charges" (nil without a known capacity).
    public static func charges(_ wh: Double, fullChargeWh: Double?) -> String? {
        guard let full = fullChargeWh, full > 1, wh > 0 else { return nil }
        let ratio = wh / full
        if ratio < 1 { return String(format: "≈ %.0f%% of a full charge", ratio * 100) }
        return String(format: "≈ %.1f full charges", ratio)
    }
}

extension SavingsModel {
    /// `pixelfocus savings`: what focus mode has saved, as "label  value" lines.
    /// `currentWatts` is the live saving (nil when focus is off); `fullChargeWh` the battery size.
    public func reportLines(now: Date, currentWatts: Double?, fullChargeWh: Double?,
                            calendar: Calendar = DayKeys.calendar) -> [String] {
        guard wattsPerFullCoverage != nil else {
            return ["Not measured yet: choose Measure Power Savings… in the menu once, on battery."]
        }
        func row(_ label: String, _ wh: Double) -> String {
            let charges = EnergyFormat.charges(wh, fullChargeWh: fullChargeWh).map { " (\($0))" } ?? ""
            return label.padding(toLength: 16, withPad: " ", startingAt: 0) + EnergyFormat.format(wh) + charges
        }
        var out: [String] = []
        if let w = currentWatts {
            out.append("Now".padding(toLength: 16, withPad: " ", startingAt: 0) + String(format: "saving %.1f W", w))
        }
        out.append(row("Today", savedWh(day: Self.dayKey(now, calendar: calendar))))
        out.append(row("Last 7 days", savedWh(lastDays: 7, now: now, calendar: calendar)))
        out.append(row("This year", savedThisYear(now: now, calendar: calendar)))
        out.append(row("All time", totalSavedWh))
        return out
    }
}

extension SavingsModel {
    /// One entry per calendar day, oldest first, ending today; days without savings are 0
    /// (so the chart's bars line up with the calendar instead of skipping gaps).
    public func dailySeries(days: Int, now: Date, calendar: Calendar = DayKeys.calendar) -> [(day: Date, wh: Double)] {
        guard days > 0 else { return [] }
        let today = calendar.startOfDay(for: now)
        return (0..<days).reversed().compactMap { back in
            guard let d = calendar.date(byAdding: .day, value: -back, to: today) else { return nil }
            return (d, max(0, savedWh(day: Self.dayKey(d, calendar: calendar))))
        }
    }
}
