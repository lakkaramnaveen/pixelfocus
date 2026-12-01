import CoreGraphics

/// The parts of a display that matter for layout.
public struct ScreenInfo: Equatable {
    public var frame: CGRect
    /// Height of the menu bar strip at the top (0 when it auto-hides).
    public var menuBarHeight: CGFloat

    public init(frame: CGRect, menuBarHeight: CGFloat) {
        self.frame = frame; self.menuBarHeight = max(0, menuBarHeight)
    }
}

public enum MaskLayout {
    /// Black rectangles that cover every display except `hole` (and the menu bar, optionally).
    /// The hole is snapped outward to whole points so adjacent panels never leave hairline seams.
    public static func rects(screens: [ScreenInfo], hole: CGRect?, keepMenuBar: Bool) -> [CGRect] {
        let snapped = hole?.integral
        return screens.flatMap { s -> [CGRect] in
            var area = s.frame
            if keepMenuBar { area.size.height -= s.menuBarHeight }
            guard area.height >= 1 else { return [] }
            return Geometry.maskRects(screen: area, hole: snapped)
        }
    }
}
