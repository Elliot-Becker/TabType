import SwiftUI
import AppKit
import Combine
import TabTypeKit

struct SettingsView: View {
    @AppStorage("settings.lastPane") private var lastPane = SettingsPane.dashboard.rawValue
    @AppStorage("settings.lastPreference") private var lastPreference = SettingsPane.general.rawValue
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @ObservedObject private var navigator = SettingsNavigator.shared
    @State private var expanded = false
    @State private var search = ""
    @FocusState private var finding: Bool

    private var pane: SettingsPane { SettingsPane(rawValue: lastPane) ?? .dashboard }
    private var results: [(String, [SettingsPane])] { SettingsPane.results(for: search) }

    // A filter can temporarily remove the selected row. Keep the open detail and
    // saved pane until the user actually chooses another destination.
    private var selection: Binding<SettingsPane?> {
        Binding(get: { pane }, set: { if let value = $0 { select(value) } })
    }

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                Button { open(.dashboard) } label: {
                    HStack(spacing: 9) {
                        Image(systemName: "character.cursor.ibeam")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 30, height: 30)
                            .background(Color.accentColor.gradient, in: RoundedRectangle(cornerRadius: 9))
                        Text("TabType").font(InterfaceFont.title)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Open Dashboard")
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 18).padding(.top, 15)
                searchField
                List(selection: selection) {
                    rows(results.flatMap(\.1).filter(\.isOverview))
                    if search.isEmpty {
                        Button {
                            expanded.toggle()
                        } label: {
                            HStack(spacing: 4) {
                                PaneRow(pane: .general, selected: false, title: "Settings")
                                Image(systemName: expanded ? "chevron.down" : "chevron.right")
                                    .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityValue(expanded ? "Expanded" : "Collapsed")
                    }
                    if expanded || !search.isEmpty {
                        ForEach(results.filter { $0.1.first?.isOverview == false }, id: \.0) { group in
                            Section {
                                rows(group.1)
                            } header: {
                                Text(group.0).font(InterfaceFont.secondary.weight(.semibold))
                            }
                        }
                    }
                }
                .listStyle(.sidebar)
                .scrollContentBackground(.hidden)
                .overlay {
                    if results.isEmpty {
                        VStack(spacing: 8) {
                            Text("No matching settings").font(InterfaceFont.heading)
                            Button("Clear Search") { search = ""; finding = true }
                        }
                    }
                }
                .frame(minHeight: 0, maxHeight: .infinity)
                if !expanded && search.isEmpty { quickKeys }
                Divider().padding(.horizontal, 16)
                profile
            }
            .frame(width: 224)
            .background {
                if reduceTransparency {
                    Color(nsColor: .underPageBackgroundColor)
                } else {
                    SettingsSidebarMaterial()
                }
            }
            Divider()
            VStack(alignment: .leading, spacing: 0) {
                if pane != .dashboard {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(pane.rawValue).font(InterfaceFont.title)
                            .accessibilityAddTraits(.isHeader)
                        Text(pane.summary)
                            .accessibilityIdentifier("settings.summary")
                            .font(InterfaceFont.secondary).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 22).padding(.vertical, 14)
                    Divider()
                }
                detail.frame(minWidth: 530, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .font(InterfaceFont.body)
        .frame(minWidth: 780, minHeight: 540)
        .onAppear { expanded = !pane.isOverview }
        .onChange(of: navigator.pendingSection, initial: true) { _, pending in
            guard let pending else { return }
            open(pending)
            navigator.pendingSection = nil
        }
    }

    private func rows(_ panes: [SettingsPane]) -> some View {
        ForEach(panes) { item in
            PaneRow(pane: item, selected: item == pane).tag(item)
        }
    }

    private var quickKeys: some View {
        Button { open(.shortcuts) } label: {
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    Text("Shortcuts").font(InterfaceFont.body.weight(.semibold))
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                }
                KeyHint(key: settings.acceptWordKey, action: "Accept word")
                KeyHint(key: settings.acceptAllKey, action: "Accept all")
                KeyHint(key: settings.dismissKey, action: "Dismiss")
            }
            .padding(13)
            .modifier(SettingsGlass(radius: 15))
        }
        .buttonStyle(.plain)
        .help("Edit Shortcuts")
        .padding(14)
    }

    private var profile: some View {
        let name = settings.authorName.trimmingCharacters(in: .whitespacesAndNewlines)
        let initials = name.split(whereSeparator: \.isWhitespace).prefix(2).compactMap(\.first)
        return Button { open(.personalization) } label: {
            HStack(spacing: 10) {
                Text(initials.isEmpty ? "T" : String(initials).uppercased())
                    .font(InterfaceFont.secondary.weight(.semibold))
                    .frame(width: 32, height: 32)
                    .background(Color.accentColor.opacity(0.14), in: Circle())
                VStack(alignment: .leading, spacing: 2) {
                    Text(name.isEmpty ? "Writing profile" : name).lineLimit(1)
                    Text("Personalization").font(InterfaceFont.secondary).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 18).padding(.vertical, 14)
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Button { finding = true } label: {
                Image(systemName: "magnifyingglass")
            }
            .keyboardShortcut("f", modifiers: .command)
            .accessibilityLabel("Focus settings search")
            .help("Find a setting (⌘F)")
            TextField("Find a setting", text: $search)
                .font(InterfaceFont.body)
                .textFieldStyle(.plain)
                .focused($finding)
                .accessibilityLabel("Find a setting")
                .accessibilityIdentifier("settings.search")
                .onSubmit {
                    if let destination = SettingsPane.destination(for: search) { open(destination) }
                }
                .onExitCommand {
                    if search.isEmpty { finding = false } else { search = "" }
                }
            if !search.isEmpty {
                Button { search = ""; finding = true } label: {
                    Image(systemName: "xmark.circle.fill")
                }
                .accessibilityLabel("Clear search")
            }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 8).padding(.vertical, 6)
        .modifier(SettingsGlass(radius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12)
            .strokeBorder(finding ? Color.accentColor : .clear, lineWidth: 2))
        .padding(.horizontal, 12).padding(.top, 14).padding(.bottom, 6)
    }

    private func open(_ destination: SettingsPane) {
        search = ""
        finding = false
        select(destination)
    }

    private func select(_ destination: SettingsPane) {
        expanded = !destination.isOverview
        if destination != .dashboard { lastPreference = destination.rawValue }
        lastPane = destination.rawValue
    }

    @ViewBuilder private var detail: some View {
        switch pane {
        case .dashboard: DashboardView()
        case .setup: SetupPane()
        case .general: GeneralSettingsView()
        case .engine: ModelSettingsView()
        case .context: ContextPane()
        case .personalization: PersonalizationPane()
        case .textTools: TextToolsPane()
        case .emoji: EmojiPane()
        case .shortcuts: ShortcutsPane()
        case .apps: AppsSettingsView()
        case .advanced: AdvancedSettingsView()
        case .statistics: StatisticsPane()
        case .about: AboutPane()
        }
    }
}

// MARK: - General

struct GeneralSettingsView: View {
    @EnvironmentObject var settings: AppSettings
    @State private var launchAtLogin = LaunchAtLogin.isEnabled
    @State private var cotypistRunning = false

    private func refreshAutocompleteConflict() {
        cotypistRunning = NSWorkspace.shared.runningApplications.contains { $0.bundleIdentifier == "app.cotypist.Cotypist" }
    }

    var body: some View {
        Form {
            Section {
                Toggle("Show suggestions", isOn: $settings.isEnabled)
                if cotypistRunning && settings.isEnabled {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("Cotypist is also running", systemImage: "exclamationmark.triangle")
                            .fontWeight(.medium)
                        Text("Quit Cotypist or pause TabType to avoid overlapping suggestions.")
                            .font(InterfaceFont.secondary).foregroundStyle(.secondary)
                        Button("Pause TabType") { settings.isEnabled = false }
                    }
                    .padding(.vertical, 4)
                }
                Picker("Prediction style", selection: $settings.predictionStyle) {
                    ForEach(PredictionStyle.allCases, id: \.self) { style in
                        Text(style.rawValue.capitalized).tag(style)
                    }
                }
                Text("Careful offers fewer, shorter suggestions. Frequent offers longer phrases more often. Balanced is the default.")
                    .font(InterfaceFont.secondary).foregroundStyle(.secondary)
                Picker("Suggestion display", selection: $settings.suggestionDisplayStyle) {
                    ForEach(SuggestionDisplayStyle.allCases, id: \.self) { style in
                        Text(style.title).tag(style)
                    }
                }
                .accessibilityIdentifier("settings.suggestionDisplay")
                Text(settings.suggestionDisplayStyle.explanation)
                    .font(InterfaceFont.secondary).foregroundStyle(.secondary)
                SuggestionPreview().padding(.vertical, 4)
                Picker("Suggestion length", selection: $settings.completionLength) {
                    Text("Short (1–2 words)").tag("short")
                    Text("Medium (2–4 words)").tag("medium")
                    Text("Long (4–7 words)").tag("long")
                    Text("Very long (7–10 words)").tag("verylong")
                }
                HStack(spacing: 12) {
                    Text("Ghost text opacity")
                    Slider(value: $settings.ghostOpacity, in: 0.2...1.0)
                        .accessibilityLabel("Ghost text opacity")
                        .accessibilityValue(settings.ghostOpacity.formatted(.percent.precision(.fractionLength(0))))
                    Text(settings.ghostOpacity, format: .percent.precision(.fractionLength(0)))
                        .foregroundStyle(.secondary).monospacedDigit().frame(width: 42, alignment: .trailing)
                        .accessibilityHidden(true)
                }
            } header: {
                HStack {
                    Text("Suggestions").font(InterfaceFont.heading)
                    Spacer()
                    PaneLink(title: "Edit Shortcuts", destination: .shortcuts)
                }
            }

            SettingsSection("Startup and access") {
                Toggle("Launch TabType at login", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, on in LaunchAtLogin.set(on) }
                Toggle("Show menu bar icon", isOn: $settings.showMenuBarIcon)
                Toggle("Show floating Settings button", isOn: $settings.showAccessoryButton)
                if !settings.showMenuBarIcon && !settings.showAccessoryButton {
                    Text("Reopen TabType from Applications to return to Settings.")
                        .font(InterfaceFont.secondary).foregroundStyle(.secondary)
                }
                Toggle(isOn: $settings.disableMacOSPredictiveText) {
                    SettingDescription(title: "Disable macOS predictive text",
                        detail: "Helps prevent duplicate suggestions. You may need to reopen apps.")
                }
            }

            SettingsSection("On battery power") {
                Toggle(isOn: $settings.batteryOnDemandOnly) {
                    SettingDescription(title: "Suggest only on demand",
                        detail: "Press \(settings.forceActivateKey.hint) to request a suggestion.")
                }
                Toggle("Generate shorter suggestions", isOn: $settings.batteryShorterCompletions)
                Toggle(isOn: $settings.batterySmallerModel) {
                    SettingDescription(title: "Use a smaller model",
                        detail: "Use the next smaller compatible model on this Mac.")
                }
                .onChange(of: settings.batterySmallerModel) { _, on in
                    LlamaModelManager.shared.applyPower(onBattery: PowerMonitor.shared.onBattery, useSmallerModel: on)
                }
            }
        }
        .formStyle(.grouped)
        .onAppear(perform: refreshAutocompleteConflict)
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didLaunchApplicationNotification)) { _ in refreshAutocompleteConflict() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didTerminateApplicationNotification)) { _ in refreshAutocompleteConflict() }
    }
}

// MARK: - Apps

/// Per-app override editor: a searchable app list on the left, a detail form of
/// tri-state overrides on the right — matching Cotypist's App Settings pane.
struct AppsSettingsView: View {
    @EnvironmentObject var settings: AppSettings
    @State private var apps: [RunningApp] = []
    @State private var search = ""
    @State private var selected: String?

    struct RunningApp: Identifiable {
        let id: String       // bundle id
        let name: String
        let icon: NSImage?
    }

    private var filteredApps: [RunningApp] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return query.isEmpty ? apps : apps.filter {
            $0.name.localizedCaseInsensitiveContains(query) || $0.id.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        HSplitView {
            VStack(spacing: 0) {
                TextField("Search apps", text: $search)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel("Search apps by name or bundle ID")
                    .onSubmit { selected = filteredApps.first?.id }
                    .padding(10)
                Divider()
                List(selection: $selected) {
                    Label("Websites", systemImage: "globe")
                        .tag("__domains__")
                    Section {
                        if filteredApps.isEmpty {
                            Text("No matching apps").foregroundStyle(.secondary)
                        }
                        ForEach(filteredApps) { app in
                            appRow(app).tag(app.id)
                        }
                    } header: {
                        Text("Running and saved").font(InterfaceFont.secondary.weight(.semibold))
                    }
                }
                .listStyle(.sidebar)
            }
            .frame(minWidth: 175, idealWidth: 202, maxWidth: 280, maxHeight: .infinity)

            Group {
                if selected == "__domains__" {
                    DomainsPane()
                } else if let id = selected, let app = apps.first(where: { $0.id == id }) {
                    AppOverrideDetail(app: app, override: overrideBinding(for: id)).id(id)
                } else {
                    ContentUnavailableView("Select an app", systemImage: "app.badge",
                        description: Text("Choose a running or saved app, or select Websites for domain rules."))
                }
            }
            .frame(minWidth: 340, maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear(perform: reload)
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didLaunchApplicationNotification)) { _ in reload() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didTerminateApplicationNotification)) { _ in reload() }
        .onChange(of: Set(settings.appOverrides.keys)) { _, _ in reload() }
    }

    private func appRow(_ app: RunningApp) -> some View {
        let profile = AppPolicyStore.policy(forBundleId: app.id).profile
        let saved = !(settings.appOverrides[app.id]?.isDefault ?? true)
        return HStack(spacing: 8) {
            if let icon = app.icon {
                Image(nsImage: icon).resizable().frame(width: 22, height: 22)
            } else {
                Image(systemName: "app").frame(width: 22)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(app.name).font(InterfaceFont.body).lineLimit(1)
                Text(profile.rawValue).font(InterfaceFont.secondary).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if saved {
                Image(systemName: "slider.horizontal.3")
                    .font(InterfaceFont.secondary)
                    .accessibilityLabel("Saved settings")
            }
        }
        .padding(.vertical, 2)
        .help(app.name + (saved ? " · Saved settings" : ""))
    }

    private func overrideBinding(for id: String) -> Binding<AppOverride> {
        Binding(
            get: { settings.appOverrides[id] ?? AppOverride() },
            set: { newValue in
                if newValue.isDefault { settings.appOverrides.removeValue(forKey: id) }
                else { settings.appOverrides[id] = newValue }
            }
        )
    }

    private func reload() {
        apps = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.bundleIdentifier != nil }
            .map { RunningApp(id: $0.bundleIdentifier!, name: $0.localizedName ?? $0.bundleIdentifier!, icon: $0.icon) }
            .reduce(into: [RunningApp]()) { acc, app in
                if !acc.contains(where: { $0.id == app.id }) { acc.append(app) }
            }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        for id in settings.appOverrides.keys.sorted() where !id.hasPrefix("domain:") && !apps.contains(where: { $0.id == id }) {
            let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
            let displayName = url.map { FileManager.default.displayName(atPath: $0.path) } ?? id
            let name = displayName.hasSuffix(".app") ? String(displayName.dropLast(4)) : displayName
            apps.append(RunningApp(id: id, name: name, icon: url.map { NSWorkspace.shared.icon(forFile: $0.path) }))
        }
        apps.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}

/// Tri-state: nil = "Default", true = "On", false = "Off".
private struct TriStatePicker: View {
    let title: String
    @Binding var value: Bool?
    var onLabel = "On"
    var offLabel = "Off"

    var body: some View {
        Picker(title, selection: Binding(
            get: { value == nil ? "default" : (value! ? "on" : "off") },
            set: { s in value = s == "default" ? nil : (s == "on") }
        )) {
            Text("Default").tag("default")
            Text(onLabel).tag("on")
            Text(offLabel).tag("off")
        }
    }
}

/// Detail form for one app's override.
private struct AppOverrideDetail: View {
    let app: AppsSettingsView.RunningApp
    @Binding var override: AppOverride
    @State private var confirmingReset = false

    /// The RESOLVED policy (built-ins + this override) — the card below always
    /// tells the truth, including the effect of edits made right here.
    private var resolved: AppPolicy { AppPolicyStore.policy(forBundleId: app.id) }

    /// A Bool? override field as a toggle (off = nil, i.e. the default).
    private func optionalFlag(_ key: WritableKeyPath<AppOverride, Bool?>) -> Binding<Bool> {
        Binding(get: { override[keyPath: key] ?? false },
                set: { override[keyPath: key] = $0 ? true : nil })
    }

    var body: some View {
        Form {
            Section {
                HStack(spacing: 10) {
                    if let icon = app.icon {
                        Image(nsImage: icon).resizable().frame(width: 32, height: 32)
                    }
                    VStack(alignment: .leading) {
                        Text(app.name).font(InterfaceFont.heading)
                        Text(app.id).font(InterfaceFont.secondary).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    Text(resolved.profile.rawValue)
                        .font(InterfaceFont.key).foregroundStyle(.secondary)
                        .fixedSize()
                }
                TriStatePicker(title: "Show suggestions", value: $override.enabled)
            }
            SettingsSection("Current behavior") {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(resolved.summaryLines, id: \.self) { line in
                        HStack(alignment: .top, spacing: 6) {
                            Text("•").foregroundStyle(.secondary)
                            Text(line).font(InterfaceFont.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding(.vertical, 2)
            }
            SettingsSection("Context") {
                TriStatePicker(title: "Read conversation",
                               value: $override.readConversation)
                Text("Read visible messages through Accessibility, even when screenshots are off.")
                    .font(InterfaceFont.secondary).foregroundStyle(.secondary)
                Picker("Context size", selection: Binding(
                    get: { override.contextSize ?? "default" },
                    set: { override.contextSize = $0 == "default" ? nil : $0 }
                )) {
                    Text("Default (\(AppPolicyStore.builtinContextCap(forBundleId: app.id).formatted()))")
                        .tag("default")
                    Text("Small (300)").tag("small")
                    Text("Large (\(AppPolicyStore.chatContextCap.formatted()))").tag("large")
                }
                Text("Maximum characters from the conversation or screen.")
                    .font(InterfaceFont.secondary).foregroundStyle(.secondary)
            }
            SettingsSection("Suggestions") {
                Picker("Prediction style", selection: Binding(
                    get: { override.predictionStyle.flatMap(PredictionStyle.init(rawValue:))?.rawValue ?? "default" },
                    set: { override.predictionStyle = $0 == "default" ? nil : $0 }
                )) {
                    Text("Default").tag("default")
                    ForEach(PredictionStyle.allCases, id: \.self) { style in
                        Text(style.rawValue.capitalized).tag(style.rawValue)
                    }
                }
                TriStatePicker(title: "Mid-line suggestions", value: $override.midLineEnabled)
                Text("Suggest text even when more text follows the cursor.")
                    .font(InterfaceFont.secondary).foregroundStyle(.secondary)
                TriStatePicker(title: "Autocorrect", value: $override.autocorrectEnabled)
                TriStatePicker(title: "Learn and reuse my writing here", value: $override.learnFromWriting)
                TriStatePicker(title: "Tab key", value: $override.disableTabKey,
                              onLabel: "Disabled", offLabel: "Enabled")
                Text("Choose Disabled to reserve Tab for indenting or moving between fields.")
                    .font(InterfaceFont.secondary).foregroundStyle(.secondary)
            }
            SettingsSection("Appearance") {
                LabeledContent("Ghost text size") {
                    HStack {
                        Slider(value: Binding(
                            get: { override.ghostFontScale ?? 1 },
                            set: { override.ghostFontScale = abs($0 - 1) < 0.005 ? nil : $0 }
                        ), in: 0.8...1.2, step: 0.01)
                        .accessibilityLabel("Ghost text size")
                        .accessibilityValue((override.ghostFontScale ?? 1).formatted(.percent))
                        Text("\(Int(((override.ghostFontScale ?? 1) * 100).rounded()))%")
                            .monospacedDigit().frame(width: 44, alignment: .trailing)
                    }
                }
                LabeledContent("Vertical offset") {
                    Stepper(value: Binding(
                        get: { override.ghostVerticalOffset ?? 0 },
                        set: { override.ghostVerticalOffset = $0 == 0 ? nil : $0 }
                    ), in: -6...6, step: 0.5) {
                        Text(String(format: "%+.1f pt", override.ghostVerticalOffset ?? 0)).monospacedDigit()
                    }
                }
                Text("Adjust only if suggestions don’t line up with the app’s text.")
                    .font(InterfaceFont.secondary).foregroundStyle(.secondary)
            }
            SettingsSection("Troubleshooting") {
                Toggle("Use a text mirror", isOn: Binding(
                    get: { override.textMirror ?? false },
                    set: { override.textMirror = $0 ? true : nil }))
                Text("Show the current line and suggestion in a floating preview.")
                    .font(InterfaceFont.secondary).foregroundStyle(.secondary)
                Toggle("Suggest in small fields", isOn: Binding(
                    get: { override.ignoreSizeThresholds ?? false },
                    set: { override.ignoreSizeThresholds = $0 ? true : nil }))
                Text("Includes search boxes and other short fields.")
                    .font(InterfaceFont.secondary).foregroundStyle(.secondary)
                Toggle("Use compatibility mode", isOn: $override.improveCompatibility)
                Text("Paste via the clipboard if suggestions aren’t inserted reliably.")
                    .font(InterfaceFont.secondary).foregroundStyle(.secondary)
                Toggle("Use gray suggestion text", isOn: Binding(
                    get: { override.greySuggestion ?? false },
                    set: { override.greySuggestion = $0 ? true : nil }))
            }
            Section {
                DisclosureGroup("Insertion workarounds") {
                    Text("Insert accepted text by")
                    Picker("Insert accepted text by", selection: Binding(
                        get: { override.insertionChunkSize ?? Int.min },
                        set: { override.insertionChunkSize = $0 == Int.min ? nil : $0 })) {
                        Text("Default").tag(Int.min)
                        Text("Type").tag(16)
                        Text("Type one character at a time").tag(1)
                        Text("Type four characters at a time").tag(4)
                        Text("Paste").tag(0)
                        Text("Type first word, then paste").tag(-1)
                    }
                    .labelsHidden()
                    Toggle("Use non-breaking spaces", isOn: optionalFlag(\.nonBreakingSpaces))
                    Toggle("Send spaces as Space key presses", isOn: optionalFlag(\.spaceKeyEvents))
                    Toggle("Paste and Match Style", isOn: optionalFlag(\.pasteMatchStyle))
                    Toggle("Press Backspace after pasting", isOn: optionalFlag(\.backspaceAfterPaste))
                    Toggle("Use straight quotes", isOn: optionalFlag(\.straightQuotes))
                    Text("Adjust these only if the app changes spacing, formatting or punctuation when inserting text.")
                        .font(InterfaceFont.secondary).foregroundStyle(.secondary)
                }
            }
            SettingsSection("Custom instructions") {
                TextField("e.g. Use technical, concise language.", text: $override.customInstructions, axis: .vertical)
                    .lineLimit(2...5)
                Text("These instructions apply only to this app.")
                    .font(InterfaceFont.secondary).foregroundStyle(.secondary)
            }
            if !override.isDefault {
                Section {
                    Button("Reset to Default…", role: .destructive) { confirmingReset = true }
                        .confirmationDialog("Reset settings for " + app.name + "?", isPresented: $confirmingReset) {
                            Button("Reset App Settings", role: .destructive) { override = AppOverride() }
                        }
                }
            }
        }
        .formStyle(.grouped)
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
        Form {
            SettingsSection("Disabled websites") {
                Text("Block suggestions on a domain and all its subdomains.")
                    .font(InterfaceFont.secondary).foregroundStyle(.secondary)
                HStack {
                    TextField("example.com", text: $newDomain)
                        .textFieldStyle(.roundedBorder)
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
                ForEach(Array(settings.disabledDomains).sorted(), id: \.self) { domain in
                    HStack {
                        Image(systemName: "globe").foregroundStyle(.secondary)
                        Text(domain)
                        Spacer()
                        Button { settings.disabledDomains.remove(domain) } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Remove exclusion for " + domain)
                        .help("Show suggestions on " + domain)
                    }
                }
            }
            SettingsSection("Website instructions") {
                Text("Set a tone or language for this website.")
                    .font(InterfaceFont.secondary).foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 8) {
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
                }
                .textFieldStyle(.roundedBorder)
                ForEach(domainInstructionKeys, id: \.self) { key in
                    let host = String(key.dropFirst("domain:".count))
                    HStack(alignment: .top) {
                        SettingDescription(title: host, detail: settings.appOverrides[key]?.customInstructions ?? "")
                        Spacer()
                        Button { settings.appOverrides.removeValue(forKey: key) } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Remove instructions for " + host)
                        .help("Remove instructions")
                    }
                }
            }
            SettingsSection("Built-in chat websites") {
                Text("TabType reads visible conversations on these sites using Accessibility. Disable a site above to exclude it.")
                    .font(InterfaceFont.secondary).foregroundStyle(.secondary)
                DisclosureGroup("Chat websites (\(AppPolicyStore.chatDomains.count))") {
                    ForEach(AppPolicyStore.chatDomains.sorted(), id: \.self) { domain in
                        Label(domain, systemImage: "bubble.left.and.bubble.right")
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private var domainInstructionKeys: [String] {
        settings.appOverrides.keys.filter { $0.hasPrefix("domain:") }.sorted()
    }

    private func addDomainInstructions() {
        guard let d = WebsiteRule.host(from: newInstructionDomain) else {
            instructionError = "Enter a domain or an HTTP or HTTPS address. Subdomains are included."
            return
        }
        let text = newInstructionText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !d.isEmpty, !text.isEmpty else { return }
        var override = settings.appOverrides[AppPolicyStore.domainKey(d)] ?? AppOverride()
        override.customInstructions = text
        settings.appOverrides[AppPolicyStore.domainKey(d)] = override
        newInstructionDomain = ""
        newInstructionText = ""
        instructionError = nil
    }

    private func addDomain() {
        guard let d = WebsiteRule.host(from: newDomain) else {
            domainError = "Enter a domain or an HTTP or HTTPS address. Subdomains are included."
            return
        }
        settings.disabledDomains.insert(d)
        newDomain = ""
        domainError = nil
    }
}

// MARK: - Advanced

struct AdvancedSettingsView: View {
    @EnvironmentObject var settings: AppSettings
    @State private var deletionStatus: String?
    @State private var confirmDelete = false

    var body: some View {
        Form {
            SettingsSection("Diagnostics") {
                Toggle(isOn: $settings.verboseLog) {
                    SettingDescription(title: "Detailed event diagnostics",
                        detail: "New logs contain only fixed event names and numbers. They exclude writing, suggestions, clipboard contents, website addresses and screenshots. Older logs may contain text. Delete Logs removes those too.")
                }
                if settings.verboseLog {
                    Button("Turn Off Detailed Diagnostics") { settings.verboseLog = false }
                }
                HStack {
                    Button("Open Log in Console") { NSWorkspace.shared.open(Log.fileURL) }
                    Spacer()
                    Button("Delete Logs…", role: .destructive) { confirmDelete = true }
                        .confirmationDialog("Delete logs and legacy screenshot diagnostics?",
                                            isPresented: $confirmDelete) {
                            Button("Delete Logs", role: .destructive) {
                                Task {
                                    do {
                                        try await Log.shared.clear()
                                        deletionStatus = "Deleted logs and legacy screenshot diagnostics."
                                    } catch {
                                        deletionStatus = "Could not delete all diagnostics. \(error.localizedDescription)"
                                    }
                                }
                            }
                        }
                }
                if let deletionStatus {
                    Text(deletionStatus).font(InterfaceFont.secondary).foregroundStyle(.secondary)
                }
            }
            SettingsSection("Stored data") {
                SettingDescription(title: "Saved writing",
                    detail: "Deleting logs keeps your saved writing and iCloud sync settings.")
                PaneLink(title: "Review Saved Writing and Sync", destination: .personalization)
            }
        }
        .formStyle(.grouped)
    }
}
