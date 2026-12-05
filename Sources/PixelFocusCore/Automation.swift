import Foundation

/// Finds processes that are keeping the display awake. Browsers and video players create a
/// `PreventUserIdleDisplaySleep` power assertion while a video plays; reading assertions needs
/// no permission, and the system broadcasts a notification whenever they change.
public enum MediaAssertions {
    public static let displayTypes: Set<String> = ["PreventUserIdleDisplaySleep", "NoDisplaySleepAssertion"]

    /// `byProcess` mirrors `IOPMCopyAssertionsByProcess`: pid → list of assertion dictionaries.
    public static func displaySleepPIDs(_ byProcess: [Int32: [[String: Any]]]) -> Set<Int32> {
        Set(byProcess.compactMap { pid, list in
            list.contains { ($0["AssertType"] as? String).map(displayTypes.contains) ?? false } ? pid : nil
        })
    }
}

public enum AutoVideoMode: String, Codable, CaseIterable {
    case off, onBattery, always

    public var title: String {
        switch self {
        case .off: return "Off"
        case .onBattery: return "On battery"
        case .always: return "Always"
        }
    }
}

public enum AutomationAction: Equatable {
    case none
    /// Turn on and keep this app's window visible.
    case enableForVideo(pid: Int32)
    case enableForBattery
    case disable
}

/// Decides when focus mode should switch itself on or off. Pure and clock-injected, so tested.
///
/// Rules:
/// - **Video**: once a video has been playing for `startDelay` (avoids flicker from short
///   previews), turn on and pin the player. After the video has been gone for `stopDelay`
///   (pauses, next episode loading), turn off. Only undoes what automation did.
/// - **Battery**: when unplugged (and, with a threshold, once the charge drops to it), turn on;
///   when plugged in, turn off.
/// - **The user always wins**: if they turn focus mode off while automation had it on, that
///   video (or this battery session) is snoozed until it ends. If they turn it on themselves,
///   automation never turns it off.
public struct AutomationPolicy {
    public enum Reason: Equatable { case video(Int32), battery }

    public var videoMode: AutoVideoMode
    public var onBatteryAuto: Bool
    /// Battery automation waits until the charge is at or below this percentage (0 = any level).
    public var batteryThreshold: Int = 0
    public var startDelay: TimeInterval = 2
    public var stopDelay: TimeInterval = 20

    public private(set) var reason: Reason?
    private var videoPID: Int32?
    private var videoSince: TimeInterval?
    private var videoGoneSince: TimeInterval?
    private var snoozedVideo = false
    private var snoozedBattery = false

    public init(videoMode: AutoVideoMode, onBatteryAuto: Bool) {
        self.videoMode = videoMode
        self.onBatteryAuto = onBatteryAuto
    }

    /// Call when the *user* turns focus mode on or off (menu, shortcut, CLI, double-click).
    public mutating func userSetEnabled(_ enabled: Bool, onBattery: Bool) {
        if !enabled {
            if videoPID != nil { snoozedVideo = true }
            if onBattery { snoozedBattery = true }
        }
        reason = nil   // a manual choice is never undone by automation
    }

    /// Feeds current inputs; returns what to do and when to call again (debounce deadlines).
    public mutating func evaluate(videoPID pid: Int32?, onBattery: Bool, isEnabled: Bool, now: TimeInterval,
                                  batteryPercent: Int? = nil) -> (AutomationAction, recheckAt: TimeInterval?) {
        // Unknown charge (no battery info) counts as low enough, so a threshold never blocks forever.
        let batteryLow = batteryThreshold <= 0 || (batteryPercent ?? 0) <= batteryThreshold
        // Track playback with debounce bookkeeping.
        if let pid {
            // A new session starts if nothing was playing, or the last video ended longer ago
            // than the grace period, even if nobody called us in between to notice it ending.
            let expired = videoGoneSince.map { now - $0 >= stopDelay } ?? false
            if videoPID == nil || expired {
                videoSince = now
                snoozedVideo = false
            } else if pid != videoPID {
                videoSince = now   // switched player mid-session; keep any snooze
            }
            videoPID = pid
            videoGoneSince = nil
        } else if videoPID != nil || videoSince != nil {
            if videoGoneSince == nil { videoGoneSince = now }
            if now - (videoGoneSince ?? now) >= stopDelay {
                videoPID = nil; videoSince = nil; videoGoneSince = nil
                snoozedVideo = false
            }
        }
        if !onBattery { snoozedBattery = false }

        // External changes the policy didn't cause: if focus mode was turned off some other way, forget the reason.
        if !isEnabled, reason != nil { reason = nil }

        let wantsVideo = videoMode == .always || (videoMode == .onBattery && onBattery)
        let playing = pid != nil   // currently playing (not just inside the stop grace period)

        if !isEnabled {
            if wantsVideo, playing, !snoozedVideo, let p = videoPID, let since = videoSince {
                if now - since >= startDelay {
                    reason = .video(p)
                    return (.enableForVideo(pid: p), nil)
                }
                return (.none, since + startDelay)
            }
            if onBatteryAuto, onBattery, batteryLow, !snoozedBattery {
                reason = .battery
                return (.enableForBattery, nil)
            }
            return (.none, nil)
        }

        switch reason {
        case .video:
            if !wantsVideo {
                return finish(onBattery: onBattery && batteryLow)
            }
            if !playing, let gone = videoGoneSince {
                if now - gone >= stopDelay { return finish(onBattery: onBattery && batteryLow) }
                return (.none, gone + stopDelay)
            }
            if videoPID == nil { return finish(onBattery: onBattery && batteryLow) }
        case .battery:
            if !onBattery { reason = nil; return (.disable, nil) }
        case nil:
            break
        }
        return (.none, nil)
    }

    /// Video automation is done: hand over to battery automation if that still applies.
    private mutating func finish(onBattery: Bool) -> (AutomationAction, recheckAt: TimeInterval?) {
        if onBatteryAuto, onBattery, !snoozedBattery {
            reason = .battery
            return (.none, nil)
        }
        reason = nil
        return (.disable, nil)
    }
}
