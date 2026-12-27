import SwiftUI
import AppKit
import Combine
import TabTypeKit

struct ContextPane: View {
    @EnvironmentObject private var settings: AppSettings
    @State private var screenPermission = ScreenContextProvider.shared.hasPermission()

    var body: some View {
        SettingsPage {
            SettingsSection("Conversation context", link: PaneLink(title: "Review Apps and Websites", destination: .apps)) {
                SettingDescription(title: "Accessibility",
                    detail: "Supported chats can use visible messages even when screenshots are off. Choose which apps can read conversations in Apps.")
            }
            SettingsSection("Screen Recording", link: PaneLink(title: "Check Permissions", destination: .setup)) {
                Toggle(isOn: $settings.useScreenContext) {
                    SettingDescription(title: "Read nearby text from screenshots",
                        detail: "Recognize text in the active window to improve suggestions. Screenshots stay on this Mac and are discarded after processing.")
                }
                Toggle(isOn: $settings.useScreenshotAppearance) {
                    SettingDescription(title: "Match suggestion appearance",
                        detail: "Sample the area around the cursor to match text color and position. This works separately from reading text. macOS may show a recording indicator.")
                }
                if !screenPermission && (settings.useScreenContext || settings.useScreenshotAppearance) {
                    SettingsRow("Screen Recording access needed", detail: "macOS requires permission for either screenshot feature.") {
                        Button("Allow Screen Recording…") {
                            _ = ScreenContextProvider.shared.requestPermission()
                            screenPermission = ScreenContextProvider.shared.hasPermission()
                        }
                    }
                }
            }
            SettingsSection("Clipboard") {
                Toggle(isOn: $settings.useClipboardContext) {
                    SettingDescription(title: "Use clipboard for context",
                        detail: "Include recent clipboard text in local suggestions. It may contain sensitive information.")
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            screenPermission = ScreenContextProvider.shared.hasPermission()
        }
    }
}

/// Toggles for the inline text tools (autocorrect + macros). Emoji has its own
/// dedicated sidebar section (`EmojiPane`).
struct TextToolsPane: View {
    @EnvironmentObject var settings: AppSettings

    var body: some View {
        SettingsPage {
            SettingsSection("Alternatives and synonyms") {
                Toggle(isOn: $settings.alternativesAfterDelay) {
                    SettingDescription(title: "Show alternatives with a bubble after a pause",
                                       detail: "Shows numbered choices when there are at least two words to choose from. Press \(settings.wordAlternativesKey.hint) to request choices anytime.")
                }
                Toggle("Show synonyms for selected words after a pause", isOn: $settings.synonymsAfterDelay)
                HStack {
                    Text("Delay")
                    Spacer()
                    Slider(value: $settings.labsDelay, in: 0.5...4, step: 0.5)
                        .frame(width: 150)
                        .accessibilityLabel("Alternatives and synonyms delay")
                        .accessibilityValue(String(format: "%.1f seconds", settings.labsDelay))
                    Text(String(format: "%.1f s", settings.labsDelay)).monospacedDigit()
                        .foregroundStyle(.secondary).frame(width: 44, alignment: .trailing)
                }
                .disabled(!settings.alternativesAfterDelay && !settings.synonymsAfterDelay)
            }
            SettingsSection("Autocorrect") {
                Toggle(isOn: $settings.autocorrectEnabled) {
                    SettingDescription(title: "Fix typos automatically",
                                       detail: "Fix spelling as you type or accept suggestions. Press Backspace once within five seconds to undo.")
                }
                .onChange(of: settings.autocorrectEnabled) { _, on in
                    if on { SpellChecker.shared.loadIfNeeded(language: settings.autocorrectLanguage) }
                }
                Toggle(isOn: $settings.skipOnTypo) {
                    SettingDescription(title: "Pause suggestions on typos",
                                       detail: "Pause unless TabType can confidently fix the word when you accept.")
                }
                .onChange(of: settings.skipOnTypo) { _, on in
                    if on { SpellChecker.shared.loadIfNeeded(language: settings.autocorrectLanguage) }
                }
                SettingsRow("Language") {
                    Picker("Language", selection: $settings.autocorrectLanguage) {
                        Section("Western") {
                            ForEach(["en", "es", "fr", "de", "it", "pt"], id: \.self) {
                                Text(SpellChecker.displayName($0)).tag($0)
                            }
                        }
                        Section("Indian") {
                            ForEach(["hi", "bn", "ta", "te", "ml", "ur"], id: \.self) {
                                Text(SpellChecker.displayName($0)).tag($0)
                            }
                        }
                    }
                    .disabled(!settings.autocorrectEnabled && !settings.skipOnTypo)
                    .onChange(of: settings.autocorrectLanguage) { _, lang in
                        SpellChecker.shared.loadIfNeeded(language: lang)
                    }
                }
            }
            SettingsSection("Macros") {
                Toggle(isOn: $settings.macrosEnabled) {
                    SettingDescription(title: "Inline macros",
                                       detail: "Type a command and press \(settings.acceptWordKey.hint) to insert the result.")
                }
                Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 8) {
                    macroRow("/date, /time, /now", "current date / time")
                    macroRow("/uuid, /dice, /coin", "random value")
                    macroRow("/random 100", "random 0–100")
                    macroRow("/10km->mi", "unit conversion")
                    macroRow("/2+2*3", "arithmetic")
                }
                .font(InterfaceFont.secondary)
                .padding(.vertical, 4)
            }
        }
    }

    private func macroRow(_ cmd: String, _ desc: String) -> some View {
        GridRow {
            Text(cmd).monospaced().foregroundStyle(.primary)
            Text(desc).foregroundStyle(.secondary)
        }
    }
}

struct ShortcutsPane: View {
    @EnvironmentObject var settings: AppSettings

    var body: some View {
        SettingsPage {
            SettingsSection("While typing") {
                KeyRecorderRow(title: "Accept word", binding: $settings.acceptWordKey,
                               detail: "Hold Option with the accept key to pass it through to the app.")
                KeyRecorderRow(title: "Accept all", binding: $settings.acceptAllKey)
                KeyRecorderRow(title: "Dismiss", binding: $settings.dismissKey)
                KeyRecorderRow(title: "Word alternatives", binding: $settings.wordAlternativesKey)
                KeyRecorderRow(title: "Request a suggestion", binding: $settings.forceActivateKey)
            }
            SettingsSection("App controls") {
                KeyRecorderRow(title: "Pause in current app (5 min)", binding: $settings.appPauseKey)
                KeyRecorderRow(title: "Toggle TabType", binding: $settings.toggleKey, allowNone: true)
            }
            SettingsSection("Accepting a word") {
                Toggle("Include trailing space", isOn: $settings.includeTrailingSpace)
                Toggle(isOn: $settings.includeTrailingPunctuation) {
                    SettingDescription(title: "Include trailing punctuation",
                                       detail: "When off, press the accept key again to insert punctuation.")
                }
            }
            SettingsSection("Behavior") {
                SettingsRow("When you dismiss a suggestion") {
                    SettingsChoice("When you dismiss a suggestion", selection: $settings.escapeBehavior, options: [
                        ("dismiss", "Dismiss the suggestion"),
                        ("pause", "Pause suggestions briefly")
                    ])
                }
            }
        }
    }
}

/// A row that records a key combination when focused.
private struct KeyRecorderRow: View {
    let title: String
    @Binding var binding: KeyBinding
    var allowNone: Bool = false
    var detail: String? = nil

    var body: some View {
        HStack(spacing: 8) {
            if let detail { SettingDescription(title: title, detail: detail) }
            else { Text(title) }
            Spacer(minLength: 8)
            if allowNone && binding.isSet {
                Button("Clear") { binding = .unset }
                    .buttonStyle(.borderless)
                    .font(InterfaceFont.secondary)
                    .accessibilityLabel("Clear " + title + " shortcut")
            }
            KeyRecorder(binding: $binding)
                .frame(width: 108)
                .accessibilityLabel(title)
                .accessibilityValue(binding.hint)
        }
    }
}

/// An NSView-backed recorder that captures the next key + modifiers.
private struct KeyRecorder: NSViewRepresentable {
    @Binding var binding: KeyBinding

    func makeNSView(context: Context) -> RecorderButton {
        let b = RecorderButton()
        b.onCapture = { self.binding = $0 }
        b.binding = binding
        return b
    }
    func updateNSView(_ nsView: RecorderButton, context: Context) {
        nsView.binding = binding
        nsView.refreshTitle()
    }

    final class RecorderButton: NSButton {
        var binding: KeyBinding = .unset
        var onCapture: ((KeyBinding) -> Void)?
        private var recording = false

        init() {
            super.init(frame: .zero)
            bezelStyle = .rounded
            font = InterfaceFont.menu
            setButtonType(.momentaryPushIn)
            target = self
            action = #selector(startRecording)
            refreshTitle()
        }
        required init?(coder: NSCoder) { fatalError() }

        func refreshTitle() {
            title = recording ? "Press keys…" : binding.hint
        }

        @objc private func startRecording() {
            recording = true
            refreshTitle()
            window?.makeFirstResponder(self)
        }

        override var acceptsFirstResponder: Bool { true }

        override func resignFirstResponder() -> Bool {
            guard super.resignFirstResponder() else { return false }
            recording = false
            refreshTitle()
            return true
        }

        override func keyDown(with event: NSEvent) {
            guard recording else { super.keyDown(with: event); return }
            let b = KeyBinding(keyCode: Int(event.keyCode),
                               flags: cgFlags(from: event.modifierFlags))
            recording = false
            binding = b
            onCapture?(b)
            refreshTitle()
        }

        private func cgFlags(from m: NSEvent.ModifierFlags) -> CGEventFlags {
            var f: CGEventFlags = []
            if m.contains(.command) { f.insert(.maskCommand) }
            if m.contains(.shift) { f.insert(.maskShift) }
            if m.contains(.option) { f.insert(.maskAlternate) }
            if m.contains(.control) { f.insert(.maskControl) }
            return f
        }
    }
}

/// Sync between Macs (iCloud Drive, end-to-end encrypted with a passphrase).
struct SyncSection: View {
    @ObservedObject var sync: SyncManager
    @State private var passphrase = ""

    var body: some View {
        SettingsSection("Sync between Macs") {
            Toggle(isOn: Binding(get: { sync.enabled }, set: { sync.enabled = $0 })) {
                SettingDescription(title: "Sync with iCloud Drive",
                                   detail: "Share encrypted settings and saved writing between your Macs.")
            }
            if sync.enabled {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Use the same passphrase of at least 12 characters on each Mac. Each Mac saves it in its own Keychain.")
                        .font(InterfaceFont.secondary).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack {
                        SecureField(sync.hasPassphrase ? "New passphrase" : "Sync passphrase", text: $passphrase)
                            .accessibilityLabel("Sync passphrase")
                        Button("Save") { sync.setPassphrase(passphrase); passphrase = "" }
                            .disabled(passphrase.count < 12)
                    }
                }
                HStack(spacing: 12) {
                    Text(sync.status).font(InterfaceFont.secondary).foregroundStyle(.secondary)
                    Spacer()
                    Button("Sync Now") { sync.syncNow() }
                }
            }
        }
    }
}

struct PersonalizationPane: View {
    let store: WritingStore
    let sync: SyncManager
    @EnvironmentObject private var settings: AppSettings
    @State private var resetInstructions = false

    var body: some View {
        SettingsPage {
            preferences
            learning
            WritingPrivacyControls(store: store)
            SyncSection(sync: sync)
        }
    }

    private var preferences: some View {
        SettingsSection("Writing profile") {
            profileField("Your name", hint: "Optional", text: $settings.authorName, lines: 1...1)
            profileField("Writing style", hint: "Concise, friendly, British spelling", text: $settings.writingStyle, lines: 1...4)
            profileField("Custom instructions", hint: "Prefer plain words. Avoid exclamation marks.",
                         text: $settings.customInstructions, lines: 2...5)
            HStack(spacing: 16) {
                Text("Your local model uses these preferences. Optional sync shares them between Macs.")
                    .font(InterfaceFont.secondary).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button("Reset to Default…") { resetInstructions = true }
                    .confirmationDialog("Restore your account name and clear your style and instructions?",
                                        isPresented: $resetInstructions) {
                        Button("Reset Preferences", role: .destructive) {
                            settings.authorName = NSFullUserName()
                            settings.writingStyle = ""
                            settings.customInstructions = ""
                        }
                    }
            }
        }
    }

    private func profileField(_ title: String, hint: String, text: Binding<String>, lines: ClosedRange<Int>) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            Text(title).frame(width: 138, alignment: .leading)
            TextField(hint, text: text, axis: lines.upperBound == 1 ? .horizontal : .vertical)
                .lineLimit(lines)
                .accessibilityLabel(title)
        }
    }

    private var learning: some View {
        SettingsSection("Saved writing", link: PaneLink(title: "Manage Learning by App", destination: .apps)) {
            Toggle(isOn: $settings.collectTypingHistory) {
                SettingDescription(title: "Learn from what I write",
                    detail: "Save encrypted writing to reuse familiar phrases. Undo the same correction twice to remember your spelling on this Mac. In chats, spelling preferences require a stable conversation ID. Filters can miss sensitive details.")
            }
            SettingsRow("Reuse learned phrases from",
                        detail: "Choose All apps to reuse general writing across apps. Messages stay with their conversation in either mode.") {
                SettingsChoice("Reuse learned phrases from", selection: $settings.personalizationScope, options: [
                    (PersonalizationScope.currentApp, "This app or website"),
                    (PersonalizationScope.allApps, "All apps")
                ])
            }
            SettingsRow("Personalization strength",
                        detail: "Repeated edits can help newer wording win over an older phrase. Gentle always asks the model to confirm a suggestion.") {
                Picker("Personalization strength", selection: $settings.personalizationStrength) {
                    Text("Gentle").tag("gentle")
                    Text("Balanced").tag("balanced")
                    Text("Strong").tag("strong")
                }
                .pickerStyle(.segmented)
            }
            Toggle(isOn: $settings.recordWithoutAccepts) {
                SettingDescription(title: "Learn even when I accept no suggestion",
                    detail: "When off, TabType learns only from drafts or messages where you accepted a suggestion. It uses the edited text, including your corrections.")
            }
            LearnedWritingRow(store: store)
        }
    }
}

struct EmojiPane: View {
    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        SettingsPage {
            SettingsSection("Suggestions") {
                Toggle(isOn: $settings.emojiEnabled) {
                    SettingDescription(title: "Suggest emoji", detail: "Type a colon and a name. Use ↑ and ↓ to choose an emoji.")
                }
                HStack(spacing: 10) {
                    Text(":rocket").monospaced()
                    Image(systemName: "arrow.right").foregroundStyle(.secondary)
                    Text("🚀").font(InterfaceFont.title)
                    Spacer()
                    KeyHint(key: settings.acceptWordKey, action: "Insert")
                }
                Toggle("Convert emoticons to emoji", isOn: $settings.emoticonsEnabled)
            }
            SettingsSection("Customization") {
                SettingsRow("Preferred skin tone", detail: "Applies to emoji that support skin tones.") {
                    SettingsChoice("Preferred skin tone", selection: $settings.emojiSkinTone, options: SkinTone.allCases.map { ($0.rawValue, $0.label) })
                }
                SettingsRow("Preferred gender") {
                    SettingsChoice("Preferred gender", selection: $settings.emojiGender, options: [
                        ("any", "No preference"),
                        ("neutral", "Gender-neutral"),
                        ("woman", "Woman"),
                        ("man", "Man")
                    ])
                }
                Toggle("Include the gender-neutral variant", isOn: $settings.emojiIncludeNeutral)
                    .disabled(settings.emojiGender == "any" || settings.emojiGender == "neutral")
            }
        }
    }
}

struct StatisticsPane: View {
    @ObservedObject var stats: Statistics
    @State private var confirmingReset = false

    var body: some View {
        SettingsPage {
            usage
            performance
            SettingsSection("Data on this Mac") {
                SettingsRow("Usage history", detail: "Daily activity, usage counts and response times stay on this Mac.") {
                    Button("Reset Statistics…", role: .destructive) { confirmingReset = true }
                        .confirmationDialog("Clear daily activity, usage counts and response times?", isPresented: $confirmingReset) {
                            Button("Reset Statistics", role: .destructive) { stats.reset() }
                        }
                }
            }
        }
    }

    private var usage: some View {
        SettingsSection("Since last reset", link: PaneLink(title: "Daily Activity", destination: .dashboard)) {
            HStack(spacing: 18) {
                metric("Words completed", stats.wordsCompleted)
                Divider()
                metric("Suggestions shown", stats.suggestionsShown)
                Divider()
                metric("Accepts", stats.suggestionsAccepted)
            }
            .padding(.vertical, 6)
            if stats.suggestionsShown == 0 {
                Text("Your first suggestion starts the count. Accept a word or a whole suggestion to see your writing breakdown.")
                    .font(InterfaceFont.secondary).foregroundStyle(.secondary)
            }
            acceptanceBreakdown
            valueRow("Accepts per suggestion", detail: "Accepting a suggestion one word at a time can count as several accepts.",
                     value: stats.suggestionsShown == 0 ? "—" : stats.acceptanceRate.formatted(.number.precision(.fractionLength(2))))
        }
    }

    private var acceptanceBreakdown: some View {
        let single = stats.singleWordAccepts
        let multi = stats.multiWordAccepts
        let total = Double(single) + Double(multi)
        return VStack(spacing: 10) {
            HStack {
                Text("One word")
                Text(single.formatted()).monospacedDigit().fontWeight(.medium)
                Spacer()
                Text("Several words")
                Text(multi.formatted()).monospacedDigit().fontWeight(.medium)
            }
            if total > 0 {
                GeometryReader { proxy in
                    HStack(spacing: 0) {
                        Color.accentColor.frame(width: proxy.size.width * CGFloat(Double(single) / total))
                        Color.secondary.opacity(0.30)
                    }
                    .clipShape(Capsule())
                }
                .frame(height: 6)
                .accessibilityHidden(true)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("One word accepted \(single) times. Several words accepted \(multi) times.")
    }

    private var performance: some View {
        let latency = stats.latencyPercentiles
        let count = stats.latencySamples.count
        let sample = switch count {
        case 0: "Timing starts when your first suggestion appears."
        case 1: "The time it took to show your first suggestion."
        default: "The middle wait time for the last \(count.formatted()) suggestions."
        }
        return SettingsSection("Performance") {
            valueRow("Typical response", detail: sample,
                     value: latency.map { "\($0.p50.formatted()) ms" } ?? "—")
            valueRow("95th percentile", detail: "About 95% of recent suggestions appeared within this time.",
                     value: latency.map { "\($0.p95.formatted()) ms" } ?? "—")
            valueRow("Suggestions per request", value: (stats.funnel[.requested] ?? 0) == 0
                     ? "—" : stats.showRate.formatted(.number.precision(.fractionLength(2))))
            DisclosureGroup("Suggestion details") {
                VStack(alignment: .leading, spacing: 12) {
                    Text("See which suggestions were filtered out or arrived after the text changed.")
                        .font(InterfaceFont.secondary).foregroundStyle(.secondary)
                    ForEach(Statistics.FunnelEvent.allCases, id: \.rawValue) { event in
                        valueRow(event.label, value: (stats.funnel[event] ?? 0).formatted())
                    }
                }
                .padding(.top, 10)
            }
        }
    }

    private func valueRow(_ title: String, detail: String? = nil, value: String) -> some View {
        HStack(spacing: 16) {
            if let detail { SettingDescription(title: title, detail: detail) }
            else { Text(title) }
            Spacer(minLength: 0)
            Text(value).monospacedDigit().fixedSize()
        }
        .accessibilityElement(children: .combine)
    }

    private func metric(_ title: String, _ value: Int) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(value.formatted()).font(InterfaceFont.banner).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.7)
            Text(title).font(InterfaceFont.secondary).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

struct UpdatesSection: View {
    @ObservedObject var updater: Updater

    var body: some View {
        SettingsSection("Updates") {
            HStack(spacing: 12) {
                Text("Installed version")
                Spacer()
                Text(updater.currentVersion).monospacedDigit().foregroundStyle(.secondary)
                if !updater.isLocalFork {
                    Button("Check Now") { Task { await updater.check() } }
                        .disabled(updater.state.isBusy)
                }
            }
            if updater.isLocalFork {
                Text("This build uses verified local updates. Upstream releases cannot replace it.")
                    .font(InterfaceFont.secondary).foregroundStyle(.secondary)
            } else if let release = updater.state.availableRelease {
                HStack(spacing: 14) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("TabType \(release.version) is available").font(InterfaceFont.heading)
                        Button("Release Notes") { NSWorkspace.shared.open(release.page) }
                            .buttonStyle(.link)
                    }
                    Spacer(minLength: 0)
                    Button("Download & Install") { updater.install(release) }
                        .buttonStyle(.borderedProminent)
                        .disabled(updater.state.isBusy)
                }
            }
            switch updater.state {
            case .installing(let step):
                HStack { ProgressView().controlSize(.small); Text(step) }
            case .checking:
                HStack { ProgressView().controlSize(.small); Text("Checking…") }
            case .upToDate:
                Label("TabType is up to date.", systemImage: "checkmark.circle").foregroundStyle(.secondary)
            case .failed(let message, _):
                Label(message, systemImage: "exclamationmark.circle").foregroundStyle(.red)
            case .idle, .available:
                EmptyView()
            }
            Toggle(isOn: Binding(get: { updater.automatic }, set: { updater.automatic = $0 })) {
                SettingDescription(title: "Check for updates automatically",
                    detail: "TabType checks GitHub Releases and marks new versions in the menu bar. It verifies the download and signing identity before installation.")
            }
            .disabled(updater.isLocalFork)
        }
    }
}

struct AboutPane: View {
    let updater: Updater

    var body: some View {
        SettingsPage {
            HStack(spacing: 14) {
                if let icon = NSImage(named: "AppIcon") {
                    Image(nsImage: icon).resizable().frame(width: 48, height: 48).accessibilityHidden(true)
                } else {
                    PaneIcon(pane: .textTools).frame(width: 32, height: 32).accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text("TabType").font(InterfaceFont.title)
                    Text("Open-source autocomplete for macOS.")
                        .font(InterfaceFont.secondary).foregroundStyle(.secondary)
                    if let forkBuild = Bundle.main.object(forInfoDictionaryKey: "TabTypeForkBuild") as? String {
                        Text("Fork build \(forkBuild)")
                            .font(InterfaceFont.secondary).foregroundStyle(.secondary)
                        if let revision = Bundle.main.object(forInfoDictionaryKey: "TabTypeSourceRevision") as? String {
                            Text("Source \(revision)")
                                .font(InterfaceFont.secondary.monospaced()).foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                    }
                }
            }
            UpdatesSection(updater: updater)
            SettingsSection("Privacy") {
                Label("Suggestions run on this Mac without a TabType account.", systemImage: "lock.shield")
                Label("Optional iCloud sync shares encrypted settings and saved writing.", systemImage: "icloud")
                Label("Detected password and credential fields are excluded.", systemImage: "key.slash")
            }
            SettingsSection("Open source") {
                Text("TabType is available under the MIT license. Inspired by Cotypist.")
                    .font(InterfaceFont.secondary).foregroundStyle(.secondary)
            }
            SettingsSection("Third-party acknowledgments") {
                ForEach(Self.acknowledgments, id: \.name) { ack in
                    SettingDescription(title: ack.name, detail: ack.detail)
                }
            }
        }
    }

    private static let acknowledgments: [(name: String, detail: String)] = [
        ("llama.cpp", "Local inference runtime — ggml-org (MIT)"),
        ("Apple Vision", "On-device text recognition — Apple Inc."),
        ("Qwen3", "Downloadable local base models — Qwen / Alibaba (Apache-2.0)"),
        ("gemoji", "Emoji shortcode dataset — GitHub (MIT)"),
        ("FrequencyWords", "Autocorrect frequency lists — Hermit Dave (MIT)"),
        ("SymSpell algorithm", "Symmetric-delete spelling correction — Wolf Garbe (MIT)"),
    ]
}


/// How much writing TabType has learned from, with an erase button.
private struct LearnedWritingRow: View {
    @ObservedObject var store: WritingStore
    @State private var confirming = false
    @State private var eraseError: String?

    var body: some View {
        HStack {
            SettingDescription(title: store.documentCount == 0
                               ? "No saved writing yet"
                               : "\(store.documentCount.formatted()) saved · \(store.characterCount.formatted()) characters",
                               detail: "Turning learning off stops collection and reuse. Saved writing stays until it expires or you erase it.")
            Spacer()
            Button("Erase Saved Writing…", role: .destructive) { confirming = true }
                .disabled(store.documentCount == 0)
        }
        .alert("Could not erase all saved writing", isPresented: Binding(
            get: { eraseError != nil }, set: { if !$0 { eraseError = nil } })) {
                Button("OK") { eraseError = nil }
            } message: { Text(eraseError ?? "") }
        .confirmationDialog("Erase saved writing on this Mac and sync its deletion? Update all your Macs first. Offline copies and backups must be erased separately.", isPresented: $confirming) {
            Button("Erase", role: .destructive) {
                do { try store.eraseAll() }
                catch { eraseError = error.localizedDescription }
            }
        }
    }
}
