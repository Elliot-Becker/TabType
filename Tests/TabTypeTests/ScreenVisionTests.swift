import CoreGraphics
import CoreText
import XCTest
@testable import TabType

/// In-memory Retina window on a display to the left of the main display.
/// No live screen capture, Accessibility permission, or files are involved.
final class ScreenVisionTests: XCTestCase {
    func testVisionReadsTheFocusedColumnWithoutTheSidebarOrDraft() throws {
        let window = CGRect(x: -900, y: 60, width: 900, height: 500)
        let field = CGRect(x: -570, y: 420, width: 510, height: 100)
        let layout = ScreenOCRLayout(window: window, field: field, caret: nil, caretCropped: true)
        let canvas = try XCTUnwrap(CGContext(data: nil, width: 1800, height: 1000,
            bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        canvas.setFillColor(gray: 1, alpha: 1)
        canvas.fill(CGRect(x: 0, y: 0, width: 1800, height: 1000))
        let font = CTFontCreateWithName("Helvetica" as CFString, 42, nil)
        func draw(_ text: String, x: CGFloat, y: CGFloat) {
            let string = NSAttributedString(string: text, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0, alpha: 1),
            ])
            canvas.textPosition = CGPoint(x: x, y: 1000 - y)
            CTLineDraw(CTLineCreateWithAttributedString(string), canvas)
        }
        draw("Use the east entrance.", x: 30, y: 180)
        draw("Please meet by the west entrance.", x: 700, y: 460)
        draw("Draft message in progress.", x: 700, y: 830)

        let image = try XCTUnwrap(canvas.makeImage())
        let reading = try XCTUnwrap(ScreenContextProvider.ocr(image, window: window, layout: layout,
            draft: "", cap: 300, columnar: false))
        let text = reading.text.lowercased()
        XCTAssertTrue(text.contains("west entrance"), text)
        XCTAssertFalse(text.contains("east"), text)
        XCTAssertFalse(text.contains("draft"), text)
    }
}
