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

    func testFastAndUnicodeMatchingAgreeOnWholeWordsAndPrefixes() {
        let query = ScreenContextSelector.keywords(typedText: "Trip to Lisbon B2", extra: ["boarding"])
        for line in ["Gate B22", "boarding LISBON Lisbon", "Lisbon: nothing here", "B2 / B21 / B21",
                     "Mia: Boarding at b23", "LISBON-B22", "Trip…", "trip", ""] {
            XCTAssertEqual(ScreenContextSelector.score(line, query),
                           ScreenContextSelector.score(line + " •", query), line)
        }
        XCTAssertGreaterThan(ScreenContextSelector.score("Gate B22", query), 0)
        XCTAssertEqual(ScreenContextSelector.score("Lisbon: nothing here", query), 0)
    }

    func testOldMentionCannotDisplaceNewerCorrectionOnSameTopic() {
        let latest = "Mia: The elevator is broken.\nSam: What should we do now?"
        let screen = "Mia: The elevator is fixed.\n" + latest
        XCTAssertEqual(ScreenContextSelector.select(screen, budget: 62, typedText: "the elevator "), latest)
    }

    func testCorrectionsRequireSameSpeakerAndRestatedSubject() {
        let original = "Mia: The entrance is on the west side."
        let revision = "Mia: Correction: The entrance is on the east side."
        let latest = "Sam: Can you confirm?"
        let input = [original, revision, latest].joined(separator: "\n")
        XCTAssertEqual(ScreenContextSelector.select(input, budget: input.count - 1, typedText: "The entrance is "),
                       revision + "\n" + latest)
        for text in [
            original + "\nSam: Correction. The entrance is on the east side.",
            original + "\nMia: Correction. The date is next week.",
            original + "\nMia: The entrance is on the east side.",
            original + " Use the stairs.\n" + revision,
            original + "\n" + latest + "\n" + revision
        ] {
            XCTAssertEqual(ScreenContextSelector.removingSupersededTurns(text), text)
        }
    }

    func testDocumentFieldLabelCanSupplyTheKeyword() {
        let fact = "Destination: Lisbon"
        let screen = ([fact] + recent).joined(separator: "\n")
        let selected = ScreenContextSelector.select(screen, budget: 64, typedText: "My destination ",
                                                    nearestFirst: [3, 2, 1, 0])
        XCTAssertTrue(selected.hasPrefix(fact))
        XCTAssertTrue(selected.hasSuffix("Sam: Let me know."))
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
