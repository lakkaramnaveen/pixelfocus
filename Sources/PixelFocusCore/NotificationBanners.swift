import CoreGraphics

/// Notification banners, while focus is on: lit where they are, nothing more.
///
/// Notification Center shows banners in a transparent window that covers the whole display
/// (layer 21, measured on macOS 26/27), so lighting "its window", as for any pop-up, lit the whole
/// screen for as long as a banner stayed up. The banners themselves are elements of that window,
/// found through the Accessibility API (subrole `AXNotificationCenterBanner`, measured).
public enum NotificationBanners {
    public static let bundleID = "com.apple.notificationcenterui"

    /// An accessibility element: frame in accessibility coordinates (top-left of the primary
    /// display, y pointing down).
    public struct Node: Equatable {
        public var subrole: String?
        public var frame: CGRect
        public var children: [Node]
        public init(subrole: String?, frame: CGRect, children: [Node] = []) {
            self.subrole = subrole; self.frame = frame; self.children = children
        }
    }

    /// How deep banners are looked for (they sit 3 levels below the window).
    public static let maxDepth = 6
    /// Smaller elements aren't notifications (a banner is ~344×58).
    public static let minSize = CGSize(width: 40, height: 30)

    /// The notifications in Notification Center's windows: elements whose subrole marks them as
    /// part of it (banners, and stacks or alerts if macOS names them alike), outermost only.
    public static func frames(in windows: [Node]) -> [CGRect] {
        var out: [CGRect] = []
        func walk(_ n: Node, _ depth: Int) {
            if let s = n.subrole, s.hasPrefix("AXNotificationCenter"),
               n.frame.width >= minSize.width, n.frame.height >= minSize.height {
                out.append(n.frame)
                return
            }
            guard depth < maxDepth else { return }
            n.children.forEach { walk($0, depth + 1) }
        }
        windows.forEach { walk($0, 0) }
        return out
    }

    /// Accessibility coordinates to AppKit global ones (origin bottom-left of the primary display).
    public static func toAppKit(_ r: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(x: r.minX, y: primaryHeight - r.maxY, width: r.width, height: r.height)
    }

    /// What's lit for a banner: an area, and the radius of its rounded corners (nil: square).
    public struct Area: Equatable {
        public var rect: CGRect
        public var cornerRadius: CGFloat?
        public init(rect: CGRect, cornerRadius: CGFloat? = nil) { self.rect = rect; self.cornerRadius = cornerRadius }
    }

    /// A banner, in accessibility coordinates: its card, and its close button while hovered.
    public struct Banner: Equatable {
        public var card: CGRect
        public var closeButton: CGRect?
        public init(card: CGRect, closeButton: CGRect? = nil) { self.card = card; self.closeButton = closeButton }
    }

    /// Measured (macOS 26/27, Liquid Glass): hovering a banner shows a close button on its top-left
    /// corner, a 20×20 circle at the card's corner less (6, 4), and the banner's frame grows to take
    /// it in (1368,49 344×58 → 1362,45 350×62). The card is what's under that frame without it.
    public static let closeButtonOffset = CGSize(width: 6, height: 4)

    /// The banners in Notification Center's windows (see `frames`): each one's card, and its close
    /// button if shown (a button child ≤ 32 pt at the frame's top-left corner; buttons are its only
    /// children the locator reads).
    public static func banners(in windows: [Node]) -> [Banner] {
        var out: [Banner] = []
        func walk(_ n: Node, _ depth: Int) {
            if let s = n.subrole, s.hasPrefix("AXNotificationCenter"),
               n.frame.width >= minSize.width, n.frame.height >= minSize.height {
                let close = n.children.first {
                    $0.subrole == "AXButton" && $0.frame.width <= 32 && $0.frame.height <= 32
                        && abs($0.frame.minX - n.frame.minX) <= 2 && abs($0.frame.minY - n.frame.minY) <= 2
                }?.frame
                var card = n.frame
                if let c = close {
                    let x = c.minX + closeButtonOffset.width, y = c.minY + closeButtonOffset.height
                    card = CGRect(x: x, y: y, width: n.frame.maxX - x, height: n.frame.maxY - y)
                }
                out.append(Banner(card: card, closeButton: close))
                return
            }
            guard depth < maxDepth else { return }
            n.children.forEach { walk($0, depth + 1) }
        }
        windows.forEach { walk($0, 0) }
        return out
    }

    /// Liquid Glass banners' corner radius (measured from a screenshot: the card's corner follows a
    /// circle of 19–20 pt; a little less, so the black never cuts into the glass).
    public static let cornerRadius: CGFloat = 18
    /// Where a banner rests: its right edge this far from the display's (measured: 16 pt).
    public static let restMargin: CGFloat = 16

    /// What to light for a banner (AppKit coordinates). At rest, the card itself with its rounded
    /// corners, and its close button. While it slides in or out (its right edge isn't where it
    /// rests), its row out to the display's edge (`lane`): its position is read a moment before
    /// it's drawn, and lit where it was, part of it was black all the way in and out.
    public static func areas(of banner: Banner, screens: [CGRect]) -> [Area] {
        let card = banner.card
        let close = banner.closeButton.map { Area(rect: $0) }
        // Its display: banners slide in from (and out to) the right edge of the display they rest
        // on, so with a display to the right, one sliding in crosses it, mostly over it at first.
        // The leftmost display it overlaps is its own (picking the one it overlaps most lit the
        // other display's part and left the visible part black: measured, ~80 ms per banner).
        let overlapped = screens.filter { overlapX($0, card) > 0 }
        guard let screen = overlapped.min(by: { $0.minX < $1.minX }) else { return [Area(rect: card)] + (close.map { [$0] } ?? []) }
        if abs(card.maxX - (screen.maxX - restMargin)) <= 1.5 {
            return [Area(rect: card, cornerRadius: cornerRadius)] + (close.map { [$0] } ?? [])
        }
        let across = overlapped.filter { $0 != screen }.map { Area(rect: card.intersection($0)) }
        return [Area(rect: lane(of: card, screens: [screen]))] + across + (close.map { [$0] } ?? [])
    }

    /// A banner's row, from where it comes to rest (`restMargin` from the edge) out to the edge,
    /// which covers it all the way in and out.
    public static func lane(of banner: CGRect, screens: [CGRect]) -> CGRect {
        guard let screen = screens.max(by: { overlapX($0, banner) < overlapX($1, banner) }),
              overlapX(screen, banner) > 0 else { return banner }
        let x = max(screen.minX, min(banner.minX, screen.maxX - banner.width - restMargin))
        return CGRect(x: x, y: banner.minY, width: screen.maxX - x, height: banner.height)
    }
    private static func overlapX(_ s: CGRect, _ b: CGRect) -> CGFloat {
        max(0, min(s.maxX, b.maxX) - max(s.minX, b.minX)) * (b.minY < s.maxY && b.maxY > s.minY ? 1 : 0)
    }

    /// Without Accessibility access the banners can't be located: the area where macOS shows
    /// them, the top-right corner of the display under the menu bar (one banner and a bit).
    public static let fallbackSize = CGSize(width: 376, height: 132)
    public static func fallback(on screen: CGRect, menuBarHeight: CGFloat = 33) -> CGRect {
        CGRect(x: screen.maxX - fallbackSize.width, y: screen.maxY - menuBarHeight - fallbackSize.height,
               width: fallbackSize.width, height: fallbackSize.height)
    }
}
