import Foundation
import IOKit.ps

/// Reports switches between battery and AC power.
final class PowerMonitor {
    var onChange: ((_ onBattery: Bool) -> Void)?
    nonisolated(unsafe) private var source: CFRunLoopSource?   // also read by deinit
    private(set) var onBattery = PowerMonitor.currentlyOnBattery()

    static func currentlyOnBattery() -> Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let type = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() else { return false }
        return (type as String) == kIOPSBatteryPowerValue
    }

    func start() {
        guard source == nil else { return }
        let context = Unmanaged.passUnretained(self).toOpaque()
        source = IOPSNotificationCreateRunLoopSource({ ctx in
            guard let ctx else { return }
            // On the main run loop (where the source is added).
            MainActor.assumeIsolated { Unmanaged<PowerMonitor>.fromOpaque(ctx).takeUnretainedValue().powerChanged() }
        }, context)?.takeRetainedValue()
        if let source { CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode) }
    }

    deinit {
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .defaultMode) }
    }

    /// Battery charge in percent (nil on Macs without a battery).
    private(set) var percent = PowerMonitor.currentPercent()
    /// Called when the charge changes by a whole percent (only matters for the battery threshold).
    var onLevelChange: (() -> Void)?

    static func currentPercent() -> Int? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for ps in list {
            guard let d = IOPSGetPowerSourceDescription(info, ps)?.takeUnretainedValue() as? [String: Any],
                  (d[kIOPSTypeKey] as? String) == kIOPSInternalBatteryType,
                  let cur = d[kIOPSCurrentCapacityKey] as? Int, let max = d[kIOPSMaxCapacityKey] as? Int, max > 0
            else { continue }
            return Swift.max(0, Swift.min(100, cur * 100 / max))
        }
        return nil
    }

    /// IOKit fires for any power-source change (e.g. every % of charge); report the switch
    /// between battery and AC, and level changes separately.
    private func powerChanged() {
        let level = Self.currentPercent()
        if level != percent { percent = level; onLevelChange?() }
        let now = Self.currentlyOnBattery()
        guard now != onBattery else { return }
        onBattery = now
        onChange?(now)
    }
}
