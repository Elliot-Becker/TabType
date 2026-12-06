import Foundation
import XCTest
@testable import TabType

final class ConversationIdentityTests: XCTestCase {
    private let messages = "com.apple.MobileSMS"
    private let slack = "com.tinyspeck.slackmacgap"
    private let browser = "com.apple.Safari"

    func testSlackRouteUsesWorkspaceAndConversationIdentityWithoutQueryData() {
        let path = "https://app.slack.com/client/T12345678/D12345678"
        let original = ConversationIdentity.routeIdentity(bundleId: slack, pageURL: URL(string: path))
        XCTAssertEqual(original?.key, "slack:route:T12345678:D12345678")
        XCTAssertEqual(original, ConversationIdentity.routeIdentity(bundleId: browser,
            pageURL: URL(string: path + "?draft=some-text#unread")))
        XCTAssertNotEqual(original, ConversationIdentity.routeIdentity(bundleId: slack,
            pageURL: URL(string: "https://app.slack.com/client/T98765432/D12345678")))
        XCTAssertNotEqual(original, ConversationIdentity.routeIdentity(bundleId: slack,
            pageURL: URL(string: "https://app.slack.com/client/T12345678/D98765432")))
        XCTAssertNil(ConversationIdentity.routeIdentity(bundleId: browser,
            pageURL: URL(string: "https://app.slack.com.example.com/client/T12345678/D12345678")))
        XCTAssertNil(ConversationIdentity.resolve(bundleId: browser, pageURL: URL(string: path),
            composerLabels: ["Search…"], windowTitle: "Slack"))
        XCTAssertNil(ConversationIdentity.resolve(bundleId: browser, pageURL: URL(string: path),
            composerLabels: ["To:"], windowTitle: "Slack"))
        XCTAssertEqual(original, ConversationIdentity.resolve(bundleId: browser, pageURL: URL(string: path),
            composerLabels: ["Message Alex"], windowTitle: "Slack"))
    }

    func testSlackLabelsRequireWorkspaceAndAgreement() {
        let first = ConversationIdentity.resolve(bundleId: slack, pageURL: nil,
            composerLabels: ["Message #design"], windowTitle: "(2) #design (Channel) - Acme - Slack")
        let second = ConversationIdentity.resolve(bundleId: slack, pageURL: nil,
            composerLabels: ["Message #design"], windowTitle: "#design — Globex — Slack")
        XCTAssertEqual(first?.recipient, "#design")
        XCTAssertNotEqual(first?.key, second?.key)
        XCTAssertNil(ConversationIdentity.resolve(bundleId: slack, pageURL: nil,
            composerLabels: ["Message Alex"], windowTitle: "Slack"))
        XCTAssertNil(ConversationIdentity.resolve(bundleId: slack, pageURL: nil,
            composerLabels: ["Message Alex"], windowTitle: "Taylor — Acme — Slack"))
    }

    func testMessagesReusedWindowFollowsTheSelectedConversation() {
        func identity(_ label: String) -> ConversationIdentity? {
            ConversationIdentity.resolve(bundleId: messages, pageURL: nil,
                composerLabels: ["iMessage"], windowTitle: "Messages", selectedMessagesTitle: label)
        }
        XCTAssertEqual(identity("Morgan")?.recipient, "Morgan")
        XCTAssertNotEqual(identity("Morgan")?.key, identity("Taylor")?.key)
        XCTAssertEqual(identity("Morgan")?.key, identity("MORGAN")?.key)
        XCTAssertNil(ConversationIdentity.resolve(bundleId: messages, pageURL: nil,
            composerLabels: ["iMessage"], windowTitle: "New Message — Messages", selectedMessagesTitle: "Morgan"))
        XCTAssertNil(ConversationIdentity.resolve(bundleId: messages, pageURL: nil,
            composerLabels: ["iMessage"], windowTitle: "Nachrichten", appName: "Nachrichten"))
        XCTAssertNil(ConversationIdentity.resolve(bundleId: messages, pageURL: nil,
            composerLabels: ["Message to Jordan"], windowTitle: "Messages", selectedMessagesTitle: "Taylor"))
        XCTAssertTrue(ConversationIdentity.isNavigationField(["Search Messages"]))
    }

    func testMessagesPrefersDistinctIDsWhenContactsShareADisplayName() {
        func withIdentifier(_ identifier: String) -> ConversationIdentity? {
            ConversationIdentity.resolve(bundleId: messages, pageURL: nil,
                composerLabels: ["iMessage"], windowTitle: "Alex Kim", selectedMessagesTitle: "Alex Kim",
                selectedMessagesIdentifier: identifier)
        }
        let first = withIdentifier("iMessage;-;+15550123456")
        let second = withIdentifier("iMessage;-;+15550123457")
        XCTAssertEqual(first?.recipient, second?.recipient)
        XCTAssertNotEqual(first?.key, second?.key)
        XCTAssertEqual(withIdentifier("ConversationRow")?.key, "messages:label:alex kim")
        XCTAssertEqual(ConversationIdentity.selectedMessagesTitle(title: nil, description: "Conversation with Alex Kim"),
                       "Alex Kim")
        XCTAssertNil(ConversationIdentity.selectedMessagesTitle(title: nil,
            description: "Conversation with Alex Kim, Did you get my last message?"))
    }

    func testOtherCommunicationAppsUseKnownRoutesOrExplicitLabels() {
        let direct = ConversationIdentity.routeIdentity(bundleId: browser,
            pageURL: URL(string: "https://discord.com/channels/@me/12345678"))
        XCTAssertEqual(direct?.key, "discord:route:@me:12345678")
        XCTAssertEqual(ConversationIdentity.routeIdentity(bundleId: browser,
            pageURL: URL(string: "https://www.messenger.com/e2ee/t/12345678"))?.key,
            "messenger:route:12345678")
        XCTAssertEqual(ConversationIdentity.resolve(bundleId: "org.whispersystems.signal-desktop", pageURL: nil,
            composerLabels: ["Send a message to Riley"], windowTitle: "Signal")?.recipient, "Riley")
        XCTAssertNil(ConversationIdentity.resolve(bundleId: browser, pageURL: URL(string: "https://example.com"),
            composerLabels: ["Send a message to Riley"], windowTitle: "Signal"))
        XCTAssertNil(ConversationIdentity.resolve(bundleId: "net.whatsapp.WhatsApp", pageURL: nil,
            composerLabels: ["Type a message"], windowTitle: "WhatsApp"))
    }
}
