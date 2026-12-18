import Foundation
import TabTypeKit

enum InsertionStrategy {
    case auto        // keystroke, upgrading to paste for long/multiline text
    case keystroke
    case paste
}

/// Per-app insertion workarounds (Cotypist's), for apps that mangle injected text.
struct InsertionOptions: Equatable {
    /// nil: the app's strategy; 0 paste; 1 character by character; >1 chunks of
    /// that many characters; -1 type the first word, paste the rest.
    var chunkSize: Int?
    /// Spaces as U+00A0 (editors that drop a trailing injected space).
    var nonBreakingSpaces = false
    /// Spaces as real Space key presses.
    var spaceKeyEvents = false
    /// Paste with ⌥⇧⌘V (Paste and Match Style) instead of ⌘V.
    var pasteMatchStyle = false
    /// One Backspace after pasting (editors that add a character on paste).
    var backspaceAfterPaste = false
    /// Curly quotes in suggestions become straight ones.
    var straightQuotes = false
}

/// Per-app behavior overrides. Mirrors the per-app compatibility policies used by
/// cotabby/KeyType so TabType behaves well (and safely) across very different apps.
struct AppPolicy {
    var isEnabled: Bool = true
    /// Never show/insert in password fields.
    var excludesSecureField: Bool = true
    /// Keep conversation identity separate from permission to read its messages.
    /// An isolated chat must still be kept out of generic cross-app reuse.
    enum ConversationMode { case none, isolated, visibleMessages }
    var conversationMode: ConversationMode = .none
    var isConversationApp: Bool { conversationMode != .none }
    /// An explicit opt-out in a chat must also prevent a fallback to screenshots
    /// when the user has enabled screen context for their other apps.
    var includesScreenContext: Bool {
        isEnabled && !terminalAgentOnly && conversationMode != .isolated
    }
    var transcriptViaAX: Bool { includesScreenContext && conversationMode == .visibleMessages }
    /// Only Accessibility transcripts may bypass the global screenshot toggle.
    var forceScreenContext: Bool { transcriptViaAX }
    /// Electron/web apps report caret bounds that lag ~0.3-0.5s behind the real
    /// caret during typing. Presentation there must wait for a typing pause (the
    /// Cotypist strategy — observed live): by idle time the bounds have caught up
    /// and inline ghosts place correctly.
    var laggyCaret: Bool = false
    /// Code editors: suggest only in short chat inputs (sidebar panels), never the
    /// main editor surface — prose autocomplete there fights code completion.
    var chatPanelsOnly: Bool = false
    /// A browser's app-level policy is the starting point for website rules.
    var isBrowser = false
    /// Overrides the default screen-context character budget for this app (nil = use
    /// the global default). Chat apps get a larger budget so more transcript survives.
    var screenContextCap: Int?
    /// The user picked the small context size for this app: capture reads no more
    /// than the budget, so nothing beyond it is ever held in screen memory.
    var userLimitedContext: Bool = false
    var insertionStrategy: InsertionStrategy = .auto
    var insertion = InsertionOptions()
    /// Grey ghost text instead of the app's own text colour.
    var greySuggestion: Bool = false
    /// Ghost-text font size multiplier (some apps render at different metrics).
    var fontFactor: Double = 1.0
    /// Ghost-text vertical nudge in points.
    var verticalOffset: Double = 0
    /// Suggestions appear in a floating mirror of the line (Cotypist's text
    /// mirroring) — for apps where inline ghost text can't be placed reliably.
    var textMirror: Bool = false
    /// Terminal: suggest only inside an agent prompt, completing its input.
    var terminalAgentOnly: Bool = false
    /// Suggest in fields of any size (normally small fields are skipped).
    var ignoreSizeThresholds: Bool = false
    /// Font-size-from-caret-height ratio, used only when the field's real AX font
    /// can't be read (common for web/Electron content). Web/Electron caret rects are
    /// padded CSS line boxes, so a tight-line-box ratio (0.72) undersizes the ghost;
    /// 0.83 matches the field text size observed in Claude Desktop (Cotypist's
    /// ghost renders at exactly the field size there).
    var fontSizeRatio: Double = 0.83
    /// Whether to show completions when there's text after the cursor on the same line.
    var allowsMidLine: Bool = true
    /// When true, Tab does not accept suggestions in this app (e.g. IDEs where Tab
    /// indents or switches fields).
    var disableTabKey: Bool = false
    /// Per-app autocorrect override; nil defers to the global setting.
    var autocorrectOverride: Bool?
    /// Extra instructions appended to the model persona for this app.
    var customInstructions: String = ""
    var predictionStyle: PredictionStyle?
    var completionLength: CompletionLength?
    var suggestionDisplayStyle: SuggestionDisplayStyle?
    /// A resolved app or website preference used with the writing privacy policy.
    var learnFromWriting: Bool?
    /// Long-form writing apps: the surrounding document is the context that
    /// matters — bigger caret window + document-head anchoring.
    var documentProfile: Bool = false
    /// Overrides how many chars before the caret are read (nil = the global
    /// `contextChars` setting). Document apps get a bigger window.
    var inputContextChars: Int?
}

// MARK: - Profile classification + plain-English summary (Settings transparency)

extension AppPolicy {
    enum Profile: String {
        case chat = "Chat"
        case document = "Document"
        case codeEditor = "Code editor"
        case browser = "Browser"
        case terminal = "Terminal"
        case disabled = "Disabled"
        case standard = "Standard"
    }

    /// The effective profile, derived from the RESOLVED policy (so user overrides
    /// show through) — powers the badge in the Apps list.
    var profile: Profile {
        if !isEnabled { return .disabled }
        if terminalAgentOnly { return .terminal }
        if chatPanelsOnly { return .codeEditor }
        if isConversationApp { return .chat }
        if documentProfile { return .document }
        if isBrowser { return .browser }
        return .standard
    }

    /// Plain-English, always-true-to-the-resolved-policy description of what
    /// TabType does in this app — shown in the Apps pane so none of the per-app
    /// behavior is invisible "trickery".
    var summaryLines: [String] {
        guard isEnabled else { return ["Completions are turned off for this app."] }
        var lines: [String] = []
        if let predictionStyle { lines.append("Uses the \(predictionStyle.rawValue.capitalized) prediction style.") }
        if let completionLength { lines.append("Suggests up to \(completionLength.wordLimit) words at a time.") }
        if textMirror {
            lines.append("Shows the current line and suggestion together in a floating preview.")
        } else if let suggestionDisplayStyle {
            lines.append(suggestionDisplayStyle.explanation)
        }
        if isBrowser { lines.append("Applies website rules to the current tab.") }
        if terminalAgentOnly { lines.append("Shows suggestions only inside an AI agent’s prompt.") }
        if chatPanelsOnly { lines.append("Shows suggestions only in sidebar chats.") }
        if documentProfile {
            lines.append("Reads the opening lines of the document and text around the cursor.")
        }
        let cap = (screenContextCap ?? AppPolicyStore.defaultContextCap).formatted()
        if transcriptViaAX {
            lines.append("Uses Accessibility to read visible messages without taking screenshots.")
            lines.append("Includes up to \(cap) characters of conversation in each prediction.")
        } else if isConversationApp {
            lines.append("Conversation reading and screen context are off for this chat.")
        } else if includesScreenContext {
            lines.append("If screen context is on, uses up to \(cap) characters near the cursor.")
        }
        if laggyCaret {
            lines.append("Waits for a brief pause to align suggestions with your text.")
        }
        if insertion.chunkSize == -1 {
            lines.append("Types the first word and pastes the rest.")
        } else if insertion.chunkSize == 0 || (insertion.chunkSize == nil && insertionStrategy == .paste) {
            lines.append("Pastes accepted text.")
        }
        if !allowsMidLine {
            lines.append("Suggests text only at the end of a line.")
        }
        if disableTabKey {
            lines.append("Reserves Tab for this app.")
        }
        if !customInstructions.isEmpty {
            lines.append("Uses custom instructions for this app.")
        }
        return lines
    }
}

/// A user-editable per-app behavior override. `nil` fields defer to TabType's
/// built-in default (or the global setting, for autocorrect).
struct AppOverride: Codable, Equatable {
    var enabled: Bool?
    var midLineEnabled: Bool?
    var autocorrectEnabled: Bool?
    var disableTabKey: Bool?
    var improveCompatibility: Bool = false
    var customInstructions: String = ""
    /// Read visible messages through Accessibility. nil = built-in default.
    var readConversation: Bool?
    /// "small" / "large" screen-context budget override; nil = default.
    var contextSize: String?
    /// Ghost text size multiplier (e.g. 0.95); nil = default.
    var ghostFontScale: Double?
    /// Ghost text vertical nudge in points (+ = down); nil = default.
    var ghostVerticalOffset: Double?
    /// Learn from what's written in this app; nil = follow the global setting.
    var learnFromWriting: Bool?
    /// Show suggestions in a floating mirror of the line instead of inline.
    var textMirror: Bool?
    /// Suggest even in small fields (search boxes etc.).
    var ignoreSizeThresholds: Bool?
    /// Insertion workarounds (see `InsertionOptions`).
    var insertionChunkSize: Int?
    var nonBreakingSpaces: Bool?
    var spaceKeyEvents: Bool?
    var pasteMatchStyle: Bool?
    var backspaceAfterPaste: Bool?
    var straightQuotes: Bool?
    /// Grey ghost text instead of the app's own text colour.
    var greySuggestion: Bool?
    /// Optional string keeps unknown future style values from breaking decoding
    /// of the whole override (including an explicit app disable).
    var predictionStyle: String?
    var completionLength: String?
    var suggestionDisplayStyle: String?

    /// Keep the existing mirror flag readable by older Macs, but expose a
    /// single choice so a mirror and an inline preference cannot compete.
    enum DisplayChoice: Hashable {
        case inherit, style(SuggestionDisplayStyle), mirror
    }

    var displayChoice: DisplayChoice {
        get {
            if textMirror == true { return .mirror }
            if let style = suggestionDisplayStyle.flatMap(SuggestionDisplayStyle.init(rawValue:)) {
                return .style(style)
            }
            return .inherit
        }
        set {
            textMirror = newValue == .mirror ? true : nil
            if case let .style(style) = newValue { suggestionDisplayStyle = style.rawValue }
            else { suggestionDisplayStyle = nil }
        }
    }

    var isDefault: Bool {
        enabled == nil && midLineEnabled == nil && autocorrectEnabled == nil
            && disableTabKey == nil && !improveCompatibility && customInstructions.isEmpty
            && readConversation == nil && contextSize == nil
            && ghostFontScale == nil && ghostVerticalOffset == nil && learnFromWriting == nil
            && textMirror == nil && ignoreSizeThresholds == nil
            && insertionChunkSize == nil && nonBreakingSpaces == nil && spaceKeyEvents == nil
            && pasteMatchStyle == nil && backspaceAfterPaste == nil && straightQuotes == nil
            && greySuggestion == nil && predictionStyle == nil
            && completionLength == nil && suggestionDisplayStyle == nil
    }
}

@MainActor
enum AppPolicyStore {
    /// User-configured per-app overrides, keyed by bundle id. Set by `AppSettings`.
    static var userOverrides: [String: AppOverride] = [:]
    /// Password managers — completions fully disabled (safety).
    private static let passwordManagers: Set<String> = [
        "com.1password.1password", "com.1password.1password7",
        "com.agilebits.onepassword7", "com.apple.Passwords",
        "com.bitwarden.desktop", "com.dashlane.Dashlane",
        "com.callpod.keepermac", "com.lastpass.LastPass",
    ]

    static func isProtected(_ id: String) -> Bool { passwordManagers.contains(id) }

    /// Terminals — suggestions only inside an AI agent's prompt (see
    /// `TerminalPrompt`), never at the shell.
    private static let terminals: Set<String> = [
        "com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable",
        "com.mitchellh.ghostty", "io.alacritty", "net.kovidgoyal.kitty",
        "com.github.wez.wezterm",
    ]

    /// Apps that need clipboard paste for reliable insertion.
    private static let pasteApps: Set<String> = [
        "com.tinyspeck.slackmacgap", "com.google.Chrome", "com.microsoft.VSCode",
        "notion.id", "md.obsidian",
    ]

    /// Code editors: prose autocomplete in the MAIN EDITOR collides with actual
    /// code completion — activate only in sidebar chat inputs (the Cotypist
    /// behavior documented on its compatibility page).
    private static let codeEditorApps: Set<String> = [
        "com.microsoft.VSCode", "com.todesktop.230313mzl4w4u92" /* Cursor */,
        "com.exafunction.windsurf", "com.apple.dt.Xcode",
    ]
    private static let codeEditorBundlePrefixes = ["com.jetbrains."]

    /// These clients have both chat context and delayed caret updates. Keep the
    /// two ChatGPT bundle identifiers together across app versions.
    private static let delayedChatComposers: Set<String> = [
        "com.openai.codex", "com.openai.chat",
        "com.anthropic.claudefordesktop", "com.tinyspeck.slackmacgap",
        "com.hnc.Discord", "net.whatsapp.WhatsApp",
        "com.microsoft.teams", "com.microsoft.teams2",
        "org.whispersystems.signal-desktop", "im.riot.app", "im.beeper",
        "Mattermost.Desktop", "org.zulip.zulip-electron", "com.facebook.archon",
    ]

    private static let laggyCaretApps = delayedChatComposers.union([
        "notion.id", "md.obsidian", "com.microsoft.VSCode",
        "com.spotify.client", "com.figma.Desktop", "us.zoom.xos",
    ])

    private static let chatApps = delayedChatComposers.union([
        "com.apple.MobileSMS", "ru.keepcoder.Telegram", "org.telegram.desktop",
        "com.skype.skype", "com.google.Chat",
    ])

    /// Chat context budget (chars of transcript reaching the prompt).
    nonisolated static let chatContextCap = 1400
    /// Default screen-context budget for everything else.
    nonisolated static let defaultContextCap = 700
    /// Most characters a capture keeps in screen memory. The prompt still gets at
    /// most the app's context budget; the extra lets relevant older lines be chosen.
    nonisolated static let captureLookaheadLimit = 3000

    /// Characters a capture keeps: three times the prompt budget up to
    /// `captureLookaheadLimit`, or exactly the budget when the user limited it.
    nonisolated static func captureBudget(cap: Int, userLimited: Bool) -> Int {
        guard cap > 0 else { return 0 }
        return userLimited ? cap : max(cap, min(captureLookaheadLimit, cap * 3))
    }

    /// Recognize specific chat services without treating e.g. all of google.com
    /// or openai.com as chat. Website rules may still turn reading off.
    static let chatDomains: Set<String> = [
        "claude.ai", "chatgpt.com", "chat.openai.com", "gemini.google.com",
        "web.whatsapp.com", "web.telegram.org", "discord.com", "app.slack.com",
        "messenger.com", "teams.microsoft.com", "teams.cloud.microsoft", "teams.live.com",
        "chat.google.com", "chat.deepseek.com", "aistudio.google.com",
        "poe.com", "perplexity.ai",
    ]

    /// Long-form writing apps: the document itself is the context — read a much
    /// bigger window around the caret and anchor with the document's opening.
    private static let documentApps: Set<String> = [
        "com.apple.Notes", "com.apple.iWork.Pages", "com.microsoft.Word",
        "com.apple.TextEdit", "com.lukilabs.lukiapp" /* Craft */,
        "net.shinyfrog.bear", "com.ulyssesapp.mac", "pro.writer.mac" /* iA Writer */,
        "abnerworks.Typora", "com.literatureandlatte.scrivener3",
        "md.obsidian", "notion.id",
    ]

    static func policy(forBundleId id: String?) -> AppPolicy {
        guard let id else { return AppPolicy() }
        return policy(forBundleId: id, applying: userOverrides[id])
    }

    private static func policy(forBundleId id: String, applying override: AppOverride?) -> AppPolicy {
        if isProtected(id) {
            return AppPolicy(isEnabled: false)
        }
        var policy = AppPolicy()
        policy.isBrowser = ContentAccessPolicy.isBrowser(id)
        policy.terminalAgentOnly = terminals.contains(id)
        if pasteApps.contains(id) { policy.insertionStrategy = .paste }
        if chatApps.contains(id) {
            configureChat(&policy, read: true)
        }
        if documentApps.contains(id) {
            policy.documentProfile = true
            policy.inputContextChars = 2000
        }
        // Electron/web apps: AX caret bounds lag behind the real caret while
        // typing — present only after a typing pause, and never mid-line (the
        // after-text position can't be trusted enough to avoid overlap there).
        if laggyCaretApps.contains(id) {
            policy.laggyCaret = true
            policy.allowsMidLine = false
        }
        if codeEditorApps.contains(id)
            || codeEditorBundlePrefixes.contains(where: { id.hasPrefix($0) }) {
            policy.chatPanelsOnly = true
        }
        switch id {
        case "com.apple.Safari": policy.fontFactor = 0.98
        case "com.google.Chrome": policy.fontFactor = 1.0
        default: break
        }

        if let o = override {
            if let e = o.enabled { policy.isEnabled = e }
            if let m = o.midLineEnabled { policy.allowsMidLine = m }
            if let d = o.disableTabKey { policy.disableTabKey = d }
            policy.autocorrectOverride = o.autocorrectEnabled
            if o.improveCompatibility { policy.insertionStrategy = .paste }
            policy.customInstructions = o.customInstructions
            applySuggestionOverrides(o, to: &policy)
            policy.learnFromWriting = o.learnFromWriting
            if let scale = o.ghostFontScale { policy.fontFactor *= scale }
            if let offset = o.ghostVerticalOffset { policy.verticalOffset += offset }
            if let ignore = o.ignoreSizeThresholds { policy.ignoreSizeThresholds = ignore }
            policy.insertion.chunkSize = o.insertionChunkSize
            policy.insertion.nonBreakingSpaces = o.nonBreakingSpaces ?? false
            policy.insertion.spaceKeyEvents = o.spaceKeyEvents ?? false
            policy.insertion.pasteMatchStyle = o.pasteMatchStyle ?? false
            policy.insertion.backspaceAfterPaste = o.backspaceAfterPaste ?? false
            policy.insertion.straightQuotes = o.straightQuotes ?? false
            if let grey = o.greySuggestion { policy.greySuggestion = grey }
            applyContextOverrides(o, to: &policy)
        }
        return policy
    }

    /// Context budget before applying any user preferences.
    static func builtinContextCap(forBundleId id: String?) -> Int {
        guard let id else { return defaultContextCap }
        return policy(forBundleId: id, applying: nil).screenContextCap ?? defaultContextCap
    }

    /// The value the picker would select if only the context size were reset.
    static func defaultContextCap(forBundleId id: String) -> Int {
        var preferences = userOverrides[id]
        preferences?.contextSize = nil
        return policy(forBundleId: id, applying: preferences).screenContextCap ?? defaultContextCap
    }

    private static func configureChat(_ policy: inout AppPolicy, read: Bool) {
        guard !policy.terminalAgentOnly else { return }
        policy.conversationMode = read ? .visibleMessages : .isolated
        if policy.screenContextCap == nil { policy.screenContextCap = chatContextCap }
    }

    /// Apply only recognized choices, so a missing or future website value
    /// inherits the browser's choice just like an app inherits General.
    private static func applySuggestionOverrides(_ o: AppOverride, to policy: inout AppPolicy) {
        if let style = o.predictionStyle.flatMap(PredictionStyle.init(rawValue:)) { policy.predictionStyle = style }
        if let length = o.completionLength.flatMap(CompletionLength.init(rawValue:)) { policy.completionLength = length }
        switch o.displayChoice {
        case .inherit:
            if o.textMirror == false { policy.textMirror = false }
        case .style(let style):
            policy.suggestionDisplayStyle = style
            policy.textMirror = false
        case .mirror:
            policy.suggestionDisplayStyle = nil
            policy.textMirror = true
        }
    }

    /// The user-facing context knobs (Apps pane): promote any app to full chat
    /// treatment, or resize its context budget.
    private static func applyContextOverrides(_ o: AppOverride, to policy: inout AppPolicy) {
        guard !policy.terminalAgentOnly else { return }
        if let read = o.readConversation, read || policy.isConversationApp {
            configureChat(&policy, read: read)
        }
        switch o.contextSize {
        case "small": policy.screenContextCap = 300; policy.userLimitedContext = true
        case "large": policy.screenContextCap = chatContextCap; policy.userLimitedContext = false
        default: break
        }
    }

    /// Overrides keyed by website host use a `domain:` prefix in the same store.
    static func domainKey(_ host: String) -> String {
        "domain:" + (WebsiteRule.host(from: host) ?? host.lowercased())
    }

    /// Policy for a bundle id AND the current website — the domain override is
    /// applied last (most specific wins). `host` matches exactly or by suffix
    /// ("mail.google.com" matches an override for "google.com").
    static func policy(forBundleId id: String?, host: String?) -> AppPolicy {
        var policy = policy(forBundleId: id)
        guard let rawHost = host, let host = WebsiteRule.host(from: rawHost) else { return policy }
        // Built-in web-chat services get the full chat treatment (before user
        // domain overrides, which stay the most specific and win last).
        if chatDomains.contains(where: { host == $0 || host.hasSuffix("." + $0) }) {
            let read = id.flatMap { userOverrides[$0]?.readConversation } ?? true
            configureChat(&policy, read: read)
        }
        let matches = userOverrides.compactMap { key, value -> (String, String, AppOverride)? in
            guard key.hasPrefix("domain:"),
                  let domain = WebsiteRule.host(from: String(key.dropFirst("domain:".count))),
                  WebsiteRule.matches(host: host, rule: domain) else { return nil }
            return (domain, key, value)
        }.sorted {
            if $0.0.count != $1.0.count { return $0.0.count > $1.0.count }
            // Equivalent legacy spellings cannot defeat an explicit denial.
            if ($0.2.enabled == false) != ($1.2.enabled == false) { return $0.2.enabled == false }
            return $0.1 < $1.1
        }
        if let (_, _, o) = matches.first {
            // A website can further restrict an app, never undo an app denial.
            if o.enabled == false { policy.isEnabled = false }
            if let m = o.midLineEnabled { policy.allowsMidLine = m }
            applySuggestionOverrides(o, to: &policy)
            if let learn = o.learnFromWriting, policy.learnFromWriting != false { policy.learnFromWriting = learn }
            if !o.customInstructions.isEmpty {
                policy.customInstructions = policy.customInstructions.isEmpty
                    ? o.customInstructions
                    : policy.customInstructions + " " + o.customInstructions
            }
            applyContextOverrides(o, to: &policy)
        }
        return policy
    }
}
