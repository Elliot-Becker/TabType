import AppKit

extension NSScreen {
    /// Height of the primary screen (the one whose frame origin is (0,0)). Used to
    /// convert between Quartz/AX global coordinates (top-left origin) and AppKit
    /// global coordinates (bottom-left origin).
    static var primaryHeight: CGFloat {
        (screens.first { $0.frame.origin == .zero } ?? screens.first ?? main)?.frame.height ?? 0
    }
}

extension NSScreen {
    /// Resolve the display from the field, since the nonactivating panel doesn't
    /// necessarily live on the display with the user's main window.
    static func typingArea(for rect: CGRect?) -> (anchor: CGRect?, visible: CGRect) {
        let anchor = rect.map {
            CGRect(x: $0.minX, y: primaryHeight - $0.maxY, width: $0.width, height: $0.height)
        }
        let display = anchor.flatMap { box in
            screens.first { $0.frame.contains(CGPoint(x: box.midX, y: box.midY)) }
        } ?? main ?? screens.first
        let visible = display?.visibleFrame ?? CGRect(x: 0, y: 0, width: 800, height: 600)
        return (anchor, visible.insetBy(dx: 8, dy: 8))
    }
}
