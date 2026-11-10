import Foundation

enum WritingLearningPolicy {
    static func allows(bundleId: String, host: String?, enabled: Bool,
                       appChoice: Bool?, excludedSites: Set<String>, browser: Bool) -> Bool {
        guard enabled, appChoice != false else { return false }
        guard excludedSites.allSatisfy({ WebsiteRule.host(from: $0) != nil }) else { return false }
        guard let host else { return !browser || excludedSites.isEmpty }
        guard let canonical = WebsiteRule.host(from: host) else { return false }
        return !excludedSites.contains { WebsiteRule.matches(host: canonical, rule: $0) }
    }
}

extension AppSettings {
    func allowsLearning(bundleId: String, host: String?) -> Bool {
        WritingLearningPolicy.allows(bundleId: bundleId, host: host, enabled: collectTypingHistory,
            appChoice: appOverrides[bundleId]?.learnFromWriting, excludedSites: disabledLearningDomains,
            browser: ContentAccessPolicy.isBrowser(bundleId))
    }
}
