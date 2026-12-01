import Foundation
import IOKit.ps

/// Reports switches between battery and AC power.
final class PowerMonitor {
    var onChange: ((_ onBattery: Bool) -> Void)?
    private var source: CFRunLoopSource?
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
            Unmanaged<PowerMonitor>.fromOpaque(ctx).takeUnretainedValue().powerChanged()
        }, context)?.takeRetainedValue()
        if let source { CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode) }
    }

    deinit {
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .defaultMode) }
    }

    /// IOKit fires for any power-source change (e.g. every % of charge); only report transitions.
    private func powerChanged() {
        let now = Self.currentlyOnBattery()
        guard now != onBattery else { return }
        onBattery = now
        onChange?(now)
    }
}
