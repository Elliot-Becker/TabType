import XCTest
@testable import TabTypeKit

final class PredictionEligibilityTests: XCTestCase {
    func testEarlierProseDoesNotTriggerCompletionsOnAFreshLine() {
        for separator in ["\n", "\r", "\r\n", "\u{2028}"] {
            let prior = "The notes from today" + separator
            for line in ["", "x", "… ", "---", "💬 "] {
                XCTAssertFalse(PredictionEligibility.shouldPredict(prior + line))
            }
            XCTAssertTrue(PredictionEligibility.shouldPredict(prior + "I "))
            XCTAssertTrue(PredictionEligibility.shouldPredict(prior + "今天是"))
        }
    }

    func testStaysQuietInsideURLsBeforeTheSlashesAreTyped() {
        for text in ["www.exa", "www.example.com/path", "WWW.EXAMPLE", "https:", "http:", "Hello\twww.exa"] {
            XCTAssertFalse(PredictionEligibility.shouldPredict(text), text)
        }
    }

    func testEmailAddressIsSuppressedImmediatelyAfterAt() {
        for text in ["alice@", "Please contact alex@", "alice@example.com"] {
            XCTAssertFalse(PredictionEligibility.shouldPredict(text), text)
        }
        XCTAssertTrue(PredictionEligibility.shouldPredict("Thanks @alex"))
    }

    func testOrdinaryWritingAndExistingQuietFieldsKeepTheirBehavior() {
        for text in ["We should meet ", "We use HTTP", "Notes:", "Happy", "Hello\nWe "] {
            XCTAssertTrue(PredictionEligibility.shouldPredict(text), text)
        }
        for text in ["", "x", "/", "@", "Hello\n", "https://example.com/pa"] {
            XCTAssertFalse(PredictionEligibility.shouldPredict(text), text)
        }
    }
}
