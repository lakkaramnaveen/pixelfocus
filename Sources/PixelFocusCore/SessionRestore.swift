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

    public init(mode: FocusMode, restoredAt: Date? = nil) {
        self.mode = mode; self.restoredAt = restoredAt
    }

    /// A restore that crashes again within this window is not retried.
    public static let crashLoopWindow: TimeInterval = 60

    public func shouldRestore(now: Date) -> Bool {
        guard let last = restoredAt else { return true }
        return now.timeIntervalSince(last) > Self.crashLoopWindow
    }

    public func encoded() -> Data? { try? JSONEncoder().encode(self) }
    public static func decode(_ data: Data?) -> FocusSessionRecord? {
        data.flatMap { try? JSONDecoder().decode(FocusSessionRecord.self, from: $0) }
    }
}
