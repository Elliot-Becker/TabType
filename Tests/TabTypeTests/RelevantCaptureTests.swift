import XCTest
import TabTypeKit
@testable import TabType

/// Capture keeps more screen text than the prompt budget so relevant older lines
/// can be chosen; the prompt still gets at most the app's budget.
@MainActor
final class RelevantCaptureTests: XCTestCase {
    nonisolated override func setUp() async throws {
        try await super.setUp()
        await MainActor.run { AppPolicyStore.userOverrides = [:] }
    }

    nonisolated override func tearDown() async throws {
        await MainActor.run { AppPolicyStore.userOverrides = [:] }
        try await super.tearDown()
    }

    func testCaptureBudgetLooksAheadButRespectsSmallChoice() {
        XCTAssertEqual(AppPolicyStore.captureBudget(cap: 700, userLimited: false), 2100)
        XCTAssertEqual(AppPolicyStore.captureBudget(cap: 1400, userLimited: false), 3000)
        XCTAssertEqual(AppPolicyStore.captureBudget(cap: 300, userLimited: true), 300)
        XCTAssertEqual(AppPolicyStore.captureBudget(cap: 0, userLimited: false), 0)

        var o = AppOverride()
        o.contextSize = "small"
        AppPolicyStore.userOverrides = ["net.whatsapp.WhatsApp": o]
        let small = AppPolicyStore.policy(forBundleId: "net.whatsapp.WhatsApp")
        XCTAssertTrue(small.userLimitedContext)
        XCTAssertEqual(AppPolicyStore.captureBudget(cap: small.screenContextCap!, userLimited: small.userLimitedContext), 300)
        o.contextSize = "large"
        AppPolicyStore.userOverrides = ["net.whatsapp.WhatsApp": o]
        XCTAssertFalse(AppPolicyStore.policy(forBundleId: "net.whatsapp.WhatsApp").userLimitedContext)
        XCTAssertFalse(AppPolicyStore.policy(forBundleId: "com.example.plain").userLimitedContext)
    }

    func testPasswordManagersStayDisabled() {
        XCTAssertFalse(AppPolicyStore.policy(forBundleId: "com.1password.1password").isEnabled)
    }

    private func transcript() -> [TranscriptLayout.Line] {
        var texts = ["Dana: my flight lands at 4:35 PM, arriving at gate B22"]
        for i in 0..<30 { texts.append("Sam: filler message number \(i) about the weekend plans ok") }
        texts.append("Dana: ok boarding now, talk later")
        return texts.enumerated().map { i, t in
            .init(text: t, frame: CGRect(x: 250, y: CGFloat(100 + i * 24), width: 400, height: 20))
        }
    }

    /// Capture → screen memory cut → prompt: the 700-character capture used to drop
    /// the gate line; the larger capture plus relevance selection keeps it, and the
    /// prompt's screen text stays within the 700-character app budget.
    func testOlderRelevantLineReachesThePrompt() throws {
        let cap = AppPolicyStore.defaultContextCap
        let typed = "No problem, I'll be waiting at gate "

        let before = try XCTUnwrap(TranscriptLayout.assemble(lines: transcript(), budget: cap))
        XCTAssertFalse(before.contains("B22"))

        let captured = try XCTUnwrap(TranscriptLayout.assemble(
            lines: transcript(), budget: AppPolicyStore.captureBudget(cap: cap, userLimited: false)))
        XCTAssertTrue(captured.contains("B22"))
        XCTAssertGreaterThan(captured.count, cap)

        let screen = ScreenContextProvider.cut(captured, cap: cap, typed: typed)
        XCTAssertLessThanOrEqual(screen.count, cap)
        XCTAssertTrue(screen.contains("gate B22"))
        XCTAssertTrue(screen.hasSuffix("Dana: ok boarding now, talk later"))

        let prompt = PromptAssembler(template: .base).assemble(PromptContext(
            typedText: typed, authorName: "Taylor Chen", screenText: screen, isConversation: true))
        XCTAssertTrue(prompt.contains("gate B22"))
        XCTAssertTrue(prompt.hasSuffix("\nTaylor: " + typed))
    }

    func testWithoutTypedTextOrRelevanceTheCutIsUnchanged() throws {
        let cap = AppPolicyStore.defaultContextCap
        let captured = try XCTUnwrap(TranscriptLayout.assemble(lines: transcript(), budget: 3000))
        XCTAssertEqual(ScreenContextProvider.cut(captured, cap: cap, typed: nil),
                       OCRCleaner.recentLines(captured, cap: cap))
        XCTAssertEqual(ScreenContextProvider.cut(captured, cap: cap, typed: "Totally unrelated words here "),
                       OCRCleaner.recentLines(captured, cap: cap))
        XCTAssertEqual(ScreenContextProvider.cut(captured, cap: 0, typed: "gate "), "")
    }
}
