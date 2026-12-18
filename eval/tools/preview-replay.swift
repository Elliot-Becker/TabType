// Replay preview placement against a fixed set of synthetic display geometries.
// swiftc Sources/TabType/UI/FloatingPlacement.swift eval/tools/preview-replay.swift -o /tmp/preview-replay
// For 2.3.1, compile its FloatingPlacement.swift with -D TABTYPE_231.
import Foundation

@main
private enum PreviewReplay {
    static func place(_ size: CGSize, near caret: CGRect, in screen: CGRect) -> CGRect? {
        #if TABTYPE_231
        // This is the call used by the old showBubble path, including its
        // automatic clamping of off-screen anchors into the visible area.
        return FloatingPlacement.frame(size: size, near: caret, in: screen, preferAbove: true)
        #else
        return FloatingPlacement.caretFrame(size: size, near: caret, in: screen)
        #endif
    }

    static func main() {
        // Each case starts after display selection. Exercise both positive
        // and negative origins independently of macOS and attached displays.
        let screens = [
            CGRect(x: 8, y: 30, width: 1344, height: 736),
            CGRect(x: -1432, y: 40, width: 1424, height: 810),
        ]
        let sizes = [CGSize(width: 82, height: 34), CGSize(width: 480, height: 76)]
        var visible = 0, unobstructed = 0, offscreen = 0, suppressed = 0, mirrors = 0, optimal = 0
        for screen in screens {
            // Keep the caret midpoint within the 20 pt tolerance of
            // AccessibilityBridge.isValidCaretRect, outside the usable area.
            let outside = [
                CGPoint(x: screen.minX - 16, y: screen.midY),
                CGPoint(x: screen.maxX + 16, y: screen.midY),
                CGPoint(x: screen.midX, y: screen.minY - 25),
                CGPoint(x: screen.midX, y: screen.maxY + 8),
            ]
            for size in sizes {
                for width: CGFloat in [0, 1] {
                    for x in [screen.minX, screen.midX, screen.maxX - 1] {
                        for y in [screen.minY, screen.midY, screen.maxY - 18] {
                            let caret = CGRect(x: x, y: y, width: width, height: 18)
                            visible += 1
                            if let frame = place(size, near: caret, in: screen), screen.contains(frame),
                               frame.size == size, frame.maxY <= caret.minY || frame.minY >= caret.maxY {
                                unobstructed += 1
                            }
                        }
                    }
                    for point in outside {
                        let caret = CGRect(origin: point, size: CGSize(width: width, height: 18))
                        offscreen += 1
                        if place(size, near: caret, in: screen) == nil { suppressed += 1 }
                    }
                }
                // Neither side has room for a full mirror. The best possible
                // placement overlaps the editor by the minimum number of points.
                for bottom: CGFloat in [4, 12, 24] {
                    for top: CGFloat in [4, 12, 24] where bottom != top {
                        let editor = CGRect(x: screen.minX + 10, y: screen.minY + bottom,
                                            width: screen.width - 20, height: screen.height - bottom - top)
                        let frame = FloatingPlacement.frame(size: size, near: editor, in: screen)
                        mirrors += 1
                        if screen.contains(frame), frame.size == size,
                           frame.intersection(editor).height == size.height - max(bottom, top) {
                            optimal += 1
                        }
                    }
                }
            }
        }
        print("Visible caret previews fully on screen and clear of the line  \(unobstructed)/\(visible)")
        print("Off-screen caret previews suppressed                         \(suppressed)/\(offscreen)")
        print("Text mirrors with the least possible editor overlap           \(optimal)/\(mirrors)")
    }
}
