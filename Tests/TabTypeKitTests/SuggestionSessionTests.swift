import XCTest
@testable import TabTypeKit

final class SuggestionSessionTests: XCTestCase {
    private let defaults = SuggestionSession.AcceptOptions()

    func testCorrectionOnlyStopsTheRejectedWordAtItsOriginalPosition() {
        var session = SuggestionSession()
        let timestamp = Date(timeIntervalSince1970: 1_800_000_000)
        let context = String(repeating: "An earlier line 👋🏾. ", count: 15) + "Meet in"
        session.register(" town tonight", isNew: true)
        session.dismiss(before: context, after: ".", now: timestamp)
        XCTAssertNil(session.ghost)
        func result(_ text: String, typed: String = "", after: String = ".", elapsed: Double = 2,
                    requested: Bool = false) -> SuggestionSession.Verdict {
            let input = context + typed
            return session.evaluate(text, requestedInput: input, currentInput: input,
                                    afterCursor: after, onDemand: requested,
                                    now: timestamp.addingTimeInterval(elapsed))
        }
        XCTAssertEqual(result(" town tomorrow"), .corrected)
        XCTAssertEqual(result("wn!", typed: " to"), .corrected)
        XCTAssertEqual(result("town"), .present)
        XCTAssertEqual(result("tal", typed: " to"), .present)
        XCTAssertEqual(result(" town", after: "?"), .present)
        XCTAssertEqual(result(" town", elapsed: 15), .present)
        XCTAssertEqual(result(" town", requested: true), .present)
        XCTAssertEqual(result(" town", typed: " the park"), .present)
    }

    func testOnlyRecentDeletedInsertionsProvideFeedbackAndFieldResetForgetsIt() {
        var session = SuggestionSession()
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let input = "Call after "
        let accepted = "lunch today"
        session.register(accepted, isNew: true)
        let original = session.ghost
        _ = session.accept(whole: true, options: defaults, now: start)
        session.didInsert(accepted, before: input, after: "", now: start)
        let partial = input + "lunch to"
        func suffix() -> SuggestionSession.Verdict {
            session.evaluate("day", requestedInput: partial, currentInput: partial,
                             now: start.addingTimeInterval(5))
        }
        XCTAssertEqual(suffix(), .present)
        session.noteDeletion(now: start.addingTimeInterval(2))
        session.clear()
        XCTAssertEqual(suffix(), .corrected)
        session.resetField()
        XCTAssertEqual(suffix(), .present)
        XCTAssertEqual(session.evaluate(accepted, requestedInput: input, currentInput: input,
                                        now: start.addingTimeInterval(2)), .present)
        session.register(accepted, isNew: true)
        XCTAssertNotEqual(original, session.ghost)
        session.didInsert(accepted, before: input, after: "", now: start)
        session.noteDeletion(now: start.addingTimeInterval(9))
        XCTAssertEqual(session.evaluate("lunch", requestedInput: input, currentInput: input,
                                        now: start.addingTimeInterval(10)), .present)
    }

    func testOnDemandNeverOverridesSelectionOfAProtectedRemainderOrStaleText() {
        var session = SuggestionSession()
        session.register("green tea", isNew: true)
        _ = session.accept(whole: false, options: defaults)
        XCTAssertEqual(session.evaluate("tea", requestedInput: "green", currentInput: "green", onDemand: true), .held)
        session.clear()
        XCTAssertEqual(session.evaluate("tea", requestedInput: "green", currentInput: "blue", onDemand: true),
                       .stale(rekick: true))
    }

    func testDeferredPaintCannotSurviveDismissalAndIdenticalTextReturning() {
        var s = SuggestionSession()
        s.register("ional", isNew: true)
        let pendingPaint = s.ghost
        s.clear()
        s.register("ional", isNew: true)
        XCTAssertNotEqual(pendingPaint, s.ghost, "same letters must not revive a dismissed paint")
    }

    func testNewPlacementOfTheSameRemainderInvalidatesOldPaint() {
        var s = SuggestionSession()
        s.register("at it later", isNew: true)
        _ = s.accept(whole: false, options: defaults)
        let pendingPaint = s.ghost
        s.register(" it later", isNew: false)
        XCTAssertTrue(s.isProtectingRemainder)
        XCTAssertNotEqual(pendingPaint, s.ghost)
    }

    func testRejectedReplacementKeepsTheProtectedPlacementValid() {
        var s = SuggestionSession()
        s.register("at it later", isNew: true)
        _ = s.accept(whole: false, options: defaults)
        let pendingPaint = s.ghost
        XCTAssertFalse(s.register("a different phrase", isNew: true))
        XCTAssertEqual(pendingPaint, s.ghost)
    }

    func testWordSplitHoldsBackSpaceAndPunctuation() {
        typealias S = SuggestionSession
        XCTAssertEqual(S.splitFirstWord("at it later", options: defaults).0, "at")
        XCTAssertEqual(S.splitFirstWord("at it later", options: defaults).1, " it later")
        XCTAssertEqual(S.splitFirstWord("look? then", options: defaults).0, "look")
        XCTAssertEqual(S.splitFirstWord("look? then", options: defaults).1, "? then")
        XCTAssertEqual(S.splitFirstWord(" the dashboard", options: defaults).0, " the")
        let keep = SuggestionSession.AcceptOptions(includeTrailingPunctuation: true, includeTrailingSpace: true)
        XCTAssertEqual(S.splitFirstWord("look? then", options: keep).0, "look? ")
        XCTAssertEqual(S.splitFirstWord("look? then", options: keep).1, "then")
        // A lone punctuation "word" is still accepted.
        XCTAssertEqual(S.splitFirstWord("? ok", options: defaults).0, "?")
    }

    func testTabThroughASuggestionWordByWord() {
        var s = SuggestionSession()
        s.register("at it later", isNew: true)
        XCTAssertEqual(s.accept(whole: false, options: defaults)?.insert, "at")
        XCTAssertEqual(s.text, " it later")
        XCTAssertTrue(s.isProtectingRemainder)
        XCTAssertEqual(s.accept(whole: false, options: defaults)?.insert, " it")
        XCTAssertEqual(s.accept(whole: false, options: defaults)?.insert, " later")
        XCTAssertNil(s.ghost, "exhausted")
        XCTAssertNil(s.accept(whole: false, options: defaults))
    }

    func testRemainderIsNotReplacedByNewPredictions() {
        var s = SuggestionSession()
        s.register("at it later", isNew: true)
        _ = s.accept(whole: false, options: defaults)
        XCTAssertFalse(s.register("something else", isNew: true))
        XCTAssertEqual(s.text, " it later")
        XCTAssertEqual(s.evaluate("something else", requestedInput: "x", currentInput: "x"), .held)
        // A re-present of the remainder itself is fine and keeps it protected.
        XCTAssertTrue(s.register(" it later", isNew: false))
        XCTAssertTrue(s.isProtectingRemainder)
    }

    func testStaleResultsAreDroppedAndRekickedOnlyWhenNotHolding() {
        var s = SuggestionSession()
        XCTAssertEqual(s.evaluate("at", requestedInput: "look ", currentInput: "look a"), .stale(rekick: true))
        s.register("at it", isNew: true)
        _ = s.accept(whole: false, options: defaults)
        XCTAssertEqual(s.evaluate("at", requestedInput: "look ", currentInput: "look at"), .stale(rekick: false))
    }

    func testRepeatOfJustAcceptedTextIsDropped() {
        var s = SuggestionSession()
        let t0 = Date()
        s.register("at", isNew: true)
        _ = s.accept(whole: true, options: defaults, now: t0)
        XCTAssertEqual(s.evaluate(" at", requestedInput: "a", currentInput: "a", now: t0.addingTimeInterval(1)),
                       .repeatOfAccepted)
        XCTAssertEqual(s.evaluate("at", requestedInput: "a", currentInput: "a", now: t0.addingTimeInterval(5)), .present)
    }

    func testTypeThroughShrinksAndKeepsRole() {
        var s = SuggestionSession()
        s.register("at it", isNew: true)
        _ = s.accept(whole: false, options: defaults)   // remainder " it"
        XCTAssertEqual(s.typeThrough(" "), "it")
        XCTAssertTrue(s.isProtectingRemainder)
        XCTAssertNil(s.typeThrough("x"), "a non-matching key clears the ghost")
        XCTAssertNil(s.ghost)
    }

    func testTypingTheWholeGhostClearsIt() {
        var s = SuggestionSession()
        s.register("at", isNew: true)
        XCTAssertNil(s.typeThrough("at"))
        XCTAssertNil(s.ghost)
    }

    func testTypingTheLastVisibleWordDoesNotReserveTabForAnInvisibleSpace() {
        var session = SuggestionSession()
        session.register("can meet ", isNew: true)
        _ = session.accept(whole: false, options: defaults)
        XCTAssertNil(session.typeThrough(" meet"))
        XCTAssertNil(session.ghost)
        XCTAssertFalse(session.isProtectingRemainder)
        XCTAssertEqual(session.evaluate(" ", requestedInput: "can meet", currentInput: "can meet"), .empty)
    }

    func testWordAcceptanceKeepsARequiredSeparatorBeforeExistingText() {
        var session = SuggestionSession()
        session.register("meet ", isNew: true)
        let after = "tomorrow?"
        let accepted = session.accept(whole: false, options: .init(afterCursor: after))
        XCTAssertEqual("Can we " + (accepted?.insert ?? "") + after, "Can we meet tomorrow?")
        XCTAssertNil(session.ghost)
        XCTAssertFalse(SuggestionSession.AcceptOptions(afterCursor: " tomorrow?").includeTrailingSpace)
        XCTAssertFalse(SuggestionSession.AcceptOptions(afterCursor: "?").includeTrailingSpace)
        XCTAssertTrue(SuggestionSession.AcceptOptions(afterCursor: "2027").includeTrailingSpace)
    }

    func testClearReleasesTheHold() {
        var s = SuggestionSession()
        s.register("at it", isNew: true)
        _ = s.accept(whole: false, options: defaults)
        s.clear()
        XCTAssertTrue(s.register("new", isNew: true))
        XCTAssertEqual(s.evaluate("new", requestedInput: "a", currentInput: "a"), .present)
    }
}
