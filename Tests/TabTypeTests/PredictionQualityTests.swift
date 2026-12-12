import XCTest
@testable import TabType

final class PredictionQualityTests: XCTestCase {
    func testPunctuationOnAPredictionDoesNotRepeatExistingWords() {
        XCTAssertEqual(PredictionText.insertion("meet on Friday.", before: "Can we ", after: " on Friday?"), "meet")
        XCTAssertEqual(PredictionText.insertion("send the draft!", before: "I can ", after: "the draft tonight"), "send ")
        XCTAssertEqual(PredictionText.insertion("tomorrow.", before: "See you ", after: "tomorrow!"), "")
    }

    func testPunctuationAndPartialWordsWithoutAFullOverlapRemainIntact() {
        XCTAssertEqual(PredictionText.insertion("send the draft.", before: "Let's ", after: " the drafter"), "send the draft.")
        XCTAssertEqual(PredictionText.insertion("the chatroom.", before: "Use ", after: " room 2"), "the chatroom.")
        XCTAssertEqual(PredictionText.insertion("the plan.", before: "Check ", after: "\nthe plan"), "the plan.")
        XCTAssertEqual(PredictionText.insertion("it's ready!", before: "I think ", after: " Can we ship?"), "it's ready!")
    }
}
