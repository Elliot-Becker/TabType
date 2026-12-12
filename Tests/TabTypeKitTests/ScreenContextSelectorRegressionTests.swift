import XCTest
@testable import TabTypeKit

final class ScreenContextSelectorRegressionTests: XCTestCase {
    private let recent = ["Sam: Try the other entrance.", "Mia: Can you still make it?", "Sam: Let me know."]

    func testExactLastWordAndMixedLetterNumberPrefixesRetrieveDetails() {
        let fact = "Mia: Lisbon flight at B22."
        let screen = ([fact] + recent).joined(separator: "\n")
        for typed in ["Lisbon", "B2", "B22"] {
            let result = ScreenContextSelector.select(screen, budget: 64, typedText: typed)
            XCTAssertTrue(result.hasPrefix(fact), typed)
            XCTAssertTrue(result.hasSuffix("Sam: Let me know."))
            XCTAssertLessThanOrEqual(result.count, 64)
        }
    }

    func testActiveTextOutweighsWindowTitleAndSmartApostrophesMatch() {
        let fact = "Mia: O'Connor’s office is 12A."
        let screen = ([fact, "Ana: Check calendar later."] + recent).joined(separator: "\n")
        let result = ScreenContextSelector.select(screen, budget: 64, typedText: "O’Connor",
                                                  extraQuery: ["Calendar"])
        XCTAssertTrue(result.hasPrefix(fact))
        XCTAssertFalse(result.contains("calendar"))
        XCTAssertTrue(result.hasSuffix("Sam: Let me know."))
    }

    func testStopwordAtCursorDoesNotRetrieveLongerWords() {
        let screen = (["Mia: Theodora is late."] + recent).joined(separator: "\n")
        XCTAssertEqual(ScreenContextSelector.select(screen, budget: 64, typedText: "the"),
                       ScreenContextSelector.newest(screen, budget: 64))
    }

    func testInvalidOrRemovedOCRLinesFallBackToReadingOrder() {
        let screen = recent.joined(separator: "\n")
        for stale in [[1, 2, 0, 3], [1, 5, 0], [1, 1, 0], [-1, 2, 0]] {
            XCTAssertEqual(ScreenContextSelector.select(screen, budget: 32, typedText: "", nearestFirst: stale),
                           "Sam: Let me know.")
        }
    }

    func testExactWholeLineBudgetAndEmptyBudget() {
        let remaining = "B: Room 12A.\nC: Okay."
        let screen = "A: Earlier message.\n" + remaining
        XCTAssertEqual(ScreenContextSelector.newest(screen, budget: remaining.count), remaining)
        for cap in [-1, 0] {
            XCTAssertEqual(ScreenContextSelector.newest(screen, budget: cap), "")
            XCTAssertEqual(ScreenContextSelector.select(screen, budget: cap, typedText: "earlier"), "")
        }
    }
}
