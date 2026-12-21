import Foundation

/// Input and output in AppKit screen coordinates. In particular, the screen to
/// the left of the primary display has negative x coordinates.
enum FloatingPlacement {
    /// A caret can be zero points wide. Validate its midpoint instead of
    /// intersecting rectangles, which would reject real insertion points.
    /// Don't pin a scrolled-away suggestion to an unrelated screen edge.
    static func caretFrame(size: CGSize, near caret: CGRect, in visible: CGRect) -> CGRect? {
        guard caret.height > 0, size.width > 0, size.height > 0,
              size.width <= visible.width, size.height <= visible.height,
              visible.insetBy(dx: -8, dy: -8).contains(CGPoint(x: caret.midX, y: caret.midY)) else { return nil }
        let result = frame(size: size, near: caret, in: visible, preferAbove: true)
        guard result.maxY <= caret.minY || result.minY >= caret.maxY else { return nil }
        return result
    }

    static func frame(size: CGSize, near anchor: CGRect, in visible: CGRect,
                      preferAbove: Bool = false) -> CGRect {
        let gap: CGFloat = 6
        let below = anchor.minY - gap - size.height
        let above = anchor.maxY + gap
        let fitsAbove = above + size.height <= visible.maxY
        let fitsBelow = below >= visible.minY
        let useAbove: Bool
        if !fitsAbove && !fitsBelow {
            // A large editor can take up almost the entire screen. Leave as
            // much of it visible as possible when placing its text mirror.
            useAbove = visible.maxY - anchor.maxY > anchor.minY - visible.minY
        } else {
            useAbove = preferAbove ? fitsAbove : !fitsBelow
        }
        return clamped(CGRect(origin: CGPoint(x: anchor.minX, y: useAbove ? above : below),
                              size: size), in: visible)
    }

    static func clamped(_ frame: CGRect, in visible: CGRect) -> CGRect {
        let width = min(frame.width, visible.width)
        let height = min(frame.height, visible.height)
        return CGRect(x: min(max(frame.minX, visible.minX), visible.maxX - width),
                      y: min(max(frame.minY, visible.minY), visible.maxY - height),
                      width: width, height: height)
    }
}
