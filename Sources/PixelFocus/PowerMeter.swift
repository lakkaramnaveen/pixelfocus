import AppKit
import IOKit
import PixelFocusCore

/// Reads battery draw and turns it into "watts saved" figures.
///
/// - Live: while focus mode is on (on battery), integrates the estimated savings into a
///   per-day total every 15 s.
/// - Calibration: `measure()` alternates the mask on/off under the same workload and compares
///   battery draw, which gives a *measured* watts-saved figure for this Mac at this brightness.
final class PowerMeter: ObservableObject {
    @Published private(set) var model: SavingsModel
    @Published private(set) var isMeasuring = false
    @Published private(set) var lastMeasurement: String?

    /// Injected by the app: fraction of the built-in display currently black, and on/off state.
    var coverage: () -> Double = { 0 }
    var isFocusOn: () -> Bool = { false }

    private var timer: Timer?
    private var lastTick: Date?
    private let defaultsKey = "savingsModel"

    init() {
        if let data = UserDefaults.standard.data(forKey: defaultsKey),
           var m = try? JSONDecoder().decode(SavingsModel.self, from: data) {
            m.convertLegacyKeys()   // saved before keys were always Gregorian
            model = m
        } else {
            model = SavingsModel()
        }
    }

    // MARK: - Reading

    /// Current battery state, or nil on Macs without a battery.
    static func read() -> BatteryReading? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != IO_OBJECT_NULL else { return nil }
        defer { IOObjectRelease(service) }
        // Fetch only the keys we need; the full property dictionary includes large blobs.
        var props: [String: Any] = [:]
        for key in ["Voltage", "InstantAmperage", "Amperage", "ExternalConnected", "AppleRawCurrentCapacity",
                    "AppleRawMaxCapacity"] {
            if let v = IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() {
                props[key] = v
            }
        }
        return BatteryReading.parse(props)
    }

    static var hasBattery: Bool { read() != nil }

    /// Estimated watts being saved right now (nil if not calibrated, off, or negligible).
    var currentSavingsWatts: Double? {
        guard isFocusOn(), let w = model.estimatedSavings(coverage: coverage()), w >= 0.05 else { return nil }
        return w
    }

    // MARK: - Live accumulation

    /// Called whenever focus mode turns on or off.
    func focusChanged() {
        tick()   // book the time up to now under the previous state
        if isFocusOn(), timer == nil {
            lastTick = Date()
            let t = Timer(timeInterval: 15, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
            t.tolerance = 5
            RunLoop.main.add(t, forMode: .common)
            timer = t
        } else if !isFocusOn() {
            timer?.invalidate(); timer = nil
            lastTick = nil
        }
    }

    /// Books savings since the last tick. Counted on battery *and* on the charger: blacking out
    /// cuts display power either way (measuring the figure needs battery power, using it doesn't).
    private func tick() {
        let now = Date()
        defer { lastTick = now }
        guard let last = lastTick, let saved = currentSavingsWatts else { return }
        // Cap the interval so a sleep/wake gap isn't counted as savings.
        let dt = min(now.timeIntervalSince(last), 60)
        model.addSaved(watts: saved, seconds: dt, at: now)
        save()
    }

    /// Totals for the windows shown in the menu and Settings.
    struct Totals {
        var thisHour, today, week, month, year, allTime: Double
    }

    var totals: Totals {
        let now = Date()
        return Totals(thisHour: model.savedThisHour(now: now), today: model.savedWh(lastDays: 1, now: now),
                      week: model.savedWh(lastDays: 7, now: now), month: model.savedWh(lastDays: 30, now: now),
                      year: model.savedThisYear(now: now), allTime: model.totalSavedWh)
    }

    var isCalibrated: Bool { model.wattsPerFullCoverage != nil }

    func resetStats() {
        model.reset()
        lastMeasurement = nil
        save()
    }

    private func save() {
        UserDefaults.standard.set(try? JSONEncoder().encode(model), forKey: defaultsKey)
    }

    // MARK: - Calibration

    enum MeasureError: LocalizedError {
        case noBattery, notOnBattery, pluggedIn, tooLittleBlack, inconclusive
        var errorDescription: String? {
            switch self {
            case .noBattery: return "This Mac has no battery."
            case .notOnBattery: return "Unplug the charger first; savings can only be measured on battery."
            case .pluggedIn: return "Measurement cancelled: the charger was connected."
            case .tooLittleBlack: return "Too little of the built-in screen is black to measure."
            case .inconclusive: return "Measurement was inconclusive; try again while playing a video."
            }
        }
    }

    static let phaseLength: TimeInterval = 8
    static let settle: TimeInterval = 2.5      // ignore samples right after switching
    static let phases = [true, false, true, false]
    static var totalDuration: TimeInterval { phaseLength * Double(phases.count) }

    /// Alternates the mask on/off (`setMask`) and compares battery draw. ~32 s.
    func measure(setMask: @escaping @MainActor @Sendable (Bool) -> Void, progress: @escaping @MainActor @Sendable (String) -> Void,
                 completion: @escaping @MainActor @Sendable (Result<Double, MeasureError>) -> Void) {
        guard !isMeasuring else { return }
        guard let first = Self.read() else { return completion(.failure(.noBattery)) }
        guard first.onBattery else { return completion(.failure(.notOnBattery)) }

        isMeasuring = true
        /// The run's samples, kept across timer ticks (on the main thread).
        final class Run { var onSamples: [Double] = [], offSamples: [Double] = [], coverages: [Double] = [], phase = -1 }
        let run = Run()
        // Monotonic clock: a wall-clock jump (time sync) must not yield a negative phase index.
        let start = ProcessInfo.processInfo.systemUptime

        let t = Timer(timeInterval: 1, repeats: true) { [weak self] tick in
          nonisolated(unsafe) let timer = tick   // fires on the main run loop, used only there
          MainActor.assumeIsolated {
            guard let self else { timer.invalidate(); return }
            @MainActor func finish(_ r: Result<Double, MeasureError>) {
                self.isMeasuring = false
                setMask(true)
                completion(r)
            }
            let elapsed = max(0, ProcessInfo.processInfo.systemUptime - start)
            let phase = Int(elapsed / Self.phaseLength)
            if phase >= Self.phases.count {
                timer.invalidate()
                let cov = run.coverages.isEmpty ? 0 : run.coverages.reduce(0, +) / Double(run.coverages.count)
                guard cov >= SavingsModel.minCoverage else { return finish(.failure(.tooLittleBlack)) }
                guard let w = SavingsModel.measure(onSamples: run.onSamples, offSamples: run.offSamples, coverage: cov)
                else { return finish(.failure(.inconclusive)) }
                self.model.record(wattsPerFullCoverage: w)
                self.save()
                self.lastMeasurement = String(format: "%.1f W saved with %.0f%% of the screen black", w * cov, cov * 100)
                return finish(.success(w * cov))
            }
            if phase != run.phase {
                run.phase = phase
                setMask(Self.phases[phase])
                progress("Measuring power savings… \(phase + 1)/\(Self.phases.count) · keep using your Mac normally")
            }
            guard let r = Self.read() else { return }
            guard r.onBattery else { timer.invalidate(); return finish(.failure(.pluggedIn)) }
            if elapsed - Double(phase) * Self.phaseLength >= Self.settle {
                if Self.phases[phase] {
                    run.onSamples.append(r.watts)
                    run.coverages.append(self.coverage())
                } else {
                    run.offSamples.append(r.watts)
                }
            }
          }
        }
        t.tolerance = 0.1
        RunLoop.main.add(t, forMode: .common)
    }
}
