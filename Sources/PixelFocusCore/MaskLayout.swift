import CoreGraphics

/// The parts of a display that matter for layout.
public struct ScreenInfo: Equatable, Sendable {
    public var frame: CGRect
    /// Height of the menu bar strip at the top (its usual height when it auto-hides: see
    /// `menuBarHeight(reported:whenHidden:hasMenuBar:)`; 0 on a display without one).
    public var menuBarHeight: CGFloat
    /// The laptop's own panel (the only one whose backlight runs on the battery).
    public var isBuiltIn: Bool
    /// The display's identity, the same across reboots and reconnecting (macOS's display UUID);
    /// "" when unknown.
    public var id: String
    /// What macOS calls it ("Built-in Retina Display", the monitor's model name).
    public var name: String

    public init(frame: CGRect, menuBarHeight: CGFloat, isBuiltIn: Bool = false, id: String = "", name: String = "") {
        self.frame = frame; self.menuBarHeight = max(0, menuBarHeight); self.isBuiltIn = isBuiltIn
        self.id = id; self.name = name
    }

    /// The menu bar strip to keep: what the display reports (`frame` top minus `visibleFrame` top),
    /// or, when that's 0 because the menu bar auto-hides, its usual height. It drops down over
    /// the top when you point there; at window level 24, under the black (26), it came down black
    /// with "Keep menu bar visible" on. A display with no menu bar at all ("Displays have separate
    /// Spaces" off, any but the main one) keeps none.
    public static func menuBarHeight(reported: CGFloat, whenHidden: CGFloat, hasMenuBar: Bool) -> CGFloat {
        reported > 0 ? reported : hasMenuBar ? max(0, whenHidden) : 0
    }

    /// The displays to black out. With "built-in display only", external monitors stay normal
    /// (they don't draw from the battery); with the lid closed that means none. `uncovered`: the
    /// displays you switched off one by one (by `id`), from the menu, Settings or the CLI.
    public static func toCover(_ screens: [ScreenInfo], builtInOnly: Bool, uncovered: Set<String> = []) -> [ScreenInfo] {
        screens.filter { (!builtInOnly || $0.isBuiltIn) && ($0.id.isEmpty || !uncovered.contains($0.id)) }
    }

    /// Whether this display is blacked out under those settings.
    public func isCovered(builtInOnly: Bool, uncovered: Set<String>) -> Bool {
        !Self.toCover([self], builtInOnly: builtInOnly, uncovered: uncovered).isEmpty
    }

    /// The settings after switching `screen` on or off, among `screens`. "Built-in display only" is
    /// folded in: switching an external display on while it's set turns it off and keeps the other
    /// external displays uncovered, so nothing else changes.
    public static func setting(_ screen: ScreenInfo, covered: Bool, among screens: [ScreenInfo],
                               builtInOnly: Bool, uncovered: Set<String>) -> (builtInOnly: Bool, uncovered: Set<String>) {
        var u = uncovered, only = builtInOnly
        if only && covered && !screen.isBuiltIn {
            only = false
            u.formUnion(screens.filter { !$0.isBuiltIn && !$0.id.isEmpty }.map(\.id))
        }
        guard !screen.id.isEmpty else { return (only, u) }
        if covered { u.remove(screen.id) } else { u.insert(screen.id) }
        return (only, u)
    }

    /// One line per display for `pixelfocus displays`, numbered as `display <n> on|off` takes them.
    public static func listing(_ screens: [ScreenInfo], builtInOnly: Bool, uncovered: Set<String>) -> [String] {
        screens.enumerated().map { i, s in
            let kind = s.isBuiltIn ? "built-in, " : ""
            let state = s.isCovered(builtInOnly: builtInOnly, uncovered: uncovered) ? "blacked out" : "left as is"
            return "\(i + 1)  \(s.name.isEmpty ? "Display \(i + 1)" : s.name) (\(kind)\(Int(s.frame.width))×\(Int(s.frame.height))): \(state)"
        }
    }
}

public enum MaskLayout {
    /// Black rectangles that cover every display except `hole` (and the menu bar, optionally).
    /// The hole is snapped outward to whole points so adjacent panels never leave hairline seams.
    public static func rects(screens: [ScreenInfo], hole: CGRect?, keepMenuBar: Bool) -> [CGRect] {
        rects(screens: screens, holes: hole.map { [$0] } ?? [], keepMenuBar: keepMenuBar)
    }

    /// Black rectangles covering every display except all `holes`. Each hole is cut out of the
    /// pieces left by the previous ones, so the result never overlaps (a few panes per hole).
    public static func rects(screens: [ScreenInfo], holes: [CGRect], keepMenuBar: Bool) -> [CGRect] {
        let snapped = holes.map(\.integral)
        return screens.flatMap { s -> [CGRect] in
            var area = s.frame
            if keepMenuBar { area.size.height -= s.menuBarHeight }
            guard area.height >= 1 else { return [] }
            return snapped.reduce([area]) { pieces, hole in
                pieces.flatMap { Geometry.maskRects(screen: $0, hole: hole) }
            }
        }
    }

    /// Corner patches for every window hole, minus any that would black out part of another
    /// lit area (overlapping windows in a multi selection).
    public static func cornerPatches(screens: [ScreenInfo], holes: [Hole], radius: CGFloat,
                                     keepMenuBar: Bool) -> [CornerPatch] {
        holes.enumerated().flatMap { i, h -> [CornerPatch] in
            guard h.isWindow || h.cornerRadius != nil else { return [] }
            let others = holes.enumerated().filter { $0.offset != i }.map(\.element.rect)
            return cornerPatches(screens: screens, hole: h.rect, radius: h.isWindow ? radius : h.cornerRadius ?? 0, keepMenuBar: keepMenuBar)
                .filter { p in !others.contains { $0.integral.intersects(p.rect) } }
        }
    }

    /// macOS windows have rounded corners, so a rectangular hole leaves the desktop showing in
    /// its four corners. These patches (r×r squares at the hole's corners) are filled black
    /// outside a quarter circle by the app. A corner on a screen edge is left alone: full-screen
    /// windows have square corners, and the display's own corners are rounded anyway.
    public static func cornerPatches(screens: [ScreenInfo], hole: CGRect?, radius: CGFloat,
                                     keepMenuBar: Bool) -> [CornerPatch] {
        guard let h = hole?.integral, radius >= 1, h.width >= 2 * radius, h.height >= 2 * radius else { return [] }
        let r = radius.rounded()
        let corners: [(Corner, CGPoint, CGRect)] = [
            (.topLeft, CGPoint(x: h.minX, y: h.maxY), CGRect(x: h.minX, y: h.maxY - r, width: r, height: r)),
            (.topRight, CGPoint(x: h.maxX, y: h.maxY), CGRect(x: h.maxX - r, y: h.maxY - r, width: r, height: r)),
            (.bottomLeft, CGPoint(x: h.minX, y: h.minY), CGRect(x: h.minX, y: h.minY, width: r, height: r)),
            (.bottomRight, CGPoint(x: h.maxX, y: h.minY), CGRect(x: h.maxX - r, y: h.minY, width: r, height: r)),
        ]
        return corners.compactMap { corner, point, rect in
            // The screen this corner belongs to (the patch lies inside the hole, so use its center).
            guard let s = screens.first(where: { $0.frame.contains(CGPoint(x: rect.midX, y: rect.midY)) }) else { return nil }
            var area = s.frame
            if keepMenuBar { area.size.height -= s.menuBarHeight }
            let onEdge = abs(point.x - area.minX) < 1 || abs(point.x - area.maxX) < 1
                      || abs(point.y - area.minY) < 1 || abs(point.y - area.maxY) < 1
            guard !onEdge, area.contains(CGPoint(x: rect.midX, y: rect.midY)) else { return nil }
            return CornerPatch(rect: rect, corner: corner)
        }
    }

    /// Fraction (0…1) of `screen` covered by `rects` (rects never overlap each other).
    public static func coverage(of rects: [CGRect], on screen: CGRect) -> Double {
        let total = screen.width * screen.height
        guard total > 0 else { return 0 }
        let covered = rects.reduce(0.0) { acc, r in
            let i = r.intersection(screen)
            return i.isNull ? acc : acc + i.width * i.height
        }
        return Double(min(1, covered / total))
    }
}

public enum Corner: Equatable, CaseIterable {
    case topLeft, topRight, bottomLeft, bottomRight
}

/// An r×r square at one corner of the hole (AppKit coordinates); the side of the radius is `rect.width`.
public struct CornerPatch: Equatable {
    public var rect: CGRect
    public var corner: Corner
    public init(rect: CGRect, corner: Corner) { self.rect = rect; self.corner = corner }
}

/// When the black panes may slide to their new places instead of jumping.
public enum MaskTransition {
    /// Each pane must stay on its display and overlap where it was: then sliding keeps the
    /// screen covered all the way. A pane changing role (the strip above the window becoming the
    /// one below it) or moving to another display would sweep across the screen and leave gaps.
    public static func canSlide(from old: [CGRect], to new: [CGRect], screens: [CGRect]) -> Bool {
        guard old.count == new.count, !old.isEmpty else { return false }
        func screen(_ r: CGRect) -> Int? {
            screens.firstIndex { $0.contains(CGPoint(x: r.midX, y: r.midY)) }
        }
        return zip(old, new).allSatisfy { a, b in
            a == b || (a.intersects(b) && screen(a) != nil && screen(a) == screen(b))
        }
    }
}
