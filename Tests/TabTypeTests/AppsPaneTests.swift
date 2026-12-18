import XCTest
@testable import TabType

final class AppsPaneTests: XCTestCase {
    func testAppSuggestionPreferencesAreSearchable() {
        for term in ["apps display", "apps length", "apps prediction style", "apps preview", "apps mirror"] {
            XCTAssertEqual(SettingsPane.destination(for: term), .apps, term)
        }
        XCTAssertEqual(SettingsPane.destination(for: "per app suggestions"), .apps)
        XCTAssertEqual(SettingsPane.destination(for: "APP display"), .apps)
        XCTAssertEqual(SettingsPane.destination(for: "length app"), .apps)
        XCTAssertEqual(SettingsPane.destination(for: "suggestion display"), .general)
    }

    func testOpeningAppsShowsAUsefulDetailAndKeepsTheSelectedApp() {
        let ids = ["com.openai.codex", "com.apple.Mail"]
        XCTAssertEqual(AppDestination.resolve(nil, matching: ids, searching: false), .app(ids[0]))
        XCTAssertEqual(AppDestination.resolve(.app(ids[1]), matching: ids, searching: false), .app(ids[1]))
        XCTAssertEqual(AppDestination.resolve(.app(ids[1]), matching: [], searching: false), .websites)
        XCTAssertEqual(AppDestination.resolve(.websites, matching: ids, searching: false), .websites)
    }

    func testSearchingByNameOrIdentifierDoesNotLeaveAnotherAppsControlsVisible() {
        let chat = AppsSettingsView.RunningApp(id: "com.openai.codex", name: "ChatGPT", icon: nil)
        let mail = AppsSettingsView.RunningApp(id: "com.apple.Mail", name: "Mail", icon: nil)
        for term in ["openai", "chatgpt", "CODEX"] {
            let matches = [mail, chat].filter { $0.matches(term) }.map(\.id)
            XCTAssertEqual(matches, [chat.id])
            XCTAssertEqual(AppDestination.resolve(.app(mail.id), matching: matches, searching: true), .app(chat.id))
        }
        XCTAssertNil(AppDestination.resolve(.app(chat.id), matching: [], searching: true))
        XCTAssertEqual(AppDestination.resolve(.websites, matching: [], searching: true), .websites)
    }

    func testRemovingWebsiteInstructionsKeepsOtherPreferencesAndExclusions() {
        var rule = AppOverride()
        rule.customInstructions = "Write in Spanish."
        XCTAssertNil(rule.removingInstructions)
        rule.enabled = false
        rule.learnFromWriting = false
        rule.contextSize = "small"
        let updated = rule.removingInstructions
        XCTAssertEqual(updated?.customInstructions, "")
        XCTAssertEqual(updated?.enabled, false)
        XCTAssertEqual(updated?.learnFromWriting, false)
        XCTAssertEqual(updated?.contextSize, "small")
        XCTAssertEqual(rule.customInstructions, "Write in Spanish.")
    }
}
