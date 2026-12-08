import CoreGraphics

/// Pure geometry helpers (AppKit global coordinates: bottom-left origin, y up).
public enum Geometry {
    /// Rectangles that cover `screen` except for `hole` (at most 4).
    public static func maskRects(screen s: CGRect, hole: CGRect?) -> [CGRect] {
        guard let hole else { return [s] }
        let h = hole.intersection(s)
        if h.isNull || h.width < 1 || h.height < 1 { return [s] }
        let rects = [
            CGRect(x: s.minX, y: s.minY, width: s.width, height: h.minY - s.minY),   // below
            CGRect(x: s.minX, y: h.maxY, width: s.width, height: s.maxY - h.maxY),   // above
            CGRect(x: s.minX, y: h.minY, width: h.minX - s.minX, height: h.height),  // left
            CGRect(x: h.maxX, y: h.minY, width: s.maxX - h.maxX, height: h.height),  // right
        ]
        return rects.filter { $0.width >= 1 && $0.height >= 1 }
    }

    /// CoreGraphics window bounds (top-left origin of primary display) -> AppKit global rect.
    public static func cgToAppKit(_ r: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(x: r.minX, y: primaryHeight - r.maxY, width: r.width, height: r.height)
    }

    /// Express `r` relative to window `w`: x from window's left edge, y from window's TOP edge.
    /// Anchoring to the top-left keeps a cropped video area in place when a window is resized.
    /// The same window frame, read by two APIs (window server, Accessibility) that may round differently.
    public static func isSameFrame(_ a: CGRect, _ b: CGRect, tolerance: CGFloat = 2) -> Bool {
        abs(a.minX - b.minX) <= tolerance && abs(a.minY - b.minY) <= tolerance
            && abs(a.width - b.width) <= tolerance && abs(a.height - b.height) <= tolerance
    }

    public static func relative(_ r: CGRect, to w: CGRect) -> CGRect {
        CGRect(x: r.minX - w.minX, y: w.maxY - r.maxY, width: r.width, height: r.height)
    }

    /// Inverse of `relative(_:to:)`.
    public static func absolute(_ rel: CGRect, in w: CGRect) -> CGRect {
        CGRect(x: w.minX + rel.minX, y: w.maxY - rel.minY - rel.height, width: rel.width, height: rel.height)
    }

    public static func rect(from a: CGPoint, to b: CGPoint) -> CGRect {
        CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }

    /// Fraction of `r`'s area that lies inside `container` (0...1).
    public static func coverage(of r: CGRect, in container: CGRect) -> CGFloat {
        let area = r.width * r.height
        guard area > 0 else { return 0 }
        let i = r.intersection(container)
        if i.isNull { return 0 }
        return (i.width * i.height) / area
    }
}
