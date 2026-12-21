import XCTest
@testable import TabType

@MainActor
final class AppPolicyTests: XCTestCase {

    nonisolated override func setUp() async throws {
        try await super.setUp()
        await MainActor.run { AppPolicyStore.userOverrides = [:] }
    }

    func testChatGPTIsAChatOnDesktopAndOnTheWeb() {
        for id in ["com.openai.codex", "com.openai.chat"] {
            let p = AppPolicyStore.policy(forBundleId: id)
            XCTAssertEqual(p.profile, .chat, id)
            XCTAssertTrue(p.isConversationApp, id)
            XCTAssertTrue(p.transcriptViaAX, id)
            XCTAssertTrue(p.includesScreenContext, id)
            XCTAssertEqual(p.screenContextCap, AppPolicyStore.chatContextCap, id)
            XCTAssertTrue(p.laggyCaret, id)
            XCTAssertTrue(p.allowsMidLine, id)
        }
        for host in ["chatgpt.com", "www.chatgpt.com", "chat.openai.com"] {
            let p = AppPolicyStore.policy(forBundleId: "company.thebrowser.dia", host: host)
            XCTAssertEqual(p.profile, .chat, host)
            XCTAssertTrue(p.transcriptViaAX, host)
            XCTAssertEqual(p.screenContextCap, AppPolicyStore.chatContextCap, host)
        }
        for id in ["com.openai.codex.helper", "com.example.chat"] {
            XCTAssertEqual(AppPolicyStore.policy(forBundleId: id).profile, .standard)
        }
        for host in ["openai.com", "chatgpt.com.example.org", "notchatgpt.com"] {
            let p = AppPolicyStore.policy(forBundleId: "company.thebrowser.dia", host: host)
            XCTAssertEqual(p.profile, .browser, host)
            XCTAssertFalse(p.transcriptViaAX, host)
        }
    }

    func testMidLineAppOptOutStillAppliesToDelayedCarets() {
        let id = "com.openai.chat"
        AppPolicyStore.userOverrides = [id: AppOverride(midLineEnabled: false)]
        XCTAssertFalse(AppPolicyStore.policy(forBundleId: id).allowsMidLine)
    }

    func testChatOptOutKeepsConversationIsolationAndPreventsScreenshotFallback() {
        let off = AppOverride(readConversation: false)
        AppPolicyStore.userOverrides = [
            "com.openai.codex": off, "com.apple.Safari": off, "domain:chat.openai.com": off,
        ]
        for p in [
            AppPolicyStore.policy(forBundleId: "com.openai.codex"),
            AppPolicyStore.policy(forBundleId: "com.apple.Safari", host: "chatgpt.com"),
            AppPolicyStore.policy(forBundleId: "com.google.Chrome", host: "chat.openai.com"),
        ] {
            XCTAssertEqual(p.profile, .chat)
            XCTAssertTrue(p.isConversationApp)
            XCTAssertFalse(p.transcriptViaAX)
            XCTAssertFalse(p.forceScreenContext)
            XCTAssertFalse(p.includesScreenContext)
            XCTAssertTrue(p.summaryLines.contains { $0.contains("screen context are off") })
        }
        // An ordinary page still follows the separate global screen setting.
        let ordinary = AppPolicyStore.policy(forBundleId: "com.apple.Safari", host: "example.org")
        XCTAssertEqual(ordinary.profile, .browser)
        XCTAssertTrue(ordinary.includesScreenContext)
        XCTAssertFalse(ordinary.forceScreenContext)
    }

    func testChatAliasesAndRecipientMetadataAgree() {
        for id in ["com.microsoft.teams", "com.microsoft.teams2", "ru.keepcoder.Telegram", "org.telegram.desktop"] {
            XCTAssertEqual(AppPolicyStore.policy(forBundleId: id).profile, .chat, id)
            XCTAssertTrue(ConversationIdentity.supports(bundleId: id, pageURL: nil), id)
        }
        for host in ["teams.microsoft.com", "teams.cloud.microsoft", "teams.live.com"] {
            XCTAssertEqual(AppPolicyStore.policy(forBundleId: "com.apple.Safari", host: host).profile, .chat, host)
            XCTAssertTrue(ConversationIdentity.supports(bundleId: "com.apple.Safari",
                pageURL: URL(string: "https://\(host)/")), host)
        }
    }

    func testTerminalAndBrowserHaveDistinctPolicies() {
        AppPolicyStore.userOverrides = ["com.apple.Terminal": AppOverride(readConversation: true)]
        let terminal = AppPolicyStore.policy(forBundleId: "com.apple.Terminal")
        XCTAssertEqual(terminal.profile, .terminal)
        XCTAssertTrue(terminal.terminalAgentOnly)
        XCTAssertFalse(terminal.transcriptViaAX)
        XCTAssertFalse(terminal.includesScreenContext)
        XCTAssertTrue(terminal.summaryLines.contains { $0.contains("agent") })
        XCTAssertEqual(AppPolicyStore.policy(forBundleId: "company.thebrowser.dia").profile, .browser)
        XCTAssertEqual(AppPolicyStore.policy(forBundleId: "com.microsoft.VSCode").profile, .codeEditor)
    }

    func testAppDenialsWinOverWebsiteAllows() {
        let enable = AppOverride(enabled: true, learnFromWriting: true)
        AppPolicyStore.userOverrides = [
            "com.apple.Safari": AppOverride(enabled: false),
            "com.google.Chrome": AppOverride(learnFromWriting: false),
            "com.apple.Passwords": enable, "domain:chatgpt.com": enable,
        ]
        XCTAssertTrue(AppPolicyStore.isProtected("com.apple.Passwords"))
        XCTAssertFalse(AppPolicyStore.isProtected("com.apple.Safari"))
        for id in ["com.apple.Safari", "com.apple.Passwords"] {
            let p = AppPolicyStore.policy(forBundleId: id, host: "chatgpt.com")
            XCTAssertEqual(p.profile, .disabled)
            XCTAssertFalse(p.includesScreenContext)
            XCTAssertFalse(p.transcriptViaAX)
        }
        let chrome = AppPolicyStore.policy(forBundleId: "com.google.Chrome", host: "chatgpt.com")
        XCTAssertTrue(chrome.isEnabled)
        XCTAssertEqual(chrome.learnFromWriting, false)
    }

    func testChatAppGetsFullChatTreatment() {
        let p = AppPolicyStore.policy(forBundleId: "net.whatsapp.WhatsApp")
        XCTAssertTrue(p.forceScreenContext)
        XCTAssertTrue(p.transcriptViaAX)
        XCTAssertEqual(p.screenContextCap, AppPolicyStore.chatContextCap)
        XCTAssertEqual(p.profile, .chat)
    }

    func testChatDomainInBrowserGetsChatTreatment() {
        let p = AppPolicyStore.policy(forBundleId: "com.apple.Safari", host: "claude.ai")
        XCTAssertTrue(p.transcriptViaAX)
        XCTAssertTrue(p.forceScreenContext)
        XCTAssertEqual(p.screenContextCap, AppPolicyStore.chatContextCap)
        // Subdomains match by suffix too.
        let sub = AppPolicyStore.policy(forBundleId: "com.google.Chrome", host: "www.chatgpt.com")
        XCTAssertTrue(sub.transcriptViaAX)
        // An ordinary site keeps its browser profile.
        let plain = AppPolicyStore.policy(forBundleId: "com.apple.Safari", host: "example.com")
        XCTAssertEqual(plain.profile, .browser)
        XCTAssertFalse(plain.transcriptViaAX)
    }

    func testDocumentAppProfile() {
        let p = AppPolicyStore.policy(forBundleId: "com.apple.iWork.Pages")
        XCTAssertTrue(p.documentProfile)
        XCTAssertEqual(p.inputContextChars, 2000)
        XCTAssertEqual(p.profile, .document)
    }

    func testReadConversationOverridePromotesAnyApp() {
        var o = AppOverride()
        o.readConversation = true
        AppPolicyStore.userOverrides = ["com.example.someapp": o]
        let p = AppPolicyStore.policy(forBundleId: "com.example.someapp")
        XCTAssertTrue(p.transcriptViaAX)
        XCTAssertTrue(p.forceScreenContext)
        XCTAssertEqual(p.screenContextCap, AppPolicyStore.chatContextCap)
        XCTAssertEqual(p.profile, .chat)
    }

    func testContextSizeOverride() {
        var o = AppOverride()
        o.contextSize = "small"
        AppPolicyStore.userOverrides = ["net.whatsapp.WhatsApp": o]
        XCTAssertEqual(AppPolicyStore.policy(forBundleId: "net.whatsapp.WhatsApp").screenContextCap, 300)
        o.contextSize = "large"
        AppPolicyStore.userOverrides = ["com.example.plain": o]
        XCTAssertEqual(AppPolicyStore.policy(forBundleId: "com.example.plain").screenContextCap,
                       AppPolicyStore.chatContextCap)
    }

    func testSummaryLinesReflectResolvedPolicy() {
        let chat = AppPolicyStore.policy(forBundleId: "com.tinyspeck.slackmacgap")
        XCTAssertTrue(chat.summaryLines.contains { $0.contains("Accessibility") && $0.contains("without taking screenshots") })
        XCTAssertTrue(chat.summaryLines.contains("Pastes accepted text."))
        AppPolicyStore.userOverrides = ["com.tinyspeck.slackmacgap": AppOverride(insertionChunkSize: 1)]
        let typing = AppPolicyStore.policy(forBundleId: "com.tinyspeck.slackmacgap")
        XCTAssertFalse(typing.summaryLines.contains("Pastes accepted text."))
        var o = AppOverride()
        o.enabled = false
        AppPolicyStore.userOverrides = ["com.tinyspeck.slackmacgap": o]
        let disabled = AppPolicyStore.policy(forBundleId: "com.tinyspeck.slackmacgap")
        XCTAssertEqual(disabled.summaryLines, ["Completions are turned off for this app."])
    }

    func testContextSizePickerResetsOnlyTheSize() {
        let id = "com.example.editor"
        let preferences = AppOverride(readConversation: true, contextSize: "small")
        AppPolicyStore.userOverrides = [id: preferences]
        XCTAssertEqual(AppPolicyStore.builtinContextCap(forBundleId: id), AppPolicyStore.defaultContextCap)
        XCTAssertEqual(AppPolicyStore.defaultContextCap(forBundleId: id), AppPolicyStore.chatContextCap)
        XCTAssertEqual(AppPolicyStore.policy(forBundleId: id).screenContextCap, 300)
        XCTAssertEqual(AppPolicyStore.userOverrides[id], preferences)
    }

    func testBrowserContextSizeOverrideFollowsTheCurrentSite() {
        let id = "com.google.Chrome"
        AppPolicyStore.userOverrides = [
            id: AppOverride(contextSize: "small"),
            "domain:chatgpt.com": AppOverride(contextSize: "large"),
        ]
        let ordinary = AppPolicyStore.policy(forBundleId: id, host: "example.org")
        XCTAssertEqual(ordinary.screenContextCap, 300)
        XCTAssertTrue(ordinary.userLimitedContext)
        let chat = AppPolicyStore.policy(forBundleId: id, host: "chatgpt.com")
        XCTAssertEqual(chat.screenContextCap, AppPolicyStore.chatContextCap)
        XCTAssertFalse(chat.userLimitedContext)
    }

    func testBuiltinContextCapIgnoresUserContextOverrides() {
        var o = AppOverride()
        o.contextSize = "small"
        AppPolicyStore.userOverrides = ["net.whatsapp.WhatsApp": o, "com.example.plain": o]
        // Resolved policy honors the override…
        XCTAssertEqual(AppPolicyStore.policy(forBundleId: "net.whatsapp.WhatsApp").screenContextCap, 300)
        // …but the built-in default label stays truthful.
        XCTAssertEqual(AppPolicyStore.builtinContextCap(forBundleId: "net.whatsapp.WhatsApp"),
                       AppPolicyStore.chatContextCap)
        XCTAssertEqual(AppPolicyStore.builtinContextCap(forBundleId: "com.example.plain"),
                       AppPolicyStore.defaultContextCap)
        // And the store is restored afterwards.
        XCTAssertEqual(AppPolicyStore.policy(forBundleId: "net.whatsapp.WhatsApp").screenContextCap, 300)
    }

    func testOldOverridesDecodeWithoutNewFields() throws {
        // Backward compatibility: overrides saved before readConversation/contextSize.
        let legacy = #"{"improveCompatibility":true,"customInstructions":"be brief"}"#
        let o = try JSONDecoder().decode(AppOverride.self, from: Data(legacy.utf8))
        XCTAssertNil(o.readConversation)
        XCTAssertNil(o.contextSize)
        XCTAssertTrue(o.improveCompatibility)
    }
}
