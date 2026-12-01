import Foundation

/// One reading from the AppleSmartBattery IORegistry entry (readable without admin rights).
public struct BatteryReading: Equatable {
    /// Power drawn from the battery in watts (0 when on AC).
    public var watts: Double
    public var onBattery: Bool
    /// Energy left in watt-hours.
    public var remainingWh: Double

    public init(watts: Double, onBattery: Bool, remainingWh: Double) {
        self.watts = watts; self.onBattery = onBattery; self.remainingWh = remainingWh
    }

    /// Parses IORegistry properties. `InstantAmperage` is a signed mA value that `ioreg` prints as
    /// unsigned (e.g. 18446744073709548989 == -2627 mA); negative means discharging.
    public static func parse(_ p: [String: Any]) -> BatteryReading? {
        guard let mV = number(p["Voltage"]), mV > 0 else { return nil }
        let mA = number(p["InstantAmperage"]) ?? number(p["Amperage"]) ?? 0
        let external = (p["ExternalConnected"] as? Bool) ?? false
        let capacity_mAh = number(p["AppleRawCurrentCapacity"]) ?? 0
        let discharging = !external && mA < 0
        return BatteryReading(
            watts: discharging ? Double(-mA) * Double(mV) / 1_000_000 : 0,
            onBattery: !external,
            remainingWh: Double(capacity_mAh) * Double(mV) / 1_000_000)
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
    /// Watt-hours saved, keyed by local day ("2026-11-30").
    public private(set) var savedWhByDay: [String: Double] = [:]

    public init() {}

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

    public mutating func addSaved(watts: Double, seconds: Double, day: String) {
        guard watts > 0, seconds > 0 else { return }
        savedWhByDay[day, default: 0] += watts * seconds / 3600
        // Keep ~2 months of history.
        if savedWhByDay.count > 62, let oldest = savedWhByDay.keys.min() { savedWhByDay[oldest] = nil }
    }

    public func savedWh(day: String) -> Double { savedWhByDay[day] ?? 0 }
    public var totalSavedWh: Double { savedWhByDay.values.reduce(0, +) }

    public mutating func reset() { self = SavingsModel() }

    /// Extra battery minutes thanks to the savings: remaining / draw vs remaining / (draw + saved).
    public static func extraMinutes(remainingWh: Double, drawWatts: Double, savedWatts: Double) -> Double? {
        guard remainingWh > 0, drawWatts > 0.5, savedWatts > 0 else { return nil }
        return (remainingWh / drawWatts - remainingWh / (drawWatts + savedWatts)) * 60
    }

    public static func dayKey(_ date: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
}
