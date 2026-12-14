import Foundation
import CoreGraphics

/// How often to re-read window positions.
///
/// macOS has no public "window moved" notification (short of the Accessibility API, which
/// needs a permission prompt), so we poll. To keep a battery-saving tool from costing battery,
/// the rate adapts:
/// - `interactive` (~30 Hz) for a moment after any mouse press or drag, so the visible area
///   sticks to a window being dragged or resized,
/// - `active` (4 Hz) for a while after the last change,
/// - `idle` (~1.3 Hz) otherwise,
/// - `deepIdle` (~0.7 Hz) once nothing has changed for a minute (reading, watching),
/// - `fixedArea` (every 3 s) for a fixed crop: its area never moves, so this only notices a
///   picture-in-picture video appearing or closing (nothing is redrawn unless one did).
/// App activation and Space switches trigger immediate refreshes separately. When the front
/// app's window events are watched too (Accessibility), following focus misses nothing of
/// that app between polls, so the idle rates are halved (`watchedSlowdown`): polls only need to
/// catch other apps' pop-ups, picture-in-picture windows and system dialogs.
public struct PollingPolicy: Equatable {
    public var interactive: TimeInterval = 1.0 / 30
    public var active: TimeInterval = 0.25
    public var idle: TimeInterval = 0.75
    public var deepIdle: TimeInterval = 1.5
    public var fixedArea: TimeInterval = 3
    /// Stay at the interactive rate for this long after the last mouse event.
    public var interactionWindow: TimeInterval = 0.6
    /// Drop to the idle rate after this long without a change.
    public var idleAfter: TimeInterval = 8
    /// Drop to the deep-idle rate after this long without a change or a mouse press.
    public var deepIdleAfter: TimeInterval = 60

    /// Idle and deep-idle intervals are this much longer in follow mode with window events.
    public var watchedSlowdown: Double = 2

    public init() {}

    public func interval(now: TimeInterval, lastInteraction: TimeInterval?,
                         lastChange: TimeInterval?, mode: FocusMode, windowEvents: Bool = false) -> TimeInterval? {
        guard mode.needsTracking else { return fixedArea }
        if let t = lastInteraction, now - t < interactionWindow { return interactive }
        if let t = lastChange, now - t < idleAfter { return active }
        let slowdown = windowEvents && mode == .follow ? watchedSlowdown : 1
        if let c = lastChange, now - c >= deepIdleAfter,
           now - (lastInteraction ?? -.infinity) >= deepIdleAfter { return deepIdle * slowdown }
        return idle * slowdown
    }
}

extension PollingPolicy {
    /// Whether a modifier key going down or up (`now`, and what was held just before) may be a
    /// shortcut that opens another app's panel without switching apps: ⌘Space, ⌥Space, ⌃⌘Space,
    /// Globe (fn) for the emoji picker. Shift and Caps Lock alone never are: they're typing, and
    /// starting the fast rate for each capital letter cost ~3× the CPU of typing lowercase.
    public static func mayOpenPanel(modifiers now: CGEventFlags, previous: CGEventFlags) -> Bool {
        let shortcut: CGEventFlags = [.maskCommand, .maskAlternate, .maskControl, .maskSecondaryFn]
        return !now.union(previous).intersection(shortcut).isEmpty
    }
}
