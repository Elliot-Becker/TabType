import XCTest
@testable import TabTypeKit

final class LearnedPhraseTests: XCTestCase {
    private let hint = RetrievalHint(text: "at the venue tonight", matchedCharacters: 23, support: 2,
                                     agreement: 1, origin: .conversation, unanimousWords: 3)

    private func model(_ words: [(String, Double)], context: Bool = false) -> CompletionResult {
        let scores = words.map { WordScore(text: $0.0, probability: $0.1, matchedContext: context) }
        return CompletionResult(text: scores.map(\.text).joined(), confidence: scores[0].probability,
                                words: scores, alternatives: [], predictedTrailingSpace: false,
                                promptTokens: 5, generatedTokens: words.count)
    }

    func testUnanimousWritingWinsAtAWeakDisagreementOnly() {
        let generic = model([("in", 0.3), (" town", 0.9)])
        XCTAssertEqual(hint.preferredText(over: generic, threshold: 0.25, maxWords: 4, inConversation: true),
                       "at the venue")
        let partial = model([("at", 0.99), (" the", 0.8), (" office", 0.18)])
        XCTAssertEqual(hint.preferredText(over: partial, threshold: 0.1, maxWords: 4, inConversation: true),
                       "at the venue")
        let confident = model([("at", 0.99), (" the", 0.8), (" office", 0.5)])
        XCTAssertNil(hint.preferredText(over: confident, threshold: 0.1, maxWords: 4, inConversation: true))
        let supported = model([("Windsor", 0.28), (" Park", 0.8)], context: true)
        XCTAssertNil(hint.preferredText(over: supported, threshold: 0.1, maxWords: 4, inConversation: true))
    }

    func testPreservesMatchingPrefixesAndUserLength() {
        let prefix = model([("At", 0.31), (" the", 0.2)])
        XCTAssertNil(hint.preferredText(over: prefix, threshold: 0.2, maxWords: 4, inConversation: true))
        let generic = model([("in", 0.3)])
        XCTAssertNil(hint.preferredText(over: generic, threshold: 0, maxWords: 4, inConversation: true))
        XCTAssertNil(hint.preferredText(over: generic, threshold: 0.2, maxWords: 1, inConversation: true))
        XCTAssertEqual(hint.preferredText(over: generic, threshold: 0.2, maxWords: 2, inConversation: true), "at the")
        XCTAssertEqual(hint.preferredText(over: generic, threshold: 0.4, maxWords: 1, inConversation: true), "at")
    }

    func testNoOverrideFromAnotherScopeOrMixedEvidence() {
        let generic = model([("in", 0.3)])
        var appHint = hint
        appHint.origin = .app
        XCTAssertNil(appHint.preferredText(over: generic, threshold: 0.2, maxWords: 4, inConversation: true))
        XCTAssertEqual(appHint.preferredText(over: generic, threshold: 0.2, maxWords: 4, inConversation: false),
                       "at the venue")
        appHint.agreement = 0.75
        XCTAssertNil(appHint.preferredText(over: generic, threshold: 0.2, maxWords: 4, inConversation: false))
        appHint.agreement = 1
        appHint.support = 1
        XCTAssertNil(appHint.preferredText(over: generic, threshold: 0.2, maxWords: 4, inConversation: false))
    }
}
