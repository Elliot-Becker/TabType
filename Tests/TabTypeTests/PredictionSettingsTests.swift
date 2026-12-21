import XCTest
import TabTypeKit
@testable import TabType

@MainActor
final class PredictionSettingsTests: XCTestCase {
    private func settings() -> AppSettings {
        let name = "TabTypeTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        let overrides = AppPolicyStore.userOverrides
        let verbose = Log.shared.verbose
        addTeardownBlock { @MainActor in
            defaults.removePersistentDomain(forName: name)
            AppPolicyStore.userOverrides = overrides
            Log.shared.verbose = verbose
        }
        return AppSettings(defaults: defaults)
    }

    func testStylePersistsAndUnknownPreferenceUsesBalanced() {
        let name = "TabTypeTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        let overrides = AppPolicyStore.userOverrides
        let verbose = Log.shared.verbose
        defer {
            defaults.removePersistentDomain(forName: name)
            AppPolicyStore.userOverrides = overrides
            Log.shared.verbose = verbose
        }
        XCTAssertEqual(AppSettings(defaults: defaults).predictionStyle, .balanced)
        AppSettings(defaults: defaults).predictionStyle = .careful
        XCTAssertEqual(AppSettings(defaults: defaults).predictionStyle, .careful)
        defaults.set("future-style", forKey: "predictionStyle")
        XCTAssertEqual(AppSettings(defaults: defaults).predictionStyle, .balanced)
    }

    func testDisplayChoicePersistsAndDefaultsPreserveAutomaticPlacement() {
        let name = "TabTypeTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        let overrides = AppPolicyStore.userOverrides
        let verbose = Log.shared.verbose
        defer {
            defaults.removePersistentDomain(forName: name)
            AppPolicyStore.userOverrides = overrides
            Log.shared.verbose = verbose
        }
        XCTAssertEqual(AppSettings(defaults: defaults).suggestionDisplayStyle, .automatic)
        for style in SuggestionDisplayStyle.allCases {
            AppSettings(defaults: defaults).suggestionDisplayStyle = style
            XCTAssertEqual(AppSettings(defaults: defaults).suggestionDisplayStyle, style)
        }
        defaults.set("inline", forKey: "suggestionDisplayStyle")
        XCTAssertEqual(AppSettings(defaults: defaults).suggestionDisplayStyle, .automatic)
        defaults.set("future-display", forKey: "suggestionDisplayStyle")
        XCTAssertEqual(AppSettings(defaults: defaults).suggestionDisplayStyle, .automatic)
    }

    func testDisplaySyncRoundTripAndOlderPeerPreserveLocalChoice() throws {
        let settings = settings()
        settings.suggestionDisplayStyle = .automatic
        let snapshot = try JSONEncoder().encode(settings.syncSnapshot)
        settings.suggestionDisplayStyle = .separatePreview
        settings.apply(try JSONDecoder().decode(SyncedSettings.self, from: snapshot))
        XCTAssertEqual(settings.suggestionDisplayStyle, .automatic)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: snapshot) as? [String: Any])
        object.removeValue(forKey: "suggestionDisplayStyle")
        settings.suggestionDisplayStyle = .separatePreview
        settings.apply(try JSONDecoder().decode(SyncedSettings.self,
            from: JSONSerialization.data(withJSONObject: object)))
        XCTAssertEqual(settings.suggestionDisplayStyle, .separatePreview)
        object["suggestionDisplayStyle"] = "future-display"
        settings.apply(try JSONDecoder().decode(SyncedSettings.self,
            from: JSONSerialization.data(withJSONObject: object)))
        XCTAssertEqual(settings.suggestionDisplayStyle, .separatePreview)
    }

    func testOldAndUnknownSyncValuesPreservePrivacySettings() throws {
        let settings = settings()
        settings.predictionStyle = .careful
        settings.collectTypingHistory = false
        settings.personalizationScope = .currentApp
        var disabled = AppOverride()
        disabled.enabled = false
        disabled.predictionStyle = "future-style"
        settings.appOverrides = ["test.app": disabled]
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(settings.syncSnapshot)) as? [String: Any])
        object.removeValue(forKey: "predictionStyle")
        object.removeValue(forKey: "personalizationScope")
        let legacy = try JSONDecoder().decode(SyncedSettings.self, from: JSONSerialization.data(withJSONObject: object))
        settings.apply(legacy)
        XCTAssertEqual(settings.predictionStyle, .careful)
        XCTAssertFalse(settings.collectTypingHistory)
        XCTAssertEqual(settings.personalizationScope, .currentApp)
        XCTAssertEqual(settings.appOverrides["test.app"]?.enabled, false)
        object["predictionStyle"] = "future-style"
        object["personalizationScope"] = "future-scope"
        settings.personalizationScope = .allApps
        settings.apply(try JSONDecoder().decode(SyncedSettings.self, from: JSONSerialization.data(withJSONObject: object)))
        XCTAssertEqual(settings.predictionStyle, .careful)
        XCTAssertEqual(settings.personalizationScope, .currentApp)
        XCTAssertFalse(AppPolicyStore.policy(forBundleId: "test.app").isEnabled)
    }

    func testScopeDefaultsToCurrentAppAndSyncRoundTripPreservesExplicitChoice() throws {
        let settings = settings()
        XCTAssertEqual(settings.personalizationScope, .currentApp)
        settings.personalizationScope = .allApps
        let synced = try JSONDecoder().decode(SyncedSettings.self, from: JSONEncoder().encode(settings.syncSnapshot))
        settings.personalizationScope = .currentApp
        settings.apply(synced)
        XCTAssertEqual(settings.personalizationScope, .allApps)
    }

    func testExcludedSourcesCannotContributeToSharedWriting() {
        let settings = settings()
        settings.collectTypingHistory = true
        settings.personalizationScope = .allApps
        let safari = "com.apple.Safari"
        var denied = AppOverride()
        denied.learnFromWriting = false
        var disabled = AppOverride()
        disabled.enabled = false
        var styleOnly = AppOverride()
        styleOnly.completionLength = "long"
        settings.appOverrides = ["domain:example.org": denied, "domain:docs.example.org": styleOnly,
                                 "domain:private.test": disabled, "app.off": disabled]
        settings.disabledDomains = ["blocked.test"]
        settings.disabledLearningDomains = ["quiet.test"]
        for host in ["docs.example.org", "example.org", "private.test", "mail.blocked.test", "quiet.test"] {
            XCTAssertFalse(settings.allowsLearning(bundleId: safari, host: host), host)
        }
        XCTAssertFalse(settings.allowsLearning(bundleId: "app.off", host: nil))
        XCTAssertFalse(settings.allowsLearning(bundleId: safari, host: nil))
        XCTAssertTrue(settings.allowsLearning(bundleId: safari, host: "otherexample.org"))
        XCTAssertTrue(settings.allowsLearning(bundleId: "app.on", host: nil))
        settings.appOverrides["domain:example.org"] = nil
        XCTAssertTrue(settings.allowsLearning(bundleId: safari, host: "docs.example.org"))
        settings.collectTypingHistory = false
        XCTAssertFalse(settings.allowsLearning(bundleId: safari, host: "docs.example.org"))
    }

    func testAppAndWebsiteStylesResolveWithoutLosingAnExplicitDisable() throws {
        let previous = AppPolicyStore.userOverrides
        defer { AppPolicyStore.userOverrides = previous }
        let app = try JSONDecoder().decode(AppOverride.self, from: Data(#"{"enabled":false,"improveCompatibility":false,"customInstructions":"","predictionStyle":"future-style"}"#.utf8))
        AppPolicyStore.userOverrides = ["test.app": app]
        XCTAssertFalse(AppPolicyStore.policy(forBundleId: "test.app").isEnabled)
        XCTAssertNil(AppPolicyStore.policy(forBundleId: "test.app").predictionStyle)
        var base = AppOverride(); base.predictionStyle = "careful"
        var domain = AppOverride(); domain.predictionStyle = "frequent"
        AppPolicyStore.userOverrides = ["com.apple.Safari": base, "domain:example.com": domain]
        XCTAssertEqual(AppPolicyStore.policy(forBundleId: "com.apple.Safari").predictionStyle, .careful)
        XCTAssertEqual(AppPolicyStore.policy(forBundleId: "com.apple.Safari", host: "sub.example.com").predictionStyle, .frequent)
    }

    func testAppLengthLimitsApplyBeforeBatteryReductionAndKeepGeneralUnchanged() {
        let settings = settings()
        settings.completionLength = "long"
        for (choice, words, reduced) in [("short", 2, 2), ("medium", 4, 2), ("long", 7, 4), ("verylong", 10, 4)] {
            settings.appOverrides = ["chat": AppOverride(completionLength: choice)]
            let policy = AppPolicyStore.policy(forBundleId: "chat")
            settings.batteryShorterCompletions = false
            XCTAssertEqual(settings.maxWords(for: policy, onBattery: true), words)
            settings.batteryShorterCompletions = true
            XCTAssertEqual(settings.maxWords(for: policy, onBattery: false), words)
            XCTAssertEqual(settings.maxWords(for: policy, onBattery: true), reduced)
            XCTAssertTrue(policy.summaryLines.contains { $0.contains("up to \(words) words") })
        }
        let other = AppPolicyStore.policy(forBundleId: "mail")
        XCTAssertEqual(settings.maxWords(for: other, onBattery: false), 7)
        XCTAssertEqual(settings.maxWords(for: other, onBattery: true), 4)
        settings.appOverrides = [:]
        XCTAssertNil(AppPolicyStore.policy(forBundleId: "chat").completionLength)
        XCTAssertEqual(settings.completionLength, "long")
    }

    func testMirrorAndDisplayShareOneChoiceAndResetToGeneral() throws {
        let settings = settings()
        settings.suggestionDisplayStyle = .separatePreview
        XCTAssertFalse(settings.usesGhostOpacity)
        let oldData = Data(#"{"improveCompatibility":false,"customInstructions":"","textMirror":true}"#.utf8)
        var rule = try JSONDecoder().decode(AppOverride.self, from: oldData)
        XCTAssertEqual(rule.displayChoice, .mirror)
        settings.appOverrides = ["chat": rule]
        XCTAssertTrue(settings.usesGhostOpacity)
        for style in SuggestionDisplayStyle.allCases {
            rule.displayChoice = .style(style)
            XCTAssertNil(rule.textMirror)
            XCTAssertFalse(rule.isDefault)
            settings.appOverrides = ["chat": rule]
            let policy = AppPolicyStore.policy(forBundleId: "chat")
            XCTAssertFalse(policy.textMirror)
            XCTAssertEqual(policy.suggestionDisplayStyle, style)
            XCTAssertEqual(settings.usesGhostOpacity, style != .separatePreview)
            rule.displayChoice = .mirror
            XCTAssertNil(rule.suggestionDisplayStyle)
            XCTAssertEqual(rule.textMirror, true)
        }
        rule.displayChoice = .inherit
        XCTAssertTrue(rule.isDefault)
    }

    func testAppAndWebsiteDisplayAndLengthSurviveSyncAndPreserveDenials() throws {
        let settings = settings()
        let browser = "com.apple.Safari"
        settings.appOverrides = [
            browser: AppOverride(learnFromWriting: false, textMirror: true, completionLength: "short"),
            "domain:example.org": AppOverride(learnFromWriting: true, completionLength: "long",
                                             suggestionDisplayStyle: "inline"),
            "domain:future.org": AppOverride(enabled: false, completionLength: "future",
                                             suggestionDisplayStyle: "future")
        ]
        let data = try JSONEncoder().encode(settings.syncSnapshot)
        settings.appOverrides = [:]
        settings.apply(try JSONDecoder().decode(SyncedSettings.self, from: data))
        let ordinary = AppPolicyStore.policy(forBundleId: browser, host: "unrelated.org")
        XCTAssertTrue(ordinary.textMirror)
        XCTAssertEqual(ordinary.completionLength, .short)
        let site = AppPolicyStore.policy(forBundleId: browser, host: "chat.example.org")
        XCTAssertFalse(site.textMirror)
        XCTAssertEqual(site.suggestionDisplayStyle, .automatic)
        XCTAssertEqual(site.completionLength, .long)
        XCTAssertEqual(site.learnFromWriting, false)
        let future = AppPolicyStore.policy(forBundleId: browser, host: "future.org")
        XCTAssertFalse(future.isEnabled)
        XCTAssertTrue(future.textMirror)
        XCTAssertEqual(future.completionLength, .short)
    }

    func testRetentionUpgradePreservesExistingChoiceAndSyncKeepsExclusions() throws {
        let name = "TabTypeTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        let overrides = AppPolicyStore.userOverrides
        let verbose = Log.shared.verbose
        defer {
            defaults.removePersistentDomain(forName: name)
            AppPolicyStore.userOverrides = overrides
            Log.shared.verbose = verbose
        }
        XCTAssertEqual(AppSettings(defaults: defaults).historyRetentionDays, 30)
        defaults.set(true, forKey: "collectTypingHistory")
        XCTAssertEqual(AppSettings(defaults: defaults).historyRetentionDays, 0)
        let settings = AppSettings(defaults: defaults)
        settings.historyRetentionDays = 7
        settings.disabledLearningDomains = ["example.com"]
        let snapshot = settings.syncSnapshot
        settings.historyRetentionDays = 90
        settings.disabledLearningDomains = []
        settings.apply(snapshot)
        XCTAssertEqual(settings.historyRetentionDays, 7)
        XCTAssertEqual(settings.disabledLearningDomains, ["example.com"])
        XCTAssertFalse(Updater.permitsReleaseUpdates(forkBuild: "2026.11.09.4"))
        XCTAssertTrue(Updater.permitsReleaseUpdates(forkBuild: nil))
    }
}
