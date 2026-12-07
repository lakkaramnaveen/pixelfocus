import CoreGraphics
import Foundation

/// One accessibility element that might be (or wrap) a video player.
///
/// Browsers don't reliably tag `<video>` for accessibility: Safari reports a "video" role
/// description, while Chrome exposes a `<video>` without `controls` as an anonymous group. So the
/// app collects a few cheap signals per node, and `VideoRegionFinder` decides which rectangle is
/// the player. Frames are AppKit global coordinates (bottom-left origin).
public struct VideoCandidate: Equatable {
    public enum Kind: Int, Comparable {
        /// An iframe's document (embedded players nearly always live in one).
        case frame = 1
        /// Class name or id looks like a player ("video-stream", "player-container", "vjs-tech"…).
        case hinted = 2
        /// Explicitly a video element (AXVideo role or "video" role description).
        case video = 3

        public static func < (a: Kind, b: Kind) -> Bool { a.rawValue < b.rawValue }
    }

    public var frame: CGRect
    public var kind: Kind

    public init(frame: CGRect, kind: Kind) {
        self.frame = frame; self.kind = kind
    }

    /// Classifies a raw accessibility node; nil when it carries no video signal at all.
    /// `webAreaDepth` is 1 for the page itself, 2+ for nested iframes, 0 for non-documents.
    public static func classify(frame: CGRect, role: String, roleDescription: String,
                                domClasses: [String], domIdentifier: String,
                                webAreaDepth: Int) -> VideoCandidate? {
        if role == "AXVideo" || roleDescription.lowercased() == "video" {
            return VideoCandidate(frame: frame, kind: .video)
        }
        let names = (domClasses + [domIdentifier]).map { $0.lowercased() }
        if names.contains(where: isPlayerName) {
            return VideoCandidate(frame: frame, kind: .hinted)
        }
        if role == "AXWebArea" && webAreaDepth >= 2 {
            return VideoCandidate(frame: frame, kind: .frame)
        }
        return nil
    }

    /// Matches common player markup (YouTube, Video.js, JW Player, Plyr, Netflix, Twitch,
    /// Vimeo, generic "video-…"/"…-player") without matching e.g. "videos-list" or "player-name".
    static func isPlayerName(_ n: String) -> Bool {
        if n.isEmpty { return false }
        let exact: Set<String> = ["video", "player", "movie_player", "vjs-tech", "plyr", "jwplayer",
                                  "html5-video-player", "html5-main-video", "video-stream", "watch-video"]
        if exact.contains(n) { return true }
        let prefixes = ["video-player", "video-container", "video-wrapper", "player-container",
                        "jw-", "plyr__video", "vp-video", "video-js", "vjs-"]
        if prefixes.contains(where: n.hasPrefix) { return true }
        return n.hasSuffix("-player") || n.hasSuffix("_player") || n.hasSuffix("video-player")
    }

    /// Whether a button's label says the video is playing: its action is "Pause" (YouTube's
    /// "Pause (k)", Chrome's and Safari's native controls, Vimeo, Twitch…), in common languages.
    public static func isPauseLabel(_ label: String) -> Bool {
        let l = label.trimmingCharacters(in: .whitespaces).lowercased()
        guard !l.isEmpty else { return false }
        let prefixes = ["pause", "pausa", "pausieren", "mettre en pause", "pauzeren", "pauze",
                        "пауза", "приостановить", "一時停止", "暂停", "暫停", "일시정지", "duraklat"]
        return prefixes.contains { l.hasPrefix($0) } && !l.hasPrefix("pause all") && !l.hasPrefix("paused")
    }
}

/// Picks the rectangle of the most likely video player inside a window.
public enum VideoRegionFinder {
    /// Smallest plausible player (a tiny thumbnail preview is not worth focusing).
    public static let minSize = CGSize(width: 240, height: 135)
    /// Video-shaped: 4:3 … ultra-wide 21:9 (with slack for letterboxing and controls).
    public static let aspectRange: ClosedRange<CGFloat> = 1.15...2.6

    /// Best candidate's visible rect (clipped to the window), or nil.
    ///
    /// Rules, in order:
    /// 1. Only on-screen, video-shaped, reasonably large, mostly visible candidates count.
    /// 2. Wrappers are dropped in favour of a substantial player candidate nested inside them, so
    ///    a page-wide "video-page" container never beats the actual player.
    /// 3. A player that is *playing* wins: one with a "Pause" button inside it (`pauseButtons`,
    ///    the frames of buttons whose label is `VideoCandidate.isPauseLabel`). With two players on
    ///    a page, that's the one you're watching, not the biggest.
    /// 4. Stronger evidence wins (`video` > `hinted` > `frame`); ties go to the larger area.
    public static func best(_ candidates: [VideoCandidate], in window: CGRect, pauseButtons: [CGRect] = []) -> CGRect? {
        bestIndex(candidates, in: window, pauseButtons: pauseButtons)?.rect
    }

    /// Like `best`, plus the winner's index, so callers can cache the element behind it.
    public static func bestIndex(_ candidates: [VideoCandidate], in window: CGRect,
                                 pauseButtons: [CGRect] = []) -> (index: Int, rect: CGRect)? {
        let usable: [(i: Int, c: VideoCandidate, visible: CGRect)] = candidates.enumerated().compactMap { i, c in
            let v = c.frame.intersection(window)
            guard !v.isNull, v.width >= minSize.width, v.height >= minSize.height,
                  aspectRange.contains(v.width / v.height),
                  Geometry.coverage(of: c.frame, in: window) >= 0.5 else { return nil }
            return (i, c, v.integral)
        }

        let innermost = usable.filter { outer in
            !usable.contains { inner in
                inner.visible != outer.visible
                    && outer.visible.contains(inner.visible)
                    && area(inner.visible) >= 0.3 * area(outer.visible)
                    && inner.c.kind >= .hinted
            }
        }

        func playing(_ c: VideoCandidate) -> Bool {
            pauseButtons.contains { c.frame.contains(CGPoint(x: $0.midX, y: $0.midY)) }
        }
        return innermost.max { a, b in
            let pa = playing(a.c), pb = playing(b.c)
            if pa != pb { return !pa }
            if a.c.kind != b.c.kind { return a.c.kind < b.c.kind }
            return area(a.visible) < area(b.visible)
        }.map { ($0.i, $0.visible) }
    }

    private static func area(_ r: CGRect) -> CGFloat { r.width * r.height }
}

/// How long to wait before re-checking the player's position in video mode.
///
/// With a player found, re-checks are cheap (one AX read) and keep the hole on it, so they
/// stay at `base`. With no player, each check is a full page walk (~100 ms), so the wait
/// doubles up to `max`. Any user activity in the window (`reset`) makes it responsive again.
public struct RescanBackoff: Equatable {
    public var base: TimeInterval = 4
    public var max: TimeInterval = 32
    public private(set) var current: TimeInterval = 4

    public init() {}

    /// Records a check's outcome and returns the wait before the next one.
    public mutating func next(found: Bool) -> TimeInterval {
        current = found ? base : Swift.min(max, current * 2)
        return current
    }

    public mutating func reset() { current = base }
}
