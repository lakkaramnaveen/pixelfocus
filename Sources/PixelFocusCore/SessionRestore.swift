import Foundation

/// What was lit when PixelFocus last ran, so a crash restart (the login agent relaunches it
/// within seconds) puts the blackout back instead of silently leaving the screen fully lit.
///
/// The app saves a record whenever focus mode changes and deletes it on a normal quit or when
/// focus is turned off, so a record found at launch means the previous run ended unexpectedly.
public struct FocusSessionRecord: Codable, Equatable {
    public var mode: FocusMode
    /// When this record was last restored. If the app crashes again soon after restoring, the
    /// next launch skips the restore so a session that triggers a crash can't cause a crash loop.
    public var restoredAt: Date?
    /// When a timed session (`pixelfocus on 25`) turns focus off; nil = until turned off.
    /// Optional, so records written before timers existed still decode.
    public var timerEndsAt: Date?

    public init(mode: FocusMode, restoredAt: Date? = nil, timerEndsAt: Date? = nil) {
        self.mode = mode; self.restoredAt = restoredAt; self.timerEndsAt = timerEndsAt
    }

    /// A restore that crashes again within this window is not retried.
    public static let crashLoopWindow: TimeInterval = 60

    public func shouldRestore(now: Date) -> Bool {
        // A timed session that ran out while the app was down is over: focus would be off by now.
        if let end = timerEndsAt {
            let timer = FocusTimer(endsAt: end)
            guard timer.isPlausible(at: now), !timer.isExpired(at: now) else { return false }
        }
        guard let last = restoredAt else { return true }
        return now.timeIntervalSince(last) > Self.crashLoopWindow
    }

    public func encoded() -> Data? { try? JSONEncoder().encode(self) }

    /// A saved record carried across a deliberate restart (an update), without its restore stamp:
    /// a restore less than `crashLoopWindow` old would otherwise read as a crash loop, and focus
    /// would come back off. Nil if there's no valid record.
    public static func forDeliberateRestart(_ data: Data?) -> Data? {
        guard var rec = decode(data) else { return nil }
        rec.restoredAt = nil
        return rec.encoded()
    }
    public static func decode(_ data: Data?) -> FocusSessionRecord? {
        data.flatMap { try? JSONDecoder().decode(FocusSessionRecord.self, from: $0) }
    }
}
