import TabTypeKit
import XCTest
import CoreGraphics
import Carbon.HIToolbox
@testable import TabType

final class PredictionPathTests: XCTestCase {
    func testRefreshKeepsOnlyAVerifiedDocumentWordEnding() {
        let text = "Here is the docum"
        var field = ContextReader.Result(input: text, afterCursor: "", focused: nil, window: nil,
                                         hasInput: true, hasAccessibleText: true)
        func keep(_ suffix: String) -> Bool {
            PredictionText.canKeepWordEnding(suffix, before: text, after: "", field: field)
        }
        XCTAssertTrue(keep("ent"))
        XCTAssertTrue(keep("ent."))
        XCTAssertFalse(keep("ent for Friday"))
        XCTAssertFalse(keep(" on"))
        XCTAssertFalse(keep(""))
        field.afterCursor = "ent"
        XCTAssertFalse(keep("ent"))
        field.afterCursor = ""
        field.hasSelection = true
        XCTAssertFalse(keep("ent"))
        field.hasSelection = false
        field.input = "I found the docum"
        XCTAssertFalse(keep("ent"))
        field.input = text
        field.hasAccessibleText = false
        XCTAssertFalse(keep("ent"))
    }

    func testChatNavigationDoesNotTreatTypingOrPastingAsAThreadSwitch() {
        for key in [kVK_ANSI_LeftBracket, kVK_ANSI_RightBracket, kVK_ANSI_N, kVK_ANSI_T] {
            XCTAssertTrue(Engine.isChatNavigation(keyCode: Int64(key), flags: .maskCommand))
            XCTAssertFalse(Engine.isChatNavigation(keyCode: Int64(key), flags: []))
        }
        XCTAssertTrue(Engine.isChatNavigation(keyCode: Int64(kVK_Tab), flags: [.maskControl, .maskShift]))
        XCTAssertTrue(Engine.isChatNavigation(keyCode: Int64(kVK_ANSI_O), flags: [.maskCommand, .maskShift]))
        XCTAssertFalse(Engine.isChatNavigation(keyCode: Int64(kVK_Tab), flags: []))
        XCTAssertFalse(Engine.isChatNavigation(keyCode: Int64(kVK_ANSI_V), flags: .maskCommand))
        XCTAssertFalse(Engine.isChatNavigation(keyCode: Int64(kVK_LeftArrow), flags: .maskCommand))
    }

    func testRightContextOverlapPreservesOneSpaceAndOnlyWholeWords() {
        XCTAssertEqual(PredictionText.trimSuffixOverlap("ship it on Friday ", afterCursor: " on Friday as planned"), "ship it")
        XCTAssertEqual(PredictionText.trimSuffixOverlap("meet with Sam", afterCursor: "Samuel is coming"), "meet with Sam")
        XCTAssertEqual(PredictionText.trimSuffixOverlap("the chatroom", afterCursor: "room number"), "the chatroom")
        XCTAssertEqual(PredictionText.insertion("meet", before: "Can we ", after: "tomorrow?"), "meet ")
        XCTAssertTrue(PredictionText.splitsWord(before: "we recomm", after: "end this"))
    }

    func testUnrelatedScreenDoesNotExemptTheWordFromTypoChecking() {
        XCTAssertTrue(PredictionText.partialMayBeTypo("recie", input: "please recie", screen: "Project updates today"))
        XCTAssertFalse(PredictionText.partialMayBeTypo("kube", input: "try kube", screen: "Run kubectl to check"))
    }

    func testTypeAheadReuseRequiresTheSameRightTextAndContext() {
        let old = CompletionRequest(beforeCursor: "I'll send ", afterCursor: "later", screenContext: "Deadline Monday",
                                    screenRevision: 1, maxWords: 4)
        var new = old
        new.beforeCursor += "it"
        XCTAssertTrue(new.extends(old))
        new.afterCursor = "now"
        XCTAssertFalse(new.extends(old))
        new.afterCursor = old.afterCursor
        new.screenRevision = 2
        XCTAssertFalse(new.extends(old))
        new.screenRevision = old.screenRevision
        new.writingScope = WritingScope(bundleId: "messages", conversationID: "new-recipient")
        XCTAssertFalse(new.extends(old))
    }

    func testWritingSampleKeepsTheEditedPortionOfAnExistingDraft() {
        let before = "Hi Kai,\nThe old plan was at nine.\nThanks!"
        let after = "Hi Kai,\nI'll call after the appointment.\nThanks!"
        XCTAssertEqual(WritingSample.addedText(from: before, to: after), "I'll call after the appointment")
        XCTAssertEqual(WritingSample.addedText(from: before, to: before), "")
        XCTAssertEqual(WritingSample.addedText(from: "👋🏽 Hello", to: "👋🏽 Hello there"), " there")
    }

    @MainActor
    func testLearningOverrideFollowsTheMostSpecificWritingSurface() async {
        let previous = AppPolicyStore.userOverrides
        defer { AppPolicyStore.userOverrides = previous }
        var application = AppOverride()
        application.learnFromWriting = true
        var website = AppOverride()
        website.learnFromWriting = false
        AppPolicyStore.userOverrides = ["com.apple.Safari": application, "domain:writer.example": website]
        XCTAssertEqual(AppPolicyStore.policy(forBundleId: "com.apple.Safari", host: "writer.example").learnFromWriting, false)
        XCTAssertEqual(AppPolicyStore.policy(forBundleId: "com.apple.Safari", host: "other.example").learnFromWriting, true)
    }

    @MainActor
    func testDisablingTranscriptReadingKeepsConversationIsolation() async {
        let previous = AppPolicyStore.userOverrides
        defer { AppPolicyStore.userOverrides = previous }
        var messages = AppOverride()
        messages.readConversation = false
        AppPolicyStore.userOverrides = ["com.apple.MobileSMS": messages, "com.apple.Safari": messages]
        for policy in [AppPolicyStore.policy(forBundleId: "com.apple.MobileSMS"),
                       AppPolicyStore.policy(forBundleId: "com.apple.Safari", host: "app.slack.com")] {
            XCTAssertFalse(policy.transcriptViaAX)
            XCTAssertTrue(policy.isConversationApp)
        }
    }
}
