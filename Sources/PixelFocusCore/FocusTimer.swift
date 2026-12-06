import Foundation

/// A timed focus session: `pixelfocus on 25` turns focus mode on and back off after 25 minutes.
///
/// Wall-clock based (like Deep Focus), so time spent asleep counts: a 25-minute session that
/// spans a 2-hour sleep is over when the Mac wakes. Saved with the focus session, so a crash
/// restart keeps the same end time instead of starting over.
public struct FocusTimer: Codable, Equatable {
    public let endsAt: Date

    /// Accepted lengths, the same range as Deep Focus.
    public static let validRange = 1...720
    /// Lengths offered in the menu.
    public static let presetMinutes = [25, 50, 90]

    public init(endsAt: Date) { self.endsAt = endsAt }

    public init(minutes: Int, from now: Date) {
        endsAt = now.addingTimeInterval(TimeInterval(minutes) * 60)
    }

    public static func validMinutes(_ m: Int) -> Int? { validRange.contains(m) ? m : nil }

    /// Parses a length: "25", "25m", "25min", "1h", "2h". Rejects anything outside 1…720 minutes
    /// rather than clamping, so a typo never starts a surprising session.
    public static func parseMinutes(_ raw: String) -> Int? {
        let s = raw.trimmingCharacters(in: .whitespaces).lowercased()
        var digits = Substring(s)
        var scale = 1
        for (suffix, factor) in [("mins", 1), ("min", 1), ("m", 1), ("h", 60)] where s.hasSuffix(suffix) {
            digits = s.dropLast(suffix.count)
            scale = factor
            break
        }
        // Digits only: Int("+5") and Int("-5") would otherwise parse.
        guard !digits.isEmpty, digits.count <= 4, digits.allSatisfy({ $0.isASCII && $0.isNumber }),
              let n = Int(digits) else { return nil }
        return validMinutes(n * scale)
    }

    public func remaining(at now: Date) -> TimeInterval { max(0, endsAt.timeIntervalSince(now)) }
    public func isExpired(at now: Date) -> Bool { now >= endsAt }

    /// "12 min left", "1 h 05 min left", "< 1 min left".
    public func remainingText(at now: Date) -> String {
        DeepFocusSession.format(remaining(at: now)) + " left"
    }

    /// A timer read back from disk is used only if it's one we could have written: ending no
    /// later than the longest allowed session from now. A corrupted or hand-edited end date
    /// can't keep the screen black for days.
    public func isPlausible(at now: Date) -> Bool {
        let ahead = endsAt.timeIntervalSince(now)
        return ahead.isFinite && ahead <= TimeInterval(Self.validRange.upperBound) * 60 + 1
    }
}
