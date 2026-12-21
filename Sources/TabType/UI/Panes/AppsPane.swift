import AppKit
import Combine
import SwiftUI
import TabTypeKit

/// Keep the detail attached to a visible row as apps launch, quit and get filtered.
/// An empty app search must never leave an unrelated app's controls on screen.
enum AppDestination: Hashable {
    case websites
    case app(String)

    static func resolve(_ selected: Self?, matching ids: [String], searching: Bool) -> Self? {
        if selected == .websites { return .websites }
        if case let .app(id) = selected, ids.contains(id) { return .app(id) }
        if let first = ids.first { return .app(first) }
        return searching ? nil : .websites
    }
}

struct AppsSettingsView: View {
    /// An explicit app list allows an isolated window to be rendered without
    /// observing which apps happen to be open on the developer's computer.
    let runningApps: [RunningApp]?
    @EnvironmentObject private var settings: AppSettings
    @State private var apps: [RunningApp] = []
    @State private var search = ""
    @State private var selected: AppDestination?
    @FocusState private var finding: Bool
    @FocusState private var focusedRow: AppDestination?

    struct RunningApp: Identifiable {
        let id: String
        let name: String
        let icon: NSImage?

        func matches(_ query: String) -> Bool {
            query.isEmpty || name.localizedCaseInsensitiveContains(query) || id.localizedCaseInsensitiveContains(query)
        }
    }

    private var query: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var filteredApps: [RunningApp] { apps.filter { $0.matches(query) } }
    private var selection: AppDestination? {
        AppDestination.resolve(selected, matching: filteredApps.map(\.id), searching: !query.isEmpty)
    }

    var body: some View {
        HSplitView {
            VStack(spacing: 0) {
                searchField
                appList
            }
            .frame(minWidth: 172, idealWidth: 205, maxWidth: 260, maxHeight: .infinity)
            detail
                .frame(minWidth: 340, maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear(perform: reload)
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didLaunchApplicationNotification)) { _ in reload() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didTerminateApplicationNotification)) { _ in reload() }
        .onChange(of: Set(settings.appOverrides.keys)) { _, _ in reload() }
    }

    @ViewBuilder private var detail: some View {
        if case let .app(id) = selection, let app = apps.first(where: { $0.id == id }) {
            AppOverrideDetail(app: app, override: overrideBinding(for: id)).id(id)
        } else if selection == .websites {
            DomainsPane()
        } else {
            VStack(spacing: 10) {
                Image(systemName: "magnifyingglass").font(InterfaceFont.title).foregroundStyle(.secondary)
                Text("No matching apps").font(InterfaceFont.heading)
                Text("Search by name or bundle ID, or open the app to include it here.")
                    .font(InterfaceFont.secondary).foregroundStyle(.secondary).multilineTextAlignment(.center)
                Button("Clear Search") { search = ""; finding = true }
            }
            .padding(24)
        }
    }

    private var searchField: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
            TextField("Search apps", text: $search)
                .textFieldStyle(.plain)
                .accessibilityLabel("Search apps by name or bundle ID")
                .accessibilityIdentifier("apps.search")
                .focused($finding)
                .onChange(of: query) { _, text in
                    if !text.isEmpty { selected = filteredApps.first.map { .app($0.id) } }
                }
                .onSubmit {
                    guard let first = filteredApps.first else { return }
                    selected = .app(first.id)
                    focusedRow = .app(first.id)
                }
                .onExitCommand {
                    if search.isEmpty { finding = false } else { search = "" }
                }
            if !search.isEmpty {
                Button { search = ""; finding = true } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear app search")
            }
        }
        .modifier(SettingsSearchField(focused: finding))
        .padding(12)
    }

    private var appList: some View {
        let matches = filteredApps
        let destinations = [AppDestination.websites] + matches.map { .app($0.id) }
        let current = selection
        return ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    row(.websites, active: current == .websites) {
                        HStack(spacing: 8) {
                            Image(systemName: "globe").frame(width: 23)
                            Text("Websites")
                        }
                        .padding(.vertical, 3)
                    }
                    SettingsRule().padding(.vertical, 8).padding(.horizontal, 8)
                    Text(query.isEmpty ? "Running and saved" : "Search results")
                        .font(InterfaceFont.secondary.weight(.medium))
                        .foregroundStyle(.secondary)
                        .accessibilityAddTraits(.isHeader)
                        .padding(.horizontal, 8).padding(.bottom, 4)
                    ForEach(matches) { app in
                        row(.app(app.id), active: current == .app(app.id)) { appRow(app) }
                    }
                }
                .padding(.horizontal, 10).padding(.bottom, 12)
            }
            .onMoveCommand { direction in
                guard direction == .down || direction == .up,
                      let current, let index = destinations.firstIndex(of: current) else { return }
                let next = index + (direction == .down ? 1 : -1)
                guard destinations.indices.contains(next) else { return }
                selected = destinations[next]
                focusedRow = destinations[next]
            }
            .onChange(of: current) { _, value in
                if let value { proxy.scrollTo(value) }
            }
        }
    }

    private func row(_ item: AppDestination, active: Bool, @ViewBuilder label: () -> some View) -> some View {
        Button {
            selected = item
            focusedRow = item
        } label: {
            label()
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8).padding(.vertical, 6)
                .contentShape(Rectangle())
        }
        .buttonStyle(SidebarButtonStyle(selected: active))
        .focused($focusedRow, equals: item)
        .accessibilityAddTraits(active ? .isSelected : [])
        .id(item)
    }

    private func appRow(_ app: RunningApp) -> some View {
        let profile = AppPolicyStore.policy(forBundleId: app.id).profile
        let saved = !(settings.appOverrides[app.id]?.isDefault ?? true)
        return HStack(spacing: 8) {
            AppIcon(image: app.icon, size: 23)
            VStack(alignment: .leading, spacing: 1) {
                Text(app.name).lineLimit(1)
                Text(profile.rawValue).font(InterfaceFont.secondary).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if saved {
                Image(systemName: "slider.horizontal.3")
                    .font(InterfaceFont.secondary).foregroundStyle(.secondary)
                    .accessibilityLabel("Saved settings")
            }
        }
        .help(app.name + (saved ? " · Saved settings" : ""))
    }

    private func overrideBinding(for id: String) -> Binding<AppOverride> {
        Binding(
            get: { settings.appOverrides[id] ?? AppOverride() },
            set: { newValue in
                settings.appOverrides[id] = newValue.isDefault ? nil : newValue
            }
        )
    }

    private func reload() {
        if let runningApps {
            apps = runningApps
            return
        }
        let workspace = NSWorkspace.shared
        var indexed: [String: RunningApp] = [:]
        for app in workspace.runningApplications where app.activationPolicy == .regular {
            guard let id = app.bundleIdentifier, indexed[id] == nil else { continue }
            indexed[id] = RunningApp(id: id, name: app.localizedName ?? id, icon: app.icon)
        }
        for id in settings.appOverrides.keys where !id.hasPrefix("domain:") && indexed[id] == nil {
            let url = workspace.urlForApplication(withBundleIdentifier: id)
            let name = url.map { FileManager.default.displayName(atPath: $0.path) } ?? id
            indexed[id] = RunningApp(id: id, name: name.hasSuffix(".app") ? String(name.dropLast(4)) : name,
                                     icon: url.map { workspace.icon(forFile: $0.path) })
        }
        let sorted = indexed.values.sorted {
            let order = $0.name.localizedCaseInsensitiveCompare($1.name)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
        apps = sorted
        let matches = sorted.filter { $0.matches(query) }.map(\.id)
        selected = AppDestination.resolve(selected, matching: matches, searching: !query.isEmpty)
    }
}

private struct AppIcon: View {
    let image: NSImage?
    let size: CGFloat

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable()
            } else {
                Image(systemName: "app").resizable().scaledToFit().foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// A missing override follows the built-in or global value.
private struct TriStatePicker: View {
    let title: String
    @Binding var value: Bool?
    var detail: String? = nil
    var onLabel = "On"
    var offLabel = "Off"

    var body: some View {
        SettingsRow(title, detail: detail) {
            SettingsChoice(title, selection: $value, options: [(nil, "Default"), (true, onLabel), (false, offLabel)])
        }
    }
}

private struct AppOverrideDetail: View {
    let app: AppsSettingsView.RunningApp
    @EnvironmentObject private var settings: AppSettings
    @Binding var override: AppOverride
    @State private var confirmingReset = false

    private var resolved: AppPolicy { AppPolicyStore.policy(forBundleId: app.id) }
    private var usesInlineText: Bool {
        !resolved.textMirror && (resolved.suggestionDisplayStyle ?? settings.suggestionDisplayStyle) != .separatePreview
    }

    private func optionalFlag(_ key: WritableKeyPath<AppOverride, Bool?>) -> Binding<Bool> {
        Binding(get: { override[keyPath: key] ?? false },
                set: { override[keyPath: key] = $0 ? true : nil })
    }

    var body: some View {
        SettingsPage {
            SettingsSection {
                identity
                if AppPolicyStore.isProtected(app.id) {
                    Label("TabType always blocks suggestions in this app to protect sensitive information.",
                          systemImage: "lock.shield")
                        .font(InterfaceFont.secondary).foregroundStyle(.secondary)
                } else {
                    TriStatePicker(title: "Show suggestions", value: $override.enabled)
                    DisclosureGroup("Current behavior") {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(resolved.summaryLines, id: \.self) { line in
                                Text(line).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 5)
                        .font(InterfaceFont.secondary).foregroundStyle(.secondary)
                    }
                }
            }
            if !AppPolicyStore.isProtected(app.id) {
                suggestions
                if !resolved.terminalAgentOnly { context }
                appearance.disabled(!usesInlineText)
                troubleshooting
                SettingsSection("Custom instructions") {
                    TextField("Use concise, technical language in this app.", text: $override.customInstructions, axis: .vertical)
                        .lineLimit(2...5)
                        .accessibilityLabel("Custom instructions for " + app.name)
                }
            }
            if !override.isDefault {
                SettingsSection {
                    SettingsRow("App settings", detail: "Remove your changes for " + app.name + ".") {
                        Button("Reset to Default…", role: .destructive) { confirmingReset = true }
                            .confirmationDialog("Reset settings for " + app.name + "?", isPresented: $confirmingReset) {
                                Button("Reset App Settings", role: .destructive) { override = AppOverride() }
                            }
                    }
                }
            }
        }
    }

    private var identity: some View {
        HStack(spacing: 10) {
            AppIcon(image: app.icon, size: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(app.name).font(InterfaceFont.heading).lineLimit(2)
                Text(app.id).font(InterfaceFont.secondary).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
                    .textSelection(.enabled)
                    .help(app.id)
            }
            Spacer(minLength: 0)
            Text(resolved.profile.rawValue)
                .font(InterfaceFont.body.weight(.medium)).foregroundStyle(.secondary)
                .fixedSize()
                .accessibilityIdentifier("apps.profile")
        }
    }

    private var conversationDetail: String {
        if resolved.isBrowser && override.readConversation == nil {
            return "Supported chat websites use Accessibility to read visible messages by default."
        }
        if resolved.isConversationApp && !resolved.transcriptViaAX {
            return "Off for this chat. TabType skips visible messages and screenshot context."
        }
        return resolved.transcriptViaAX && resolved.isEnabled
            ? "On for this app. Accessibility supplies visible messages even when screenshots are off."
            : "When on, TabType reads visible messages through Accessibility even if screenshots are off."
    }

    private var context: some View {
        SettingsSection("Context") {
            TriStatePicker(title: "Read conversation", value: $override.readConversation, detail: conversationDetail)
            SettingsRow("Context size", detail: "Maximum characters from the screen or conversation used for each suggestion.") {
                SettingsChoice("Context size", selection: Binding(
                    get: { override.contextSize ?? "default" },
                    set: { override.contextSize = $0 == "default" ? nil : $0 }
                ), options: [
                    ("default", "Default (\(AppPolicyStore.defaultContextCap(forBundleId: app.id).formatted()))"),
                    ("small", "Small (300)"),
                    ("large", "Large (\(AppPolicyStore.chatContextCap.formatted()))")
                ])
                .disabled(!resolved.includesScreenContext)
            }
            TriStatePicker(title: "Learn from my writing", value: $override.learnFromWriting,
                           detail: "Requires learning in Personalization. Website exclusions still apply.",
                           onLabel: "Allow", offLabel: "Never")
        }
    }

    private var displayChoices: [(AppOverride.DisplayChoice, String)] {
        var choices: [(AppOverride.DisplayChoice, String)] = [
            (.inherit, "Default (\(settings.suggestionDisplayStyle.title))")
        ]
        choices += SuggestionDisplayStyle.allCases.map { (.style($0), $0.title) }
        choices.append((.mirror, "Text mirror"))
        return choices
    }

    private var suggestions: some View {
        SettingsSection("Suggestions") {
            SettingsRow("Prediction style") {
                SettingsChoice("Prediction style", selection: Binding<PredictionStyle?>(
                    get: { override.predictionStyle.flatMap(PredictionStyle.init(rawValue:)) },
                    set: { override.predictionStyle = $0?.rawValue }
                ), options: [(nil, "Default (\(settings.predictionStyle.rawValue.capitalized))")]
                    + PredictionStyle.allCases.map { ($0, $0.rawValue.capitalized) })
            }
            SettingsRow("Suggestion length") {
                SettingsChoice("Suggestion length", selection: Binding<CompletionLength?>(
                    get: { override.completionLength.flatMap(CompletionLength.init(rawValue:)) },
                    set: { override.completionLength = $0?.rawValue }
                ), options: [(nil, "Default (up to \(settings.maxWords) words)")]
                    + CompletionLength.allCases.map { ($0, $0.title) })
                    .accessibilityIdentifier("apps.suggestionLength")
            }
            SettingsRow("Suggestion display", detail: resolved.textMirror
                        ? "The preview shows the current line alongside the suggestion." : nil) {
                SettingsChoice("Suggestion display", selection: $override.displayChoice, options: displayChoices)
                    .accessibilityIdentifier("apps.suggestionDisplay")
            }
            TriStatePicker(title: "Mid-line suggestions", value: $override.midLineEnabled,
                           detail: "Offer a suggestion when a word follows the cursor on the same line.")
            TriStatePicker(title: "Autocorrect", value: $override.autocorrectEnabled)
            TriStatePicker(title: "Tab key", value: $override.disableTabKey,
                           detail: "Reserve Tab for indenting or moving between fields.",
                           onLabel: "Reserved", offLabel: "Enabled")
        }
    }

    private var appearance: some View {
        SettingsSection("Inline appearance") {
            SettingsRow("Ghost text size") {
                HStack(spacing: 6) {
                    Slider(value: Binding(
                        get: { override.ghostFontScale ?? 1 },
                        set: { override.ghostFontScale = abs($0 - 1) < 0.005 ? nil : $0 }
                    ), in: 0.8...1.2, step: 0.01)
                    .frame(width: 100)
                    .accessibilityLabel("Ghost text size")
                    .accessibilityValue((override.ghostFontScale ?? 1).formatted(.percent))
                    Text((override.ghostFontScale ?? 1).formatted(.percent))
                        .monospacedDigit().frame(width: 44, alignment: .trailing)
                }
            }
            SettingsRow("Vertical offset", detail: "Align suggestions with the app’s text.") {
                HStack(spacing: 6) {
                    Text(String(format: "%+.1f pt", override.ghostVerticalOffset ?? 0)).monospacedDigit()
                    Stepper("Vertical offset", value: Binding(
                        get: { override.ghostVerticalOffset ?? 0 },
                        set: { override.ghostVerticalOffset = $0 == 0 ? nil : $0 }
                    ), in: -6...6, step: 0.5)
                }
            }
            Toggle("Use gray suggestion text", isOn: optionalFlag(\.greySuggestion))
        }
    }

    private var troubleshooting: some View {
        SettingsSection("Troubleshooting") {
            Toggle(isOn: optionalFlag(\.ignoreSizeThresholds)) {
                SettingDescription(title: "Suggest in small fields", detail: "Include search boxes and other short fields.")
            }
            Toggle(isOn: $override.improveCompatibility) {
                SettingDescription(title: "Compatibility mode", detail: "Paste via the clipboard if suggestions aren’t inserted reliably.")
            }
            DisclosureGroup("Insertion workarounds") {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Adjust these only if the app changes spacing, formatting or punctuation when inserting text.")
                        .font(InterfaceFont.secondary).foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Insert accepted text by")
                        SettingsChoice("Insert accepted text by", selection: Binding(
                            get: { override.insertionChunkSize ?? Int.min },
                            set: { override.insertionChunkSize = $0 == Int.min ? nil : $0 }), options: [
                            (Int.min, "Default"),
                            (16, "Type"),
                            (1, "Type one character at a time"),
                            (4, "Type four characters at a time"),
                            (0, "Paste"),
                            (-1, "Type first word, then paste")
                        ])
                        .labelsHidden()
                    }
                    Toggle("Use non-breaking spaces", isOn: optionalFlag(\.nonBreakingSpaces))
                    Toggle("Send spaces as Space key presses", isOn: optionalFlag(\.spaceKeyEvents))
                    Toggle("Paste and Match Style", isOn: optionalFlag(\.pasteMatchStyle))
                    Toggle("Press Backspace after pasting", isOn: optionalFlag(\.backspaceAfterPaste))
                    Toggle("Use straight quotes", isOn: optionalFlag(\.straightQuotes))
                }
                .padding(.top, 8)
            }
        }
    }
}

extension AppOverride {
    /// Synced domain overrides may also contain a privacy or suggestion rule.
    var removingInstructions: AppOverride? {
        var copy = self
        copy.customInstructions = ""
        return copy.isDefault ? nil : copy
    }
}

/// Website exclusions and instructions use the same validation as live URLs.
private struct DomainsPane: View {
    @EnvironmentObject private var settings: AppSettings
    @State private var newDomain = ""
    @State private var domainError: String?
    @State private var newInstructionDomain = ""
    @State private var newInstructionText = ""
    @State private var instructionError: String?

    var body: some View {
        SettingsPage {
            exclusions
            instructions
            SettingsSection("Chat websites") {
                DisclosureGroup("Supported websites (\(AppPolicyStore.chatDomains.count))") {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("By default, TabType reads visible messages through Accessibility on these sites. Disable a site above to exclude it.")
                            .font(InterfaceFont.secondary).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        ForEach(AppPolicyStore.chatDomains.sorted(), id: \.self) { domain in
                            Text(domain)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 6)
                }
            }
        }
    }

    private var exclusions: some View {
        SettingsSection("Disabled websites") {
            VStack(alignment: .leading, spacing: 10) {
                Text("Block suggestions on a website and its subdomains.")
                    .font(InterfaceFont.secondary).foregroundStyle(.secondary)
                HStack {
                    TextField("example.com", text: $newDomain)
                        .accessibilityLabel("Website to disable")
                        .onSubmit(addDomain)
                        .onChange(of: newDomain) { _, _ in domainError = nil }
                    Button("Disable", action: addDomain)
                        .disabled(newDomain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                if let domainError {
                    Label(domainError, systemImage: "exclamationmark.circle")
                        .foregroundStyle(.red).font(InterfaceFont.secondary)
                }
                if settings.disabledDomains.contains(where: { WebsiteRule.host(from: $0) == nil }) {
                    Label("An invalid exclusion paused browser context. Remove it and add a valid address.",
                          systemImage: "exclamationmark.shield")
                        .font(InterfaceFont.secondary).foregroundStyle(.secondary)
                }
            }
            ForEach(settings.disabledDomains.sorted(), id: \.self) { domain in
                HStack {
                    Text(domain).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Remove") { settings.disabledDomains.remove(domain) }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Remove exclusion for " + domain)
                        .help("Remove this website from the exclusion list")
                }
            }
        }
    }

    private var instructions: some View {
        SettingsSection("Website instructions") {
            VStack(alignment: .leading, spacing: 10) {
                Text("Set a writing style or language for a website and its subdomains.")
                    .font(InterfaceFont.secondary).foregroundStyle(.secondary)
                TextField("Website", text: $newInstructionDomain)
                    .accessibilityLabel("Website for instructions")
                    .onChange(of: newInstructionDomain) { _, _ in instructionError = nil }
                TextField("Use a formal tone", text: $newInstructionText, axis: .vertical)
                    .lineLimit(2...5)
                    .accessibilityLabel("Website instructions")
                if let instructionError {
                    Label(instructionError, systemImage: "exclamationmark.circle")
                        .foregroundStyle(.red).font(InterfaceFont.secondary)
                }
                Button("Save Instructions", action: addDomainInstructions)
                    .disabled(newInstructionDomain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                              || newInstructionText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            ForEach(domainInstructionKeys, id: \.self) { key in
                let host = String(key.dropFirst("domain:".count))
                HStack(alignment: .top) {
                    SettingDescription(title: host, detail: settings.appOverrides[key]?.customInstructions ?? "")
                    Spacer()
                    Button("Remove") {
                        settings.appOverrides[key] = settings.appOverrides[key]?.removingInstructions
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Remove instructions for " + host)
                }
            }
        }
    }

    private var domainInstructionKeys: [String] {
        settings.appOverrides.compactMap { key, rule in
            key.hasPrefix("domain:") && !rule.customInstructions.isEmpty ? key : nil
        }.sorted()
    }

    private func addDomainInstructions() {
        guard let d = WebsiteRule.host(from: newInstructionDomain) else {
            instructionError = "Enter a domain or an HTTP or HTTPS address."
            return
        }
        let text = newInstructionText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let key = AppPolicyStore.domainKey(d)
        var rule = settings.appOverrides[key] ?? AppOverride()
        rule.customInstructions = text
        settings.appOverrides[key] = rule
        newInstructionDomain = ""
        newInstructionText = ""
        instructionError = nil
    }

    private func addDomain() {
        guard let d = WebsiteRule.host(from: newDomain) else {
            domainError = "Enter a domain or an HTTP or HTTPS address."
            return
        }
        settings.disabledDomains.insert(d)
        newDomain = ""
        domainError = nil
    }
}
