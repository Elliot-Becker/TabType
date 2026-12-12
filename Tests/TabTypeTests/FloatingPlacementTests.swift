import XCTest
@testable import TabType

final class FloatingPlacementTests: XCTestCase {
    private let screen = CGRect(x: -1432, y: 40, width: 1424, height: 810)
    private let size = CGSize(width: 300, height: 38)

    func testPreviewFollowsCaretOnSecondaryScreen() {
        let caret = CGRect(x: -800, y: 410, width: 0, height: 18)
        let preview = FloatingPlacement.frame(size: size, near: caret, in: screen)
        XCTAssertEqual(preview.minX, caret.minX)
        XCTAssertEqual(preview.maxY, caret.minY - 6)
        let bubble = FloatingPlacement.frame(size: size, near: caret, in: screen, preferAbove: true)
        XCTAssertEqual(bubble.minY, caret.maxY + 6)
    }

    func testPreviewFlipsAndStaysInsideTheVisibleScreen() {
        let low = CGRect(x: -30, y: 45, width: 1, height: 14)
        let preview = FloatingPlacement.frame(size: size, near: low, in: screen)
        XCTAssertTrue(screen.contains(preview))
        XCTAssertEqual(preview.minY, low.maxY + 6)
        XCTAssertEqual(preview.maxX, screen.maxX)
        let high = CGRect(x: -1436, y: 830, width: 1, height: 16)
        let bubble = FloatingPlacement.frame(size: size, near: high, in: screen, preferAbove: true)
        XCTAssertEqual(bubble.maxY, high.minY - 6)
        XCTAssertTrue(screen.contains(bubble))
    }

    func testVeryLongResultsStayOnScreen() {
        let result = CGRect(x: 500, y: -300, width: 2000, height: 40)
        XCTAssertTrue(screen.contains(FloatingPlacement.clamped(result, in: screen)))
    }
}
