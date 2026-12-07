import CoreGraphics

/// Where the Dock is, so pointing at it can light it up while everything else stays black.
public enum DockEdge: String {
    case bottom, left, right
}

public enum DockReveal {
    /// The Dock's area on a screen: the band `visibleFrame` leaves free on the Dock's side, or,
    /// when the Dock hides itself (no band), an estimate from its icon size (and magnified size).
    public static func area(screen: CGRect, visible: CGRect, edge: DockEdge,
                            tileSize: CGFloat, magnifiedSize: CGFloat?) -> CGRect {
        let inset: CGFloat
        switch edge {
        case .bottom: inset = visible.minY - screen.minY
        case .left: inset = visible.minX - screen.minX
        case .right: inset = screen.maxX - visible.maxX
        }
        // Sizes come from another app's preferences: a corrupted value (NaN, huge) must not
        // reach the layout.
        func sane(_ v: CGFloat?) -> CGFloat { v.flatMap { $0.isFinite && $0 > 0 ? min($0, 512) : nil } ?? 0 }
        let estimate = min(160, max(24, max(sane(tileSize), sane(magnifiedSize)) + 22))
        let t = inset.isFinite && inset >= 8 ? min(inset, screen.height / 2, screen.width / 2) : estimate
        switch edge {
        case .bottom: return CGRect(x: screen.minX, y: screen.minY, width: screen.width, height: t)
        case .left: return CGRect(x: screen.minX, y: screen.minY, width: t, height: screen.height)
        case .right: return CGRect(x: screen.maxX - t, y: screen.minY, width: t, height: screen.height)
        }
    }

    /// Thin strips along the Dock's edge of each screen that pointing at reveals the Dock.
    /// Edges shared with another display get none: moving the pointer from one display to the
    /// next must not flash the Dock.
    public static func hotStrips(screens: [CGRect], edge: DockEdge, thickness: CGFloat = 2) -> [CGRect] {
        screens.compactMap { s in
            let strip: CGRect
            let beyond: CGRect   // just past the edge: another display there means a shared edge
            switch edge {
            case .bottom:
                strip = CGRect(x: s.minX, y: s.minY, width: s.width, height: thickness)
                beyond = CGRect(x: s.minX, y: s.minY - 2, width: s.width, height: 2)
            case .left:
                strip = CGRect(x: s.minX, y: s.minY, width: thickness, height: s.height)
                beyond = CGRect(x: s.minX - 2, y: s.minY, width: 2, height: s.height)
            case .right:
                strip = CGRect(x: s.maxX - thickness, y: s.minY, width: thickness, height: s.height)
                beyond = CGRect(x: s.maxX, y: s.minY, width: 2, height: s.height)
            }
            let shared = screens.contains { $0 != s && $0.intersection(beyond).width * $0.intersection(beyond).height >= 0.5 * beyond.width * beyond.height }
            return shared ? nil : strip
        }
    }

    /// Whether the pointer has left the revealed Dock (with a little slack, so a pointer resting
    /// on its edge doesn't make it flicker).
    public static func pointerLeft(_ p: CGPoint, area: CGRect, slack: CGFloat = 16) -> Bool {
        !area.insetBy(dx: -slack, dy: -slack).contains(p)
    }
}
