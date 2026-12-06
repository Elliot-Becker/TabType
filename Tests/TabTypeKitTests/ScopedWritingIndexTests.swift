import XCTest
@testable import TabTypeKit

final class ScopedWritingIndexTests: XCTestCase {
    private let messages = "com.apple.MobileSMS"
    private let slack = "com.tinyspeck.slackmacgap"

    func testConversationPhrasesStayInTheirConversationAndApp() throws {
        let alex = WritingScope(bundleId: messages, conversationID: "alex")
        let taylor = WritingScope(bundleId: messages, conversationID: "taylor")
        let slackAlex = WritingScope(bundleId: slack, conversationID: "alex")
        let index = ScopedWritingIndex(documents: [
            .init(text: "I can pick up the kids at four.", scope: alex),
            .init(text: "I can pick up the order at lunch.", scope: taylor),
            .init(text: "I can pick up the incident review tomorrow.", scope: slackAlex),
        ])
        let typed = "I can pick up the "
        let matching = try XCTUnwrap(index.continuation(after: typed, in: alex))
        XCTAssertTrue(matching.text.hasPrefix("kids"))
        XCTAssertEqual(matching.origin, .conversation)
        XCTAssertTrue(try XCTUnwrap(index.continuation(after: typed, in: taylor)).text.hasPrefix("order"))
        XCTAssertTrue(try XCTUnwrap(index.continuation(after: typed, in: slackAlex)).text.hasPrefix("incident"))
        XCTAssertNil(index.continuation(after: typed, in: WritingScope(bundleId: messages, conversationID: "drew")))
        XCTAssertNil(index.continuation(after: typed, in: WritingScope(bundleId: messages, isConversation: true)))
    }

    func testConversationFallbackUsesOnlyRepeatedExplicitAppEvidence() throws {
        let app = WritingScope(bundleId: messages)
        let taylor = WritingScope(bundleId: messages, conversationID: "taylor")
        let index = ScopedWritingIndex(documents: [
            .init(text: "Thank you for letting me know about the tests.", scope: app),
            .init(text: "Thank you for letting me know about the schedule.", scope: app),
            .init(text: "Thank you for letting me know about the party.", scope: app, isLegacy: true),
            .init(text: "Thank you for letting me know about the trip.", scope: taylor),
        ])
        let unknown = WritingScope(bundleId: messages, isConversation: true)
        let hint = try XCTUnwrap(index.continuation(after: "Thank you for letting me know ", in: unknown))
        XCTAssertEqual(hint.text, "about the")
        XCTAssertEqual(hint.support, 2)
        // Explicit app variants disagree at this boundary. Backing off to a
        // shorter typed tail cannot make that next-word vote a majority.
        XCTAssertNil(index.continuation(after: "Thank you for letting me know about the ", in: unknown))
        XCTAssertEqual(hint.origin, .app)
    }

    func testWebsiteHistoryDoesNotFallBackToAnotherWebsiteOrBrowser() {
        let site = WritingScope(bundleId: "com.apple.Safari", host: "writer.example")
        let index = ScopedWritingIndex(documents: [
            .init(text: "My standard sign-off is Kind regards.", scope: site),
            .init(text: "The archived example is Very truly yours.", scope: WritingScope(bundleId: "com.apple.Safari"),
                  isLegacy: true),
        ])
        XCTAssertNotNil(index.continuation(after: "My standard sign-off is ", in: site))
        XCTAssertNil(index.continuation(after: "My standard sign-off is ",
                                        in: WritingScope(bundleId: site.bundleId, host: "mail.example")))
        XCTAssertNil(index.continuation(after: "My standard sign-off is ", in: WritingScope(bundleId: site.bundleId)))
        XCTAssertNil(index.continuation(after: "The archived example is ", in: site))
    }

    func testPhraseRankingOnlyExtendsWhatIndependentDocumentsAgreeOn() throws {
        let scope = WritingScope(bundleId: slack, conversationID: "alex")
        let index = ScopedWritingIndex(documents: [
            .init(text: "I can follow up After Lunch on Friday.", scope: scope, updated: Date(timeIntervalSince1970: 20)),
            .init(text: "I can follow up after lunch next week.", scope: scope, updated: Date(timeIntervalSince1970: 10)),
            .init(text: "I can follow up tomorrow or I can follow up tomorrow morning.", scope: scope),
        ])
        let hint = try XCTUnwrap(index.continuation(after: "I can follow up ", in: scope))
        XCTAssertEqual(hint.text, "After Lunch")
        XCTAssertEqual(hint.support, 2)
        XCTAssertEqual(hint.agreement, 2.0 / 3.0, accuracy: 0.001)
    }

    func testShortConversationTailNeedsIndependentAgreement() throws {
        let scope = WritingScope(bundleId: messages, conversationID: "alex")
        let a = ScopedWritingIndex.Document(text: "Hey can you call later? Hey can you call tomorrow?", scope: scope)
        let b = ScopedWritingIndex.Document(text: "Hey can you send that again?", scope: scope)
        XCTAssertNil(ScopedWritingIndex(documents: [a]).continuation(after: "Hey can ", in: scope))
        let hint = try XCTUnwrap(ScopedWritingIndex(documents: [a, b]).continuation(after: "Hey can ", in: scope))
        XCTAssertEqual(hint.text, "you")
        XCTAssertEqual(hint.support, 2)
    }

    func testLegacyHistoryRemainsUsefulOnlyOnSafeFallbacks() throws {
        let notes = WritingScope(bundleId: "com.apple.Notes")
        let messagesApp = WritingScope(bundleId: messages)
        let imported = WritingScope(bundleId: "imported")
        let index = ScopedWritingIndex(documents: [
            .init(text: "Remember to schedule the next review.", scope: notes, isLegacy: true),
            .init(text: "Remember to schedule the confidential visit.", scope: messagesApp, isLegacy: true),
            .init(text: "My regular weekly planning habit is tracking estimates on Monday.", scope: imported, isLegacy: true),
            .init(text: "My regular weekly planning habit is tracking estimates in the book.", scope: imported, isLegacy: true),
        ])
        let oldApp = try XCTUnwrap(index.continuation(after: "Remember to schedule the ", in: notes))
        XCTAssertTrue(oldApp.text.hasPrefix("next review"))
        XCTAssertEqual(oldApp.origin, .legacy)
        XCTAssertNil(index.continuation(after: "My regular weekly planning habit is ", in: notes))
        let anonymous = try XCTUnwrap(index.continuation(after: "My regular weekly planning habit is ", in: notes, reuse: .allApps))
        XCTAssertEqual(anonymous.text, "tracking")
        XCTAssertEqual(anonymous.origin, .legacy)
        let scoped = WritingScope(bundleId: messages, conversationID: "alex")
        XCTAssertNil(index.continuation(after: "Remember to schedule the ", in: scoped))
        XCTAssertNil(index.continuation(after: "My regular weekly planning habit is ", in: scoped, reuse: .allApps))
    }

    func testAllAppsSharesOnlyEligibleSourcesAndKeepsChatsBound() throws {
        let notes = WritingScope(bundleId: "com.apple.Notes")
        let chat = WritingScope(bundleId: messages, conversationID: "alex")
        let other = WritingScope(bundleId: "other")
        let index = ScopedWritingIndex(documents: [
            .init(text: "My planning notes usually begin on Friday.", scope: notes, allowsCrossAppReuse: true),
            .init(text: "Our private conversation is about the test appointment.", scope: chat, allowsCrossAppReuse: true),
            .init(text: "This private website has its own wording.", scope: WritingScope(bundleId: "browser", host: "example.com")),
        ])
        XCTAssertNotNil(index.continuation(after: "My planning notes usually ", in: other, reuse: .allApps))
        XCTAssertNil(index.continuation(after: "My planning notes usually ", in: other))
        XCTAssertNil(index.continuation(after: "My planning notes usually ", in: chat, reuse: .allApps))
        XCTAssertNil(index.continuation(after: "Our private conversation is about ", in: other, reuse: .allApps))
        XCTAssertNil(index.continuation(after: "This private website has ", in: other, reuse: .allApps))
        XCTAssertEqual(index.continuation(after: "Our private conversation is about ", in: chat)?.origin, .conversation)
    }

    func testDirectFallbackRequiresLongUnanimousScopedEvidenceAndRespectsLength() {
        var hint = RetrievalHint(text: " after dinner tonight", matchedCharacters: 21, support: 2,
                                 agreement: 1, origin: .conversation)
        XCTAssertEqual(hint.reliableFallback(maxWords: 2), " after dinner")
        hint.origin = .app
        XCTAssertNil(hint.reliableFallback(maxWords: 2))
        hint.matchedCharacters = 22
        XCTAssertEqual(hint.reliableFallback(maxWords: 1), " after")
        hint.agreement = 2.0 / 3.0
        XCTAssertNil(hint.reliableFallback(maxWords: 2))
        hint.agreement = 1
        hint.origin = .legacy
        XCTAssertNil(hint.reliableFallback(maxWords: 2))
    }
}
