import Foundation

/// Input and output in AppKit screen coordinates. In particular, the screen to
/// the left of the primary display has negative x coordinates.
enum FloatingPlacement {
    static func frame(size: CGSize, near anchor: CGRect, in visible: CGRect,
                      preferAbove: Bool = false) -> CGRect {
        let gap: CGFloat = 6
        let below = anchor.minY - gap - size.height
        let above = anchor.maxY + gap
        let fitsAbove = above + size.height <= visible.maxY
        let fitsBelow = below >= visible.minY
        let useAbove = preferAbove ? (fitsAbove || !fitsBelow) : (!fitsBelow && fitsAbove)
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
