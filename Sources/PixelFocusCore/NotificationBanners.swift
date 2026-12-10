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

    /// Without Accessibility access the banners can't be located: the area where macOS shows
    /// them, the top-right corner of the display under the menu bar (one banner and a bit).
    public static let fallbackSize = CGSize(width: 376, height: 132)
    public static func fallback(on screen: CGRect, menuBarHeight: CGFloat = 33) -> CGRect {
        CGRect(x: screen.maxX - fallbackSize.width, y: screen.maxY - menuBarHeight - fallbackSize.height,
               width: fallbackSize.width, height: fallbackSize.height)
    }
}
