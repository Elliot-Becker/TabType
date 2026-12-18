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
        // This check also filters previously saved source documents when building
        // the shared index. A newly excluded app or site must stop supplying hints.
        let app = appOverrides[bundleId]
        guard collectTypingHistory, app?.enabled != false, app?.learnFromWriting != false else { return false }
        let browser = ContentAccessPolicy.isBrowser(bundleId)
        guard host != nil || !browser else { return false }
        var exclusions = disabledLearningDomains
        if host != nil {
            exclusions.formUnion(disabledDomains)
            for (key, rule) in appOverrides where key.hasPrefix("domain:") {
                if rule.learnFromWriting == false || rule.enabled == false {
                    exclusions.insert(String(key.dropFirst("domain:".count)))
                }
            }
        }
        return WritingLearningPolicy.allows(bundleId: bundleId, host: host, enabled: collectTypingHistory,
            appChoice: app?.learnFromWriting, excludedSites: exclusions, browser: browser)
    }
}
