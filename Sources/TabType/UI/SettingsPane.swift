import Foundation

/// Raw values are also saved pane identifiers. Keep them stable across launches.
enum SettingsPane: String, CaseIterable, Identifiable, Sendable {
    case dashboard = "Dashboard"
    case setup = "Setup"
    case general = "General"
    case engine = "Model"
    case context = "Context"
    case personalization = "Personalization"
    case textTools = "Text Tools"
    case emoji = "Emoji"
    case shortcuts = "Shortcuts"
    case apps = "Apps"
    case advanced = "Advanced"
    case statistics = "Statistics"
    case about = "About"

    var id: String { rawValue }

    /// Opening the app goes home. Command-comma restores the last preference.
    static func preference(for rawValue: String?) -> Self {
        guard let rawValue, let pane = Self(rawValue: rawValue),
              pane != .dashboard else { return .general }
        return pane
    }

    /// Preserve the old selection before first launch writes Dashboard to lastPane.
    static func migratePreference(in defaults: UserDefaults) {
        guard defaults.object(forKey: "settings.lastPreference") == nil,
              let previous = defaults.string(forKey: "settings.lastPane") else { return }
        defaults.set(preference(for: previous).rawValue, forKey: "settings.lastPreference")
    }

    var isOverview: Bool {
        self == .dashboard || self == .statistics || self == .personalization
    }

    static let groups: [(String, [Self])] = [
        ("TabType", [.dashboard, .statistics, .personalization]),
        ("Writing", [.general, .engine, .textTools, .emoji, .shortcuts]),
        ("Access & privacy", [.setup, .context, .apps]),
        ("Support", [.advanced, .about]),
    ]

    static func results(for query: String) -> [(String, [Self])] {
        let terms = query.split(whereSeparator: \.isWhitespace)
        guard !terms.isEmpty else { return groups }
        return groups.compactMap { title, panes in
            let matches = panes.filter { pane in
                let index = [pane.rawValue, pane.summary, pane.keywords].joined(separator: " ")
                return terms.allSatisfy { index.localizedCaseInsensitiveContains(String($0)) }
            }
            return matches.isEmpty ? nil : (title, matches)
        }
    }

    /// Return should open Model even though Setup also mentions a model.
    static func destination(for query: String) -> Self? {
        let title = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return nil }
        let matches = results(for: title).flatMap(\.1)
        if let named = matches.first(where: { $0.rawValue.localizedCaseInsensitiveContains(title) }) { return named }
        // "App display" should open Apps even though "appearance" also matches "app".
        if matches.first == .general, matches.contains(.apps),
           title.lowercased().split(whereSeparator: \.isWhitespace).contains("app") {
            return .apps
        }
        return matches.first
    }

    private var keywords: String {
        switch self {
        case .dashboard: return "home overview trends activity today week month chart"
        case .setup: return "permissions accessibility screen recording start clipboard download enable"
        case .general: return "accuracy confidence careful frequent quality inline separate preview bubble display placement battery launch login completion length opacity appearance enabled predictive predictions menu bar floating accessory button ghost text"
        case .engine: return "download gguf ram memory custom files folder local model"
        case .context: return "privacy screenshots clipboard screen recording accessibility conversation chats appearance"
        case .personalization: return "scope reuse phrases app privacy history learning erase delete sync iCloud voice name instructions passphrase"
        case .textTools: return "autocorrect spelling languages macros alternatives synonyms delay typos"
        case .emoji: return "skin tone gender shortcode emoticons"
        case .shortcuts: return "keyboard hotkey accept tab escape dismiss pause punctuation trailing space"
        case .apps: return "privacy websites domains exclusion overrides saved applications conversation accessibility insertion compatibility mirror offset size per-app prediction style suggestions length display inline separate preview bubble automatic"
        case .advanced: return "privacy diagnostics logs delete verbose logging console"
        case .statistics: return "usage accepted shown words saved latency response time funnel"
        case .about: return "version updates license acknowledgments open source"
        }
    }

    var summary: String {
        switch self {
        case .dashboard: return "See your writing activity and recent progress."
        case .setup: return "Check access and set up your local model."
        case .general: return "Adjust how suggestions look and when TabType starts."
        case .engine: return "Choose a model to run on this Mac."
        case .context: return "Choose what TabType can read while you type."
        case .personalization: return "Set your writing style and choose what to save and sync."
        case .textTools: return "Customize autocorrect, alternatives and macros."
        case .emoji: return "Choose how TabType suggests and inserts emoji."
        case .shortcuts: return "Select a shortcut and press the new key combination."
        case .apps: return "Set writing and privacy rules for apps and websites."
        case .advanced: return "Manage diagnostic logs on this Mac."
        case .statistics: return "See how often you use suggestions and how quickly they appear."
        case .about: return "Check for updates and view credits."
        }
    }
}

/// One order for keyboard navigation and the visual sidebar. Filtering exposes
/// matching settings without changing the saved disclosure state.
enum SidebarItem: Hashable {
    case pane(SettingsPane)
    case settings

    static func visible(query: String, expanded: Bool) -> [Self] {
        let panes = SettingsPane.results(for: query).flatMap(\.1)
        if !query.isEmpty { return panes.map(Self.pane) }
        let home = panes.filter(\.isOverview).map(Self.pane)
        let settings = expanded ? panes.filter { !$0.isOverview }.map(Self.pane) : []
        return home + [.settings] + settings
    }
}
