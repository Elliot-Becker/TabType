import SwiftUI
import AppKit
import Combine
import TabTypeKit

struct SettingsView: View {
    let statistics: Statistics
    let updater: Updater
    let runningApps: [AppsSettingsView.RunningApp]?
    private let personalization: @MainActor () -> PersonalizationPane

    init(statistics: Statistics = .shared, updater: Updater = .shared,
         runningApps: [AppsSettingsView.RunningApp]? = nil,
         personalization: @escaping @MainActor () -> PersonalizationPane = {
             PersonalizationPane(store: .shared, sync: .shared)
         }) {
        self.statistics = statistics
        self.updater = updater
        self.runningApps = runningApps
        // Resolve the writing store only when this pane is actually opened.
        self.personalization = personalization
    }

    @AppStorage("settings.lastPane") private var lastPane = SettingsPane.dashboard.rawValue
    @AppStorage("settings.lastPreference") private var lastPreference = SettingsPane.general.rawValue
    @EnvironmentObject private var settings: AppSettings
    @ObservedObject private var navigator = SettingsNavigator.shared
    @State private var expanded = false
    @State private var search = ""
    @FocusState private var finding: Bool

    private var pane: SettingsPane { SettingsPane(rawValue: lastPane) ?? .dashboard }
    private var results: [(String, [SettingsPane])] { SettingsPane.results(for: search) }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var focusedItem: SidebarItem?
    @State private var activations: [SidebarItem: Int] = [:]

    private var visibleItems: [SidebarItem] {
        SidebarItem.visible(query: search, expanded: expanded)
    }

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                brand
                searchField
                navigation
                if !expanded && search.isEmpty {
                    quickKeys.transition(.opacity)
                }
                SettingsRule().padding(.horizontal, 16)
                profile
            }
            .frame(width: SettingsPageLayout.sidebarWidth)
            Divider()
            VStack(alignment: .leading, spacing: 0) {
                if pane != .dashboard {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(pane.rawValue).font(InterfaceFont.title)
                            .accessibilityAddTraits(.isHeader)
                        Text(pane.summary)
                            .accessibilityIdentifier("settings.summary")
                            .font(InterfaceFont.secondary).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.horizontal, 30)
                    .frame(maxWidth: pane == .apps ? .infinity : SettingsPageLayout.columnWidth, alignment: .leading)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 6).padding(.bottom, 17)
                    SettingsRule()
                }
                detail
                    .id(pane)
                    .frame(minWidth: 530, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: .textBackgroundColor))
        }
        .font(InterfaceFont.body)
        .onAppear { expanded = !pane.isOverview }
        .onChange(of: navigator.pendingSection, initial: true) { _, pending in
            guard let pending else { return }
            open(pending)
            navigator.pendingSection = nil
        }
    }

    private var brand: some View {
        Button { activate(.pane(.dashboard)) } label: {
            HStack(spacing: 9) {
                PaneIcon(pane: .textTools)
                    .foregroundStyle(.primary)
                    .frame(width: 26, height: 26)
                    .background(.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                Text("TabType").font(InterfaceFont.sample.weight(.semibold))
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Open Dashboard")
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 18).padding(.top, 6)
    }

    private var navigation: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 1) {
                    rows(results.flatMap(\.1).filter(\.isOverview))
                    if search.isEmpty { sidebarButton(.settings) }
                    if results.isEmpty {
                        VStack(spacing: 9) {
                            Text("No matching settings").foregroundStyle(.secondary)
                            Button("Clear Search") { search = ""; finding = true }
                        }
                        .frame(maxWidth: .infinity).padding(.top, 24)
                    } else {
                        let show = expanded || !search.isEmpty
                        SidebarReveal(progress: show ? 1 : 0) {
                            VStack(alignment: .leading, spacing: 1) {
                                ForEach(results.filter { $0.1.first?.isOverview == false }, id: \.0) { group in
                                    SettingsRule().padding(.horizontal, 10).padding(.vertical, 5)
                                    VStack(alignment: .leading, spacing: 1) { rows(group.1) }
                                        .accessibilityElement(children: .contain)
                                        .accessibilityLabel(group.0)
                                }
                            }
                            .opacity(show ? 1 : 0)
                        }
                        .clipped()
                        .allowsHitTesting(show)
                        .accessibilityHidden(!show)
                        .disabled(!show)
                    }
                }
                .padding(.horizontal, 12).padding(.vertical, 6)
                .onMoveCommand(perform: move)
            }
            .onChange(of: pane, initial: true) { _, selection in
                if !selection.isOverview { proxy.scrollTo(SidebarItem.pane(selection)) }
            }
            .onChange(of: expanded) { _, isOpen in
                if isOpen && !pane.isOverview { proxy.scrollTo(SidebarItem.pane(pane)) }
            }
            .onChange(of: search) { _, value in
                if let first = visibleItems.first {
                    proxy.scrollTo(value.isEmpty ? .pane(pane) : first, anchor: value.isEmpty ? nil : .top)
                }
            }
        }
    }

    private func rows(_ panes: [SettingsPane]) -> some View {
        ForEach(panes) { item in sidebarButton(.pane(item)) }
    }

    private func sidebarButton(_ item: SidebarItem) -> some View {
        let selected = item == .pane(pane) || (item == .settings && !expanded && !pane.isOverview)
        return Button { activate(item) } label: {
            PaneRow(item: item, expanded: expanded, activation: activations[item, default: 0])
        }
        .buttonStyle(SidebarButtonStyle(selected: selected))
        .focused($focusedItem, equals: item)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityValue(item == .settings ? (expanded ? "Expanded" : "Collapsed") : "")
        .id(item)
    }

    private func activate(_ item: SidebarItem) {
        if !reduceMotion { activations[item, default: 0] += 1 }
        switch item {
        case .settings:
            withAnimation(reduceMotion ? nil : .smooth(duration: 0.28)) {
                expanded.toggle()
            }
        case .pane(let destination):
            open(destination)
        }
    }

    private func move(_ direction: MoveCommandDirection) {
        let current = focusedItem ?? .pane(pane)
        if current == .settings && ((direction == .right && !expanded) || (direction == .left && expanded)) {
            activate(.settings)
            return
        }
        guard direction == .up || direction == .down else { return }
        let items = visibleItems
        guard let index = items.firstIndex(of: current) else { return }
        let next = index + (direction == .down ? 1 : -1)
        guard items.indices.contains(next) else { return }
        focusedItem = items[next]
        if case .pane = items[next] { activate(items[next]) }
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
            .background(.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 13))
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
                    .background(.primary.opacity(0.085), in: Circle())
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
        .padding(.horizontal, 18).padding(.vertical, 12)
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
        .modifier(SettingsSearchField(focused: finding))
        .padding(.horizontal, 12).padding(.top, 15).padding(.bottom, 7)
    }

    private func open(_ destination: SettingsPane) {
        search = ""
        finding = false
        select(destination)
    }

    private func select(_ destination: SettingsPane) {
        if !destination.isOverview { expanded = true }
        if destination != .dashboard { lastPreference = destination.rawValue }
        lastPane = destination.rawValue
    }

    @ViewBuilder private var detail: some View {
        switch pane {
        case .dashboard: DashboardView(stats: statistics)
        case .setup: SetupPane()
        case .general: GeneralSettingsView()
        case .engine: ModelSettingsView()
        case .context: ContextPane()
        case .personalization: personalization()
        case .textTools: TextToolsPane()
        case .emoji: EmojiPane()
        case .shortcuts: ShortcutsPane()
        case .apps: AppsSettingsView(runningApps: runningApps)
        case .advanced: AdvancedSettingsView()
        case .statistics: StatisticsPane(stats: statistics)
        case .about: AboutPane(updater: updater)
        }
    }
}

// MARK: - General

struct GeneralSettingsView: View {
    @EnvironmentObject var settings: AppSettings
    @State private var launchAtLogin = LaunchAtLogin.isEnabled
    @State private var cotypistRunning = false

    private var predictionDetail: String {
        switch settings.predictionStyle {
        case .careful: "Show fewer suggestions and keep them short."
        case .balanced: "Balance how often suggestions appear with how confident the model is."
        case .frequent: "Offer longer phrases more often, even when the model is less certain."
        }
    }

    private func refreshAutocompleteConflict() {
        cotypistRunning = NSWorkspace.shared.runningApplications.contains { $0.bundleIdentifier == "app.cotypist.Cotypist" }
    }

    var body: some View {
        SettingsPage {
            SettingsSection("Suggestions", link: PaneLink(title: "Edit Shortcuts", destination: .shortcuts)) {
                Toggle("Show suggestions", isOn: $settings.isEnabled)
                if cotypistRunning && settings.isEnabled {
                    SettingsRow("Cotypist is also running", detail: "Quit Cotypist or pause TabType to avoid overlapping suggestions.") {
                        Button("Pause TabType") { settings.isEnabled = false }
                    }
                }
                SettingsRow("Prediction style", detail: predictionDetail) {
                    SettingsChoice("Prediction style", selection: $settings.predictionStyle,
                                   options: PredictionStyle.allCases.map { ($0, $0.rawValue.capitalized) })
                }
                SettingsRow("Suggestion length") {
                    SettingsChoice("Suggestion length", selection: $settings.completionLength, options: [
                        ("short", "Short (1–2 words)"),
                        ("medium", "Medium (2–4 words)"),
                        ("long", "Long (4–7 words)"),
                        ("verylong", "Very long (7–10 words)")
                    ])
                }
            }
            SettingsSection("Appearance") {
                SettingsRow("Suggestion display", detail: settings.suggestionDisplayStyle.explanation) {
                    SettingsChoice("Suggestion display", selection: $settings.suggestionDisplayStyle,
                                   options: SuggestionDisplayStyle.allCases.map { ($0, $0.title) })
                    .accessibilityIdentifier("settings.suggestionDisplay")
                }
                HStack(spacing: 12) {
                    Text("Ghost text opacity")
                    Spacer()
                    Slider(value: $settings.ghostOpacity, in: 0.2...1.0)
                        .frame(width: 150)
                        .accessibilityLabel("Ghost text opacity")
                        .accessibilityValue(settings.ghostOpacity.formatted(.percent.precision(.fractionLength(0))))
                    Text(settings.ghostOpacity, format: .percent.precision(.fractionLength(0)))
                        .foregroundStyle(.secondary).monospacedDigit().frame(width: 42, alignment: .trailing)
                        .accessibilityHidden(true)
                }
                .disabled(settings.suggestionDisplayStyle == .separatePreview)
                SuggestionPreview()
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
        .onAppear(perform: refreshAutocompleteConflict)
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didLaunchApplicationNotification)) { _ in refreshAutocompleteConflict() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didTerminateApplicationNotification)) { _ in refreshAutocompleteConflict() }
    }
}

// MARK: - Advanced

struct AdvancedSettingsView: View {
    @EnvironmentObject var settings: AppSettings
    @State private var deletionStatus: String?
    @State private var confirmDelete = false

    var body: some View {
        SettingsPage {
            SettingsSection("Diagnostics") {
                Toggle(isOn: $settings.verboseLog) {
                    SettingDescription(title: "Detailed event diagnostics",
                        detail: "New logs contain only fixed event names and numbers. They exclude writing, suggestions, clipboard contents, website addresses and screenshots. Older logs may contain text. Delete Logs removes those too.")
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
    }
}
