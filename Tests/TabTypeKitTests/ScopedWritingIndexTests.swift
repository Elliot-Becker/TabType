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

    func testRepeatedNewWordingCanOvertakeACloseVoteWithoutInflatingConfidence() throws {
        let scope = WritingScope(bundleId: slack, conversationID: "team")
        let prefix = "Today's workshop is in "
        let docs = ["Elm Hall", "Elm Hall", "Elm Hall", "oak room", "Oak Room"].enumerated().map { i, place in
            ScopedWritingIndex.Document(text: prefix + place, scope: scope, updated: Date(timeIntervalSince1970: Double(i)))
        }
        let index = ScopedWritingIndex(documents: docs.reversed())
        let hint = try XCTUnwrap(index.continuation(after: prefix, in: scope))
        XCTAssertEqual(hint.text, "Oak Room")
        XCTAssertEqual(hint.support, 2)
        XCTAssertEqual(hint.agreement, 0.4)
        XCTAssertNil(hint.reliableFallback(maxWords: 4))
        XCTAssertEqual(index.continuation(after: prefix, in: scope, maxWords: 1)?.text, "Oak")
    }

    func testSingleExceptionsTiedTimesAndStrongMajoritiesKeepTheVote() {
        let scope = WritingScope(bundleId: "Notes")
        let prefix = "Weekly review is "
        func hint(_ times: [Int?], previousUses: Int) -> String? {
            let docs = times.enumerated().map { i, seconds in
                ScopedWritingIndex.Document(text: prefix + (i < previousUses ? "Monday" : "Tuesday"), scope: scope,
                                            updated: seconds.map { Date(timeIntervalSince1970: Double($0)) })
            }
            return ScopedWritingIndex(documents: docs).continuation(after: prefix, in: scope)?.text
        }
        XCTAssertEqual(hint([1, 2, 3, 4], previousUses: 3), "Monday")
        XCTAssertEqual(hint([1, 2, 3, 4, 5, 6], previousUses: 4), "Monday")
        XCTAssertEqual(hint([1, 2, 3, 4, 4], previousUses: 3), "Monday")
        XCTAssertNil(hint([1, 2, 2, 3], previousUses: 2))
        XCTAssertNil(hint([nil, nil, nil, nil], previousUses: 2))
        XCTAssertEqual(hint([1, 2, 3, 4], previousUses: 2), "Tuesday")
    }

    func testMajorityPhraseNeedsModelConfirmationBeyondTheUnanimousPrefix() throws {
        let scope = WritingScope(bundleId: "Mail")
        let prefix = "Please upload the document"
        let docs = ["archive", "archive", "archive", "inbox", "inbox"].enumerated().map { i, folder in
            ScopedWritingIndex.Document(text: prefix + " to the " + folder, scope: scope,
                                        updated: Date(timeIntervalSince1970: Double(i)))
        }
        let hint = try XCTUnwrap(ScopedWritingIndex(documents: docs).continuation(after: prefix, in: scope))
        XCTAssertEqual(hint.text, " to the inbox")
        XCTAssertEqual(hint.reliableFallback(maxWords: 4), " to the")
        XCTAssertEqual(hint.reliableFallback(maxWords: 1), " to")
        XCTAssertNil(hint.reliableFallback(maxWords: 0))
    }

    func testSmartApostrophesPoolOneVotePerDocumentAndKeepSourceBytes() throws {
        let scope = WritingScope(bundleId: messages, conversationID: "erin")
        let a = ScopedWritingIndex.Document(text: "I'll ask tomorrow. I’ll ask René’s sister.", scope: scope)
        let b = ScopedWritingIndex.Document(text: "I'll ask René’s team.", scope: scope)
        XCTAssertNil(ScopedWritingIndex(documents: [a]).continuation(after: "I'll ask ", in: scope))
        let index = ScopedWritingIndex(documents: [a, b])
        for prefix in ["I'll ask ", "I’ll ask "] {
            let hint = try XCTUnwrap(index.continuation(after: prefix, in: scope))
            XCTAssertEqual(hint.text, "René’s")
            XCTAssertEqual(hint.support, 2)
            XCTAssertEqual(hint.matchedCharacters, prefix.count)
            XCTAssertEqual(index.continuation(after: prefix + "Re", in: scope)?.text, "né’s")
        }
    }

    func testSignOffStopsBeforeNextLineButCanContinueAfterReturn() throws {
        let scope = WritingScope(bundleId: "Mail")
        let prefix = "Thank you again for your he"
        let docs = ["\n", "  \r\n\t", "\u{2028}"].map { separator in
            ScopedWritingIndex.Document(text: prefix + "lp today." + separator + "Kind regards,\nNina", scope: scope)
        }
        let index = ScopedWritingIndex(documents: docs)
        let hint = try XCTUnwrap(index.continuation(after: prefix, in: scope))
        XCTAssertEqual(hint.text, "lp today.")
        XCTAssertEqual(hint.reliableFallback(maxWords: 4), "lp today.")
        XCTAssertEqual(index.continuation(after: "Kind regards,\n", in: scope)?.text, "Nina")
        XCTAssertNil(index.continuation(after: "Kind regards,", in: scope))
    }

    func testMoreSpecificConflictsBlockShorterTailsAndBroaderScopes() {
        let app = WritingScope(bundleId: slack)
        let chat = WritingScope(bundleId: slack, conversationID: "sam")
        let other = WritingScope(bundleId: "Notes")
        let prefix = "On Friday we meet at "
        let suffix = "On Monday we meet at "
        var docs: [ScopedWritingIndex.Document] = [
            .init(text: prefix + "noon", scope: chat),
            .init(text: prefix + "four", scope: chat),
            .init(text: prefix + "nine", scope: app),
            .init(text: prefix + "nine", scope: app)
        ]
        XCTAssertNil(ScopedWritingIndex(documents: docs).continuation(after: prefix, in: chat))
        docs += [
            .init(text: prefix + "eight", scope: app),
            .init(text: prefix + "eight", scope: app),
            .init(text: prefix + "six", scope: app, isLegacy: true),
            .init(text: prefix + "one", scope: other, allowsCrossAppReuse: true)
        ]
        XCTAssertNil(ScopedWritingIndex(documents: docs).continuation(after: prefix, in: app, reuse: .allApps))
        docs += Array(repeating: .init(text: suffix + "seven", scope: app), count: 5)
        let index = ScopedWritingIndex(documents: docs)
        XCTAssertNil(index.continuation(after: prefix, in: app, reuse: .allApps))
        XCTAssertEqual(index.continuation(after: suffix, in: app)?.text, "seven")
    }
}
