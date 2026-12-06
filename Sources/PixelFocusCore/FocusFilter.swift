import Foundation

/// The macOS Focus filter ("Work", "Reading", "Do Not Disturb"…): turns PixelFocus on when the
/// Focus starts and back off when it ends, but only if the Focus was what turned it on. If you
/// had PixelFocus on already, or turned it off yourself meanwhile, the Focus ending leaves it alone.
///
/// macOS calls the filter with the user's values when the Focus starts and with the defaults
/// (`blackOut` false) when it ends, so "active" is simply the value received.
public enum FocusFilterPolicy {
    public enum Action: Equatable {
        case turnOn(video: Bool)
        case turnOff
        case nothing
    }

    /// - Parameters:
    ///   - blackOut: the filter's value (true = this Focus wants the screen blacked out).
    ///   - video: light only the playing video rather than the focused window.
    ///   - isOn: whether PixelFocus is on right now.
    ///   - turnedOnByFilter: whether the filter is what turned it on (stored between calls).
    /// - Returns: what to do, and the new `turnedOnByFilter`.
    public static func decide(blackOut: Bool, video: Bool, isOn: Bool,
                              turnedOnByFilter: Bool) -> (action: Action, turnedOnByFilter: Bool) {
        if blackOut {
            if isOn { return (.nothing, turnedOnByFilter) }   // already on: not ours to turn off later
            return (.turnOn(video: video), true)
        }
        if turnedOnByFilter && isOn { return (.turnOff, false) }
        return (.nothing, false)
    }
}
