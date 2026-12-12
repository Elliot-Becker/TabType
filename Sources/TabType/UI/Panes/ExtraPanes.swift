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
                    detail: "Supported chats can use visible messages even when screenshots are off. Change Read conversation for each app in Apps.")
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
                    SettingDescription(title: "Show alternatives after a pause",
                                       detail: "Press \(settings.wordAlternativesKey.hint) to see alternatives without waiting.")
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
                                       detail: "Correct obvious typos when you finish a word. Password fields are excluded.")
                }
                .onChange(of: settings.autocorrectEnabled) { _, on in
                    if on { SpellChecker.shared.loadIfNeeded(language: settings.autocorrectLanguage) }
                }
                Toggle(isOn: $settings.skipOnTypo) {
                    SettingDescription(title: "Pause suggestions on typos",
                                       detail: "Wait until you correct the word at the cursor.")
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
                    Picker("When you dismiss a suggestion", selection: $settings.escapeBehavior) {
                        Text("Dismiss the suggestion").tag("dismiss")
                        Text("Pause suggestions briefly").tag("pause")
                    }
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
            HStack(spacing: 8) {
                KeyRecorder(binding: $binding)
                    .frame(width: 108)
                    .accessibilityLabel(title)
                    .accessibilityValue(binding.hint)
                if allowNone && binding.isSet {
                    Button("Clear") { binding = .unset }
                        .buttonStyle(.borderless)
                        .font(InterfaceFont.secondary)
                }
            }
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
    @ObservedObject private var sync = SyncManager.shared
    @State private var passphrase = ""

    var body: some View {
        SettingsSection("Sync between Macs") {
            Toggle("Sync with iCloud Drive", isOn: Binding(
                get: { sync.enabled }, set: { sync.enabled = $0 }))
            if sync.enabled {
                HStack {
                    SecureField(sync.hasPassphrase ? "New passphrase" : "Sync passphrase",
                                text: $passphrase)
                        .textFieldStyle(.roundedBorder)
                        .accessibilityLabel("Sync passphrase")
                    Button("Save") { sync.setPassphrase(passphrase); passphrase = "" }
                        .disabled(passphrase.count < 12)
                    Button("Sync Now") { sync.syncNow() }
                }
                if !sync.status.isEmpty {
                    Text(sync.status).font(InterfaceFont.secondary).foregroundStyle(.secondary)
                }
            }
            Text("Sync encrypts your settings and saved writing. Use the same passphrase of at least 12 characters on each Mac. Each Mac keeps it in its local keychain.")
                .font(InterfaceFont.secondary).foregroundStyle(.secondary)
        }
    }
}

struct PersonalizationPane: View {
    @EnvironmentObject var settings: AppSettings
    @State private var resetInstructions = false

    var body: some View {
        SettingsPage {
            SettingsSection("Writing preferences") {
                LabeledContent("Your name") {
                    TextField("Optional", text: $settings.authorName)
                        .textFieldStyle(.roundedBorder)
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text("Writing style")
                    TextField("Concise, friendly, British spelling", text: $settings.writingStyle, axis: .vertical)
                        .textFieldStyle(.roundedBorder)
                        .lineLimit(2...4)
                        .accessibilityLabel("Writing style")
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text("Custom instructions")
                    TextField("Avoid exclamation marks. Prefer plain words.", text: $settings.customInstructions, axis: .vertical)
                        .textFieldStyle(.roundedBorder)
                        .lineLimit(2...5)
                        .accessibilityLabel("Custom instructions")
                }
                HStack {
                    Text("Your local model uses these preferences. Optional sync shares them between Macs.")
                        .font(InterfaceFont.secondary).foregroundStyle(.secondary)
                    Spacer()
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
            SettingsSection("Saved writing") {
                Toggle(isOn: $settings.collectTypingHistory) {
                    SettingDescription(title: "Learn from what I write",
                        detail: "Save familiar phrases on this Mac. In supported messaging apps, TabType learns from sent messages when it can identify the conversation. Writing is encrypted on this Mac and during optional iCloud Drive sync. Filters can miss sensitive details.")
                }
                Picker("Reuse learned phrases from", selection: $settings.personalizationScope) {
                    Text("This app or website").tag(PersonalizationScope.currentApp)
                    Text("All apps").tag(PersonalizationScope.allApps)
                }
                Text("All apps lets TabType reuse general writing across apps. Messages stay with their conversation in either mode. Turning learning off stops collection and reuse. You can erase saved writing in Writing privacy.")
                    .font(InterfaceFont.secondary).foregroundStyle(.secondary)
                PaneLink(title: "Manage Learning by App", destination: .apps)
                Picker("Personalization strength", selection: $settings.personalizationStrength) {
                    Text("Gentle").tag("gentle")
                    Text("Balanced").tag("balanced")
                    Text("Strong").tag("strong")
                }
                .pickerStyle(.segmented)
                Toggle(isOn: $settings.recordWithoutAccepts) {
                    SettingDescription(title: "Learn even when I accept no suggestion",
                        detail: "When off, TabType learns only from drafts or messages where you accepted a suggestion.")
                }
                LearnedWritingRow()
            }
            WritingPrivacyControls()
            SyncSection()
        }
    }
}

/// Emoji suggestions + customization.
struct EmojiPane: View {
    @EnvironmentObject var settings: AppSettings
    var body: some View {
        SettingsPage {
            SettingsSection {
                Toggle("Suggest emoji", isOn: $settings.emojiEnabled)
                Toggle("Convert emoticons to emoji", isOn: $settings.emoticonsEnabled)
                HStack(spacing: 10) {
                    Text(":rocket").monospaced()
                    Image(systemName: "arrow.right").foregroundStyle(.secondary)
                    Text("🚀").font(.title2)
                    Spacer()
                    KeyHint(key: settings.acceptWordKey, action: "Insert")
                }
                Text("Use ↑ and ↓ to choose an emoji.")
                    .font(InterfaceFont.secondary).foregroundStyle(.secondary)
            }
            SettingsSection("Customization") {
                Picker("Preferred skin tone", selection: $settings.emojiSkinTone) {
                    ForEach(SkinTone.allCases, id: \.rawValue) { tone in
                        Text(tone.label).tag(tone.rawValue)
                    }
                }
                Text("Applies to emoji that support skin tones.")
                    .font(InterfaceFont.secondary).foregroundStyle(.secondary)
                Picker("Preferred gender", selection: $settings.emojiGender) {
                    Text("No preference").tag("any")
                    Text("Gender-neutral").tag("neutral")
                    Text("Woman").tag("woman")
                    Text("Man").tag("man")
                }
                Toggle("Include the gender-neutral variant", isOn: $settings.emojiIncludeNeutral)
                    .disabled(settings.emojiGender == "any" || settings.emojiGender == "neutral")
            }
        }
    }
}


struct StatisticsPane: View {
    @ObservedObject private var stats = Statistics.shared
    @State private var confirmingReset = false

    var body: some View {
        SettingsPage {
            SettingsSection("Usage") {
                HStack(spacing: 14) {
                    metric("Words completed", stats.wordsCompleted.formatted())
                    Divider()
                    metric("Suggestions shown", stats.suggestionsShown.formatted())
                    Divider()
                    metric("Accepts", stats.suggestionsAccepted.formatted())
                }
                .padding(.vertical, 6)
                if stats.suggestionsShown == 0 {
                    Text("As you type, this Mac counts the suggestions you see and accept.")
                        .font(InterfaceFont.secondary).foregroundStyle(.secondary)
                }
                Text("Each time you accept text counts once. Accepting a suggestion word by word can count several times.")
                    .font(InterfaceFont.secondary).foregroundStyle(.secondary)
                LabeledContent("One word / several words",
                               value: "\(stats.singleWordAccepts.formatted()) / \(stats.multiWordAccepts.formatted())")
                LabeledContent("Accepts per suggestion", value: stats.suggestionsShown == 0
                    ? "—" : stats.acceptanceRate.formatted(.number.precision(.fractionLength(2))))
            }
            SettingsSection("Performance") {
                LabeledContent("Typical response", value: stats.latencyPercentiles.map { "\($0.p50) ms" } ?? "—")
                LabeledContent("95th percentile", value: stats.latencyPercentiles.map { "\($0.p95) ms" } ?? "—")
                Text("Typical response is the middle wait time for up to 500 recent suggestions. About 95% appeared within the 95th percentile time.")
                    .font(InterfaceFont.secondary).foregroundStyle(.secondary)
                LabeledContent("Suggestions per request", value: (stats.funnel[.requested] ?? 0) == 0
                    ? "—" : stats.showRate.formatted(.number.precision(.fractionLength(2))))
                DisclosureGroup("Suggestion details") {
                    ForEach(Statistics.FunnelEvent.allCases, id: \.rawValue) { event in
                        LabeledContent(event.label, value: (stats.funnel[event] ?? 0).formatted())
                    }
                    Text("See which suggestions were filtered out or arrived after the text changed.")
                        .font(InterfaceFont.secondary).foregroundStyle(.secondary)
                }
            }
            SettingsSection {
                HStack {
                    Text("Usage counts stay on this Mac.").foregroundStyle(.secondary)
                    Spacer()
                    Button("Reset Statistics…", role: .destructive) { confirmingReset = true }
                        .confirmationDialog("Clear daily activity, usage counts and response times?", isPresented: $confirmingReset) {
                            Button("Reset Statistics", role: .destructive) { stats.reset() }
                        }
                }
            }
        }
    }

    private func metric(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(value).font(InterfaceFont.title).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.7)
            Text(title).font(InterfaceFont.secondary).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

}

/// Version + updates (GitHub Releases, verified before installing).
struct UpdatesSection: View {
    @ObservedObject private var updater = Updater.shared

    var body: some View {
        SettingsSection("Updates") {
            LabeledContent("Version", value: updater.currentVersion)
            Toggle("Check for updates automatically", isOn: Binding(
                get: { updater.automatic }, set: { updater.automatic = $0 }))
                .disabled(updater.isLocalFork)
            if updater.isLocalFork {
                Text("This fork uses verified local builds. Upstream updates cannot replace its privacy protections.")
                    .font(InterfaceFont.secondary).foregroundStyle(.secondary)
            } else if let release = updater.state.availableRelease {
                HStack {
                    Text("TabType \(release.version) is available.")
                    Spacer()
                    Button("Release Notes") { NSWorkspace.shared.open(release.page) }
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
                Text("No new updates available.").foregroundStyle(.secondary)
            case .failed(let message, _):
                Text(message).foregroundStyle(.red)
            case .idle, .available:
                EmptyView()
            }
            Button("Check Now") { Task { await updater.check() } }
                .disabled(updater.isLocalFork || updater.state.isBusy)
            if !updater.isLocalFork {
                Text("Checks GitHub Releases. TabType verifies the checksum and signing identity before installation.")
                    .font(InterfaceFont.secondary).foregroundStyle(.secondary)
            }
        }
    }
}

struct AboutPane: View {
    var body: some View {
        SettingsPage {
            SettingsSection {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 10) {
                        Image(systemName: "character.cursor.ibeam")
                            .font(.system(size: 28)).foregroundStyle(.tint)
                        VStack(alignment: .leading) {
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
                }
            }
            UpdatesSection()
            SettingsSection("Privacy") {
                Label("Suggestions run on this Mac without a TabType account.", systemImage: "lock.shield")
                Label("Optional iCloud sync shares encrypted settings and saved writing.", systemImage: "icloud")
                Label("Detected password and credential fields are excluded.",
                      systemImage: "key.slash")
            }
            SettingsSection("Open source") {
                Text("TabType is available under the MIT license. Inspired by Cotypist.")
                    .font(InterfaceFont.secondary).foregroundStyle(.secondary)
            }
            SettingsSection("Third-party acknowledgments") {
                ForEach(Self.acknowledgments, id: \.name) { ack in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(ack.name).fontWeight(.medium)
                        Text(ack.detail).font(InterfaceFont.secondary).foregroundStyle(.secondary)
                    }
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
    @ObservedObject private var store = WritingStore.shared
    @State private var confirming = false
    @State private var eraseError: String?

    var body: some View {
        HStack {
            Text(store.documentCount == 0
                 ? "No saved writing yet."
                 : "\(store.documentCount.formatted()) saved · \(store.characterCount.formatted()) characters")
                .font(InterfaceFont.secondary).foregroundStyle(.secondary)
            Spacer()
            Button("Erase…", role: .destructive) { confirming = true }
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
