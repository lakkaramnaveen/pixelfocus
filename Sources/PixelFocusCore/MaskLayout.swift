import CoreGraphics

/// The parts of a display that matter for layout.
public struct ScreenInfo: Equatable {
    public var frame: CGRect
    /// Height of the menu bar strip at the top (0 when it auto-hides).
    public var menuBarHeight: CGFloat
    /// The laptop's own panel (the only one whose backlight runs on the battery).
    public var isBuiltIn: Bool
    /// Height of the camera-housing band at the top of a notched display (0 without a notch).
    /// Full-screen apps stay below it, and the menu bar appears in it when you point at the top.
    public var notchHeight: CGFloat

    public init(frame: CGRect, menuBarHeight: CGFloat, isBuiltIn: Bool = false, notchHeight: CGFloat = 0) {
        self.frame = frame; self.menuBarHeight = max(0, menuBarHeight); self.isBuiltIn = isBuiltIn
        self.notchHeight = notchHeight.isFinite ? max(0, min(notchHeight, 100)) : 0
    }

    /// The strip at the top holding the menu bar (or, in a full-screen Space, the notch band).
    public var topStripHeight: CGFloat { max(menuBarHeight, notchHeight) }

    /// The displays to black out. With "built-in display only", external monitors stay normal
    /// (they don't draw from the battery); with the lid closed that means none.
    public static func toCover(_ screens: [ScreenInfo], builtInOnly: Bool) -> [ScreenInfo] {
        builtInOnly ? screens.filter(\.isBuiltIn) : screens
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
            area.size.height -= litTop(of: s, holes: holes, keepMenuBar: keepMenuBar)
            guard area.height >= 1 else { return [] }
            return snapped.reduce([area]) { pieces, hole in
                pieces.flatMap { Geometry.maskRects(screen: $0, hole: hole) }
            }
        }
    }

    /// How much of the top of `s` stays lit. The menu bar with "keep menu bar visible"; and the
    /// whole top strip (menu bar, or the notch band in full screen) above a lit window that fills
    /// the screen's width right up to it: a zoomed or full-screen window. Blacking out the strip
    /// there hides the clock and menu bar right above the window you're using, and in full screen
    /// on a notched display the band is black anyway until the menu bar slides into it.
    public static func litTop(of s: ScreenInfo, holes: [CGRect], keepMenuBar: Bool) -> CGFloat {
        let kept = keepMenuBar ? s.menuBarHeight : 0
        let strip = s.topStripHeight
        guard strip > 0 else { return kept }
        let stripBottom = s.frame.maxY - strip
        // Tops of lit areas filling the width up to the strip (within 2 pt: a window can end a
        // point short of the notch band). Everything above the highest one stays lit, no hairline.
        let tops = holes.compactMap { h -> CGFloat? in
            let i = h.intersection(s.frame)
            return !i.isNull && i.width >= 0.9 * s.frame.width && h.maxY >= stripBottom - 2 ? h.maxY : nil
        }
        guard let top = tops.max() else { return kept }
        return max(kept, s.frame.maxY - min(stripBottom, top.rounded(.down)))
    }

    /// Corner patches for every window hole, minus any that would black out part of another
    /// lit area (overlapping windows in a multi selection).
    public static func cornerPatches(screens: [ScreenInfo], holes: [Hole], radius: CGFloat,
                                     keepMenuBar: Bool) -> [CornerPatch] {
        holes.enumerated().flatMap { i, h -> [CornerPatch] in
            guard h.isWindow else { return [] }
            let others = holes.enumerated().filter { $0.offset != i }.map(\.element.rect)
            return cornerPatches(screens: screens, hole: h.rect, radius: radius, keepMenuBar: keepMenuBar,
                                 allHoles: holes.map(\.rect))
                .filter { p in !others.contains { $0.integral.intersects(p.rect) } }
        }
    }

    /// macOS windows have rounded corners, so a rectangular hole leaves the desktop showing in
    /// its four corners. These patches (r×r squares at the hole's corners) are filled black
    /// outside a quarter circle by the app. A corner on a screen edge is left alone: full-screen
    /// windows have square corners, and the display's own corners are rounded anyway.
    public static func cornerPatches(screens: [ScreenInfo], hole: CGRect?, radius: CGFloat,
                                     keepMenuBar: Bool, allHoles: [CGRect]? = nil) -> [CornerPatch] {
        let lit = allHoles ?? hole.map { [$0] } ?? []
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
            area.size.height -= litTop(of: s, holes: lit, keepMenuBar: keepMenuBar)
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
