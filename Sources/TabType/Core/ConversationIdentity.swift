import Foundation

/// A conversation identified by a known service route or by the app's own
/// composer/window labels. Message bodies and OCR are never identity sources.
struct ConversationIdentity: Equatable, Sendable {
    let key: String
    let recipient: String?

    /// A display label can be shared by two contacts. Persistent spelling
    /// choices need an unambiguous route or Messages conversation handle.
    var hasStableIdentifier: Bool {
        ["messages:id:", "slack:route:", "discord:route:", "messenger:route:"].contains { key.hasPrefix($0) }
    }

    private enum Service: String {
        case messages, slack, discord, messenger, other
    }

    private static let labeledChatApps: Set<String> = [
        "net.whatsapp.WhatsApp", "ru.keepcoder.Telegram", "org.telegram.desktop", "org.whispersystems.signal-desktop",
        "com.microsoft.teams", "com.microsoft.teams2", "im.riot.app", "im.beeper", "Mattermost.Desktop",
        "org.zulip.zulip-electron", "com.skype.skype", "com.google.Chat",
    ]

    private static let labeledChatHosts: Set<String> = [
        "web.whatsapp.com", "web.telegram.org", "teams.microsoft.com", "teams.cloud.microsoft",
        "teams.live.com", "chat.google.com",
    ]

    private static let genericLabels: Set<String> = [
        "messages", "message", "new message", "new conversation", "new chat", "conversation",
        "imessage", "text message", "sms", "rcs", "mms", "chat", "chats", "channel", "channels",
        "reply", "thread", "threads", "home", "inbox", "drafts", "search", "settings", "details",
        "input", "message input", "text input", "here", "body", "everyone", "composer", "slack",
        "discord", "messenger", "friends", "activity", "direct messages", "workspace", "untitled",
        "send message", "send a message", "type a message", "write a message", "add a message",
    ]

    static func supports(bundleId: String, pageURL: URL?) -> Bool {
        service(bundleId: bundleId, host: webHost(pageURL)) != nil
    }

    /// Prefer stable route IDs to display names. Query parameters and fragments
    /// can hold auth or private data and are never used as profile keys.
    static func routeIdentity(bundleId: String, pageURL: URL?) -> Self? {
        guard let url = pageURL, let host = webHost(url) else { return nil }
        let parts = url.pathComponents.filter { $0 != "/" }
        switch service(bundleId: bundleId, host: host) {
        case .slack where isSlackHost(host):
            guard parts.count >= 3, parts[0] == "client",
                  parts[1].range(of: #"^[TE][A-Z0-9]{4,24}$"#, options: .regularExpression) != nil,
                  parts[2].range(of: #"^[CDG][A-Z0-9]{4,24}$"#, options: .regularExpression) != nil
            else { return nil }
            return Self(key: "slack:route:\(parts[1]):\(parts[2])", recipient: nil)
        case .discord where isDiscordHost(host):
            guard parts.count == 3, parts[0] == "channels",
                  parts[1] == "@me" || isNumericID(parts[1]), isNumericID(parts[2]) else { return nil }
            return Self(key: "discord:route:\(parts[1]):\(parts[2])", recipient: nil)
        case .messenger where isMessengerHost(host):
            guard !host.hasSuffix("facebook.com") || parts.first == "messages" else { return nil }
            let route = parts.first == "messages" || parts.first == "e2ee" ? Array(parts.dropFirst()) : parts
            guard route.count == 2, route[0] == "t", isNumericID(route[1]) else { return nil }
            return Self(key: "messenger:route:\(route[1])", recipient: nil)
        default:
            return nil
        }
    }

    static func resolve(bundleId: String, pageURL: URL?, composerLabels: [String],
                        windowTitle: String?, appName: String? = nil,
                        selectedMessagesTitle: String? = nil, selectedMessagesIdentifier: String? = nil) -> Self? {
        guard !isNavigationField(composerLabels) else { return nil }
        if let byRoute = routeIdentity(bundleId: bundleId, pageURL: pageURL) { return byRoute }
        let host = webHost(pageURL)
        guard let service = service(bundleId: bundleId, host: host) else { return nil }
        let recipients = composerLabels.compactMap { target(in: $0, service: service) }
        guard Set(recipients.map(canonical)).count <= 1 else { return nil }
        let recipient = recipients.first

        switch service {
        case .messages:
            guard !isNewMessagesWindow(windowTitle) else { return nil }
            let title = messagesTitle(windowTitle, appName: appName)
            let candidates = [recipient, title, validatedName(selectedMessagesTitle)].compactMap { $0 }
            guard Set(candidates.map(canonical)).count <= 1 else { return nil }
            if let id = messagesID(selectedMessagesIdentifier) {
                return Self(key: "messages:id:\(id)", recipient: candidates.first.flatMap(displayName))
            }
            guard let name = candidates.first else { return nil }
            return named(service.rawValue, name)
        case .slack:
            let title = slackTitle(windowTitle)
            if let title, let recipient, canonical(title.target) != canonical(recipient) { return nil }
            guard let name = recipient ?? title?.target,
                  let workspace = title?.workspace ?? slackWorkspace(from: host) else { return nil }
            // Length-prefix the workspace so punctuation in a display label
            // can't make two scopes serialize to the same profile key.
            let namespace = "slack:workspace:\(workspace.utf8.count):\(workspace)"
            return named(namespace, name)
        case .discord, .messenger, .other:
            guard let recipient else { return nil }
            let namespace = service == .other ? host ?? bundleId : service.rawValue
            return named(namespace, recipient)
        }
    }

    static func isNewMessagesWindow(_ title: String?) -> Bool {
        guard let title else { return false }
        let parts = titleParts(cleanTitle(title)).map(canonical)
        return parts.contains { ["new message", "new conversation", "new chat"].contains($0) }
    }

    static func isNavigationField(_ labels: [String]) -> Bool {
        labels.map(canonical).contains { label in
            ["search", "find", "to", "to:", "recipient", "recipients", "add people"].contains(label)
                || label.hasPrefix("search ") || label.hasPrefix("search…") || label.hasPrefix("search...")
                || label.hasPrefix("to: ") || label.hasPrefix("jump to ")
        }
    }

    /// Titles/descriptions of the single accessibility-selected Messages row
    /// are usable. A description must explicitly label the conversation target.
    static func selectedMessagesTitle(title: String?, description: String?) -> String? {
        if let title, !title.contains(","), let name = validatedName(title),
           name.split(whereSeparator: \.isWhitespace).count <= 6 { return name }
        guard let description, !description.contains(","),
              let name = name(after: "Conversation with ", in: description),
              name.split(whereSeparator: \.isWhitespace).count <= 6 else { return nil }
        return name
    }

    // Static component identifiers such as "ConversationRow" do not identify
    // a contact. Accept a unique AX identifier only if it is an opaque UUID or
    // an explicitly typed Messages conversation handle.
    private static func messagesID(_ identifier: String?) -> String? {
        guard let identifier, identifier.count <= 160 else { return nil }
        if let uuid = UUID(uuidString: identifier) { return uuid.uuidString.lowercased() }
        let parts = identifier.components(separatedBy: ";")
        guard parts.count == 3, ["imessage", "sms", "rcs", "any"].contains(canonical(parts[0])) else { return nil }
        let handle = parts[2]
        if parts[1] == "+", handle.range(of: #"^chat[0-9]{5,32}$"#, options: .regularExpression) != nil {
            return canonical(identifier)
        }
        guard parts[1] == "-" else { return nil }
        if handle.range(of: #"^\+?[0-9][0-9 ()-]{3,24}[0-9]$"#, options: .regularExpression) != nil
            || handle.range(of: #"^[^\s@;]+@[^\s@;]+\.[^\s@;]+$"#, options: .regularExpression) != nil {
            return canonical(identifier)
        }
        return nil
    }

    private static func service(bundleId: String, host: String?) -> Service? {
        switch bundleId {
        case "com.apple.MobileSMS": return .messages
        case "com.tinyspeck.slackmacgap": return .slack
        case "com.hnc.Discord": return .discord
        case "com.facebook.archon": return .messenger
        default: break
        }
        if let host {
            if isSlackHost(host) { return .slack }
            if isDiscordHost(host) { return .discord }
            if isMessengerHost(host) { return .messenger }
            if labeledChatHosts.contains(host) { return .other }
        }
        return labeledChatApps.contains(bundleId) ? .other : nil
    }

    private static func webHost(_ url: URL?) -> String? {
        guard url?.scheme?.lowercased() == "https" else { return nil }
        return url?.host?.lowercased()
    }

    private static func isSlackHost(_ host: String) -> Bool { host == "slack.com" || host.hasSuffix(".slack.com") }

    private static func isDiscordHost(_ host: String) -> Bool {
        host == "discord.com" || host.hasSuffix(".discord.com") || host == "discordapp.com"
    }

    private static func isMessengerHost(_ host: String) -> Bool {
        ["messenger.com", "www.messenger.com", "facebook.com", "www.facebook.com", "m.facebook.com"].contains(host)
    }

    private static func isNumericID(_ value: String) -> Bool {
        (3...32).contains(value.utf8.count) && value.utf8.allSatisfy { (48...57).contains($0) }
    }

    private static func target(in label: String, service: Service) -> String? {
        for prefix in ["Direct message to ", "Send a message to ", "Send message to ", "Message to "] {
            if let value = name(after: prefix, in: label) { return value }
        }
        // Slack/Discord composers use the shorter "Message #channel" or
        // "Message Person" form. Other apps need an explicitly addressed label.
        guard service == .slack || service == .discord else { return nil }
        return name(after: "Message ", in: label)
    }

    private static func name(after prefix: String, in label: String) -> String? {
        guard label.prefix(prefix.count).caseInsensitiveCompare(prefix) == .orderedSame else { return nil }
        return validatedName(String(label.dropFirst(prefix.count)))
    }

    private static func messagesTitle(_ title: String?, appName: String?) -> String? {
        guard let title else { return nil }
        let parts = titleParts(cleanTitle(title))
        let appNames = Set(["messages", appName.map(canonical)].compactMap { $0 })
        if parts.count == 2 {
            if appNames.contains(canonical(parts[0])) { return validatedName(parts[1]) }
            if appNames.contains(canonical(parts[1])) { return validatedName(parts[0]) }
            return nil
        }
        guard parts.count == 1, !appNames.contains(canonical(parts[0])) else { return nil }
        return validatedName(parts[0])
    }

    private static func slackTitle(_ title: String?) -> (target: String, workspace: String)? {
        guard let title else { return nil }
        let parts = titleParts(cleanTitle(title))
        guard parts.count == 3, canonical(parts[2]) == "slack",
              let workspace = validatedName(parts[1]) else { return nil }
        let targetLabel = parts[0].replacingOccurrences(of: #"\s+\((channel|dm|direct message)\)$"#, with: "",
                                                        options: [.regularExpression, .caseInsensitive])
        guard let target = validatedName(targetLabel) else { return nil }
        return (target, canonical(workspace))
    }

    private static func slackWorkspace(from host: String?) -> String? {
        guard let host, isSlackHost(host), host.hasSuffix(".slack.com") else { return nil }
        let workspace = String(host.dropLast(".slack.com".count))
        guard !workspace.isEmpty, !workspace.contains("."),
              !["app", "www", "api", "docs", "status", "help"].contains(workspace) else { return nil }
        return workspace
    }

    private static func titleParts(_ title: String) -> [String] {
        title.replacingOccurrences(of: #"\s+[—–|-]\s+"#, with: "\n", options: .regularExpression)
            .components(separatedBy: "\n")
    }

    private static func cleanTitle(_ title: String) -> String {
        title.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: #"^(?:(?:\(\d+\+?\)|\[\d+\]|[•●*])\s*)+"#,
                                  with: "", options: .regularExpression)
    }

    private static func validatedName(_ value: String?) -> String? {
        guard let value else { return nil }
        let name = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = canonical(name)
        guard (2...96).contains(name.count),
              name.rangeOfCharacter(from: .controlCharacters) == nil,
              name.rangeOfCharacter(from: .letters.union(.decimalDigits)) != nil,
              name.rangeOfCharacter(from: CharacterSet(charactersIn: ":<>!?…")) == nil,
              !genericLabels.contains(key), !key.hasPrefix("type "), !key.hasPrefix("search "),
              !key.hasPrefix("reply "), !key.hasPrefix("to "), !key.hasPrefix("from "),
              !name.hasSuffix("...") else { return nil }
        return name
    }

    private static func canonical(_ value: String) -> String {
        value.precomposedStringWithCanonicalMapping.lowercased()
    }

    private static func named(_ namespace: String, _ name: String) -> Self {
        Self(key: "\(namespace):label:\(canonical(name))", recipient: displayName(name))
    }

    private static func displayName(_ name: String) -> String? {
        // Addresses can identify a conversation without serving as a speaker label.
        name.contains("@") && !name.hasPrefix("@") || name.first == "+" ? nil : name
    }
}
