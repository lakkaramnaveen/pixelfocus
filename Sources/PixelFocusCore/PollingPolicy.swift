import Foundation

/// How often to re-read window positions.
///
/// macOS has no public "window moved" notification (short of the Accessibility API, which
/// needs a permission prompt), so we poll. To keep a battery-saving tool from costing battery,
/// the rate adapts:
/// - `interactive` (~30 Hz) for a moment after any mouse press or drag, so the visible area
///   sticks to a window being dragged or resized,
/// - `active` (4 Hz) for a while after the last change,
/// - `idle` (~1.3 Hz) otherwise,
/// - no polling at all for a fixed crop.
/// App activation and Space switches trigger immediate refreshes separately.
public struct PollingPolicy: Equatable {
    public var interactive: TimeInterval = 1.0 / 30
    public var active: TimeInterval = 0.25
    public var idle: TimeInterval = 0.75
    /// Stay at the interactive rate for this long after the last mouse event.
    public var interactionWindow: TimeInterval = 0.6
    /// Drop to the idle rate after this long without a change.
    public var idleAfter: TimeInterval = 8

    public init() {}

    public func interval(now: TimeInterval, lastInteraction: TimeInterval?,
                         lastChange: TimeInterval?, mode: FocusMode) -> TimeInterval? {
        guard mode.needsTracking else { return nil }
        if let t = lastInteraction, now - t < interactionWindow { return interactive }
        if let t = lastChange, now - t < idleAfter { return active }
        return idle
    }
}
