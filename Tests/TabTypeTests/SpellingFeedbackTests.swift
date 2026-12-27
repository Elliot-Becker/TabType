import Foundation
import TabTypeKit
import XCTest
@testable import TabType

final class SpellingFeedbackTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let firstChat = WritingScope(bundleId: "com.apple.MobileSMS", conversationID: "messages:id:1")
    private let pair = SpellingChange(original: "Otay", corrected: "Okay")

    func testShortWordCorrectionMatchesTheAcceptedEnding() throws {
        var index = SymSpell()
        index.load(contents: "okay 15368116\nstay 80694073")
        XCTAssertEqual(index.bestSuggestion("Otay"), "okay")
        let plan = try XCTUnwrap(SpellChecker.acceptanceEdit(before: "Ota", insert: "y!", after: "", index: index))
        XCTAssertEqual(plan.change, pair)
        XCTAssertEqual(SpellChecker.joinedWord(before: "Ota", insert: "y!"), pair.original)
        XCTAssertNil(SpellChecker.acceptanceEdit(before: "Ota", insert: "x!", after: "", index: index))
    }

    func testUndoRestoresOnlySpellingAndKeepsAcceptedPhrase() throws {
        var index = SymSpell()
        index.load(contents: "different 179794224")
        let plan = try XCTUnwrap(SpellChecker.acceptanceEdit(before: "👋 dffr", insert: "ent, I think.",
                                                            after: " more", index: index))
        let before = "👋 different, I think."
        let edit = SpellingUndo(change: plan.change, trailing: ", I think.", left: "👋 ", after: " more",
                                caret: before.utf16.count, created: now)
        XCTAssertTrue(edit.matches(before: before, after: " more", selection: NSRange(location: before.utf16.count, length: 0), now: now))
        XCTAssertEqual(edit.replacement, "dffrent, I think.")
        let restored = edit.left + edit.replacement
        XCTAssertTrue(edit.matches(before: restored, after: " more", selection: NSRange(location: restored.utf16.count, length: 0),
                                   now: now, restored: true))
    }

    func testBackspaceRequiresExactHostStateAndExpires() {
        let edit = SpellingUndo(change: pair, trailing: " ", left: "Hey ", after: "there", caret: 9, created: now)
        let caret = NSRange(location: 9, length: 0)
        XCTAssertEqual(edit.replacement, "Otay ")
        XCTAssertTrue(edit.matches(before: "Hey Okay ", after: "there", selection: caret, now: now))
        XCTAssertFalse(edit.matches(before: "Hey Okay ", after: "there", selection: nil, now: now))
        XCTAssertFalse(edit.matches(before: "Hey Okay ", after: "there", selection: NSRange(location: 8, length: 0), now: now))
        XCTAssertFalse(edit.matches(before: "Hey Okay ", after: "there", selection: NSRange(location: 9, length: 1), now: now))
        XCTAssertFalse(edit.matches(before: "Hey Okay ", after: "there", selection: caret, now: now.addingTimeInterval(5)))
        XCTAssertFalse(edit.matches(before: "Hey Okay ", after: "other", selection: caret, now: now))
        XCTAssertFalse(edit.matches(before: "Bye Okay ", after: "there", selection: caret, now: now))
        XCTAssertFalse(edit.matches(before: "Hey Okay ", after: "there", selection: caret, now: now, restored: true))
    }

    func testLearnsOnlyAfterTwoMatchingRejectionsInTheSameConversation() throws {
        let other = WritingScope(bundleId: firstChat.bundleId, conversationID: "messages:id:2")
        var memory = SpellingMemory()
        memory.reject(pair, scope: firstChat, language: "en", now: now)
        memory.reject(pair, scope: other, language: "en", now: now)
        XCTAssertFalse(memory.preferences(scope: firstChat, language: "en", since: now).protects("Otay"))
        memory.reject(pair, scope: firstChat, language: "en", now: now)
        let saved = try JSONDecoder().decode(SpellingMemory.self, from: JSONEncoder().encode(memory))
        let choices = saved.preferences(scope: firstChat, language: "en", since: now)
        XCTAssertTrue(choices.protects("otay"))
        XCTAssertFalse(choices.protects("Okay"))
        XCTAssertEqual(choices.suggestion(before: "O", raw: "kay!"), "tay!")
        XCTAssertEqual(choices.suggestion(before: "Ota", raw: nil), "y")
        XCTAssertEqual(choices.suggestion(before: "Hmm,", raw: " Okay then."), " Otay then.")
        XCTAssertEqual(choices.suggestion(before: "Okay", raw: " then."), " then.")
        XCTAssertEqual(choices.suggestion(before: "@O", raw: "kay"), "kay")
        for scope in [other, WritingScope(bundleId: firstChat.bundleId), WritingScope(bundleId: firstChat.bundleId, isConversation: true),
                      WritingScope(bundleId: "other", conversationID: firstChat.conversationID)] {
            XCTAssertEqual(saved.preferences(scope: scope, language: "en", since: now).suggestion(before: "O", raw: "kay"), "kay")
        }
        XCTAssertFalse(saved.preferences(scope: firstChat, language: "de", since: now).protects("Otay"))
        XCTAssertFalse(saved.preferences(scope: firstChat, language: "en", since: now.addingTimeInterval(1)).protects("Otay"))
    }

    func testUnknownConversationAndNonWordsNeverLearn() {
        var memory = SpellingMemory()
        memory.reject(pair, scope: WritingScope(bundleId: firstChat.bundleId, isConversation: true), language: "en", now: now)
        memory.reject(SpellingChange(original: "id_123", corrected: "Okay"), scope: firstChat, language: "en", now: now)
        XCTAssertTrue(memory.entries.isEmpty)
    }

    func testLabelsCannotSelectPersistentSpellingPreferences() {
        func identity(_ id: String?) -> ConversationIdentity? {
            ConversationIdentity.resolve(bundleId: firstChat.bundleId, pageURL: nil, composerLabels: ["iMessage"],
                windowTitle: "Morgan", selectedMessagesTitle: "Morgan", selectedMessagesIdentifier: id)
        }
        XCTAssertEqual(identity(nil)?.hasStableIdentifier, false)
        XCTAssertEqual(identity("iMessage;-;+15550123456")?.hasStableIdentifier, true)
        XCTAssertNotEqual(identity("iMessage;-;+15550123456"), identity("iMessage;-;+15550123457"))
    }
}
