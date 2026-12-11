import CoreGraphics

/// Pop-ups animate in (an alert zooms from a few points to full size over ~400 ms, measured):
/// lit where they were last seen, their growing edges would be black until the next look.
public enum PopupMotion {
    /// The most a pop-up is grown by.
    public static let maxLead: CGFloat = 40

    /// Each pop-up that changed since `previous`, grown by its last step (the most any edge moved
    /// against the previous one it overlaps most, at most `maxLead`): the next frame of its
    /// animation is lit before it's seen. New and unchanged pop-ups are as they are.
    public static func leading(_ extras: [Hole], previous: [Hole]) -> [Hole] {
        extras.map { e in
            guard !previous.contains(e),
                  let p = previous.filter({ $0.rect.intersects(e.rect) })
                      .max(by: { area($0.rect.intersection(e.rect)) < area($1.rect.intersection(e.rect)) })
            else { return e }
            let d = max(abs(e.rect.minX - p.rect.minX), abs(e.rect.minY - p.rect.minY),
                        abs(e.rect.maxX - p.rect.maxX), abs(e.rect.maxY - p.rect.maxY))
            var led = e
            led.rect = e.rect.insetBy(dx: -min(d, maxLead), dy: -min(d, maxLead))
            return led
        }
    }

    /// Whether the lit areas changed in place (the same windows growing or shrinking: a sheet
    /// sliding out of its window, a Print sheet expanding), not a switch to other windows: each
    /// overlaps the one it replaces by at least half the smaller of the two.
    public static func isReshaping(_ old: [Hole], _ new: [Hole]) -> Bool {
        guard !new.isEmpty, old.count == new.count, old != new else { return false }
        return zip(old, new).allSatisfy { o, n in
            area(o.rect.intersection(n.rect)) >= 0.5 * min(area(o.rect), area(n.rect))
        }
    }

    private static func area(_ r: CGRect) -> CGFloat { r.isNull ? 0 : r.width * r.height }
}
