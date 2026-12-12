import AppKit
import Carbon.HIToolbox
import Combine
import SwiftUI
import TabTypeKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
    private let settings = AppSettings.shared
    private let llamaModels = LlamaModelManager.shared
    private lazy var engine = Engine(settings: settings)

    private var statusItem: NSStatusItem!
    private let statusMenu = NSMenu()
    private let updateBadge = UpdateBadgeView()
    private var settingsWindow: NSWindow?
    private var onboardingWindow: NSWindow?
    private var trustTimer: Timer?
    private var cancellables = Set<AnyCancellable>()

    func applicationDidFinishLaunching(_ notification: Notification) {
        SettingsPane.migratePreference(in: .standard)
        setupStatusItem()
        setupApplicationMenu()
        startSecureInputWatch()
        // Updates from GitHub Releases: at launch and then daily (Settings ▸ About).
        Updater.shared.checkIfDue()
        SyncManager.shared.start()   // no-op unless sync between Macs is on
        Timer.scheduledTimer(withTimeInterval: 6 * 3600, repeats: true) { _ in
            MainActor.assumeIsolated { _ = Updater.shared.checkIfDue() }
        }

        // Keep the icon current even when the menu is closed.
        settings.$isEnabled
            .receive(on: RunLoop.main)
            .sink { [weak self] enabled in
                // Visibly dim the menu-bar glyph while disabled — a silently-off
                // engine has repeatedly read as "the app is broken".
                self?.statusItem.button?.appearsDisabled = !enabled
            }
            .store(in: &cancellables)
        settings.$showMenuBarIcon
            .receive(on: RunLoop.main)
            .sink { [weak self] show in self?.statusItem.isVisible = show }
            .store(in: &cancellables)

        // Accessory button → open Settings.
        NotificationCenter.default.addObserver(
            forName: .tabTypeOpenSettings, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.openSettings() }
        }

        // Apply the "disable macOS predictive text" preference.
        applyMacOSPredictiveText()
        settings.$disableMacOSPredictiveText
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.applyMacOSPredictiveText() }
            .store(in: &cancellables)

        Log.shared.info("TabType launched. model=\(llamaModels.selectedID) ax=\(AccessibilityBridge.isTrusted()) screen=\(ScreenContextProvider.shared.hasPermission()) emoji=\(EmojiMatcher.shared.all.count)")

        // Register bundled fonts so ghost text can match fields that use them.
        Log.shared.info("ghost fonts: \(BundledFonts.families.joined(separator: ", "))")

        // The author's own writing (opt-in) → suffix index for personal phrasing.
        WritingStore.shared.importPendingFile()   // before the index is built
        PersonalIndex.shared.start()

        // Start loading the model + spell dictionary right away.
        llamaModels.start()
        llamaModels.$status
            .receive(on: RunLoop.main)
            .sink { [weak self] status in
                // Cache the static prompt head as soon as the model is ready.
                if case .ready = status { self?.engine.warmUpModel() }
            }
            .store(in: &cancellables)
        // Autocorrect and the typo gate on suggestions both use it.
        SpellChecker.shared.loadIfNeeded(language: settings.autocorrectLanguage)

        // Ask for Screen Recording up front if screen memory is on (non-blocking).
        if settings.useScreenContext && !ScreenContextProvider.shared.hasPermission() {
            ScreenContextProvider.shared.requestPermission()
        }

        // Gate on Accessibility permission.
        if AccessibilityBridge.isTrusted() {
            _ = engine.start()
            // A deliberate launch opens the workspace. Login items keep typing
            // assistance in the background without taking focus from another app.
            let event = NSAppleEventManager.shared().currentAppleEvent
            let reason = event?.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue
            if reason != AEKeyword(keyAELaunchedAsLogInItem) { openDashboard() }
        } else {
            showOnboarding()
            waitForTrustThenStart()
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !AccessibilityBridge.isTrusted() { showOnboarding() }
        else if !flag { openDashboard() }
        return true
    }

    /// A menu-bar app still needs normal app/edit commands while Settings is open.
    private func setupApplicationMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem()
        let app = NSMenu(title: "TabType")
        app.addItem(item("About TabType", pane: .about, action: #selector(openAbout)))
        app.addItem(.separator())
        app.addItem(item("Dashboard", pane: .dashboard, action: #selector(openDashboard)))
        app.addItem(item("Settings…", pane: .general, action: #selector(openSettings), key: ","))
        app.addItem(.separator())
        app.addItem(item("Quit TabType", icon: "power", action: #selector(quit), key: "q"))
        appItem.submenu = app
        main.addItem(appItem)
        let editItem = NSMenuItem()
        let edit = NSMenu(title: "Edit")
        for (title, action, key) in [("Undo", "undo:", "z"), ("Redo", "redo:", "Z"),
            ("Cut", "cut:", "x"), ("Copy", "copy:", "c"), ("Paste", "paste:", "v"), ("Select All", "selectAll:", "a")] {
            edit.addItem(NSMenuItem(title: title, action: Selector(action), keyEquivalent: key))
        }
        editItem.submenu = edit
        main.addItem(editItem)
        let windowItem = NSMenuItem()
        let window = NSMenu(title: "Window")
        window.addItem(NSMenuItem(title: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"))
        window.addItem(NSMenuItem(title: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m"))
        windowItem.submenu = window
        main.addItem(windowItem)
        NSApp.mainMenu = main
    }

    /// The model must be freed before exit: ggml aborts if Metal resources are
    /// still alive when the process tears down.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        Task { @MainActor in
            await llamaModels.shutdown()
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    // MARK: - Status bar

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "character.cursor.ibeam", accessibilityDescription: "TabType")
                ?? NSImage(systemSymbolName: "keyboard", accessibilityDescription: "TabType")
            button.image?.isTemplate = true
            updateBadge.attach(to: button)
        }
        // Only change the closed icon here. Mutating menu items while AppKit
        // tracks the pointer or keyboard would move the current selection.
        Updater.shared.$state.map(\.availableRelease).removeDuplicates()
            .sink { [weak self] release in self?.updateStatusDescription(release) }
            .store(in: &cancellables)
        statusItem.isVisible = settings.showMenuBarIcon
        statusMenu.delegate = self
        // Honor the isEnabled we set in item(...) — with auto-enable on, AppKit
        // grays out action-less items like the "Pause For…" submenu parent.
        statusMenu.autoenablesItems = false
        statusItem.menu = statusMenu
        rebuildMenu()
    }

    /// Refresh the commands at open, including pauses that expired while closed.
    /// Only the header observes download progress, keeping keyboard selection stable.
    func menuNeedsUpdate(_ menu: NSMenu) {
        rebuildMenu()
    }

    private func rebuildMenu() {
        let menu = statusMenu
        menu.removeAllItems()

        let trusted = AccessibilityBridge.isTrusted()
        let appPause = engine.frontmostAppPause()
        let app = NSWorkspace.shared.frontmostApplication
        let appEnabled = AppPolicyStore.policy(forBundleId: app?.bundleIdentifier).isEnabled
        let restriction: String?
        if !trusted { restriction = "Accessibility required" }
        else if secureInputActive { restriction = "Paused for Secure Input" }
        else if !settings.isEnabled { restriction = "Suggestions off" }
        else if engine.isPaused { restriction = "Suggestions paused" }
        else if appPause != nil { restriction = "Paused in this app" }
        else if !appEnabled { restriction = "Off in this app" }
        else { restriction = nil }

        let header = NSMenuItem()
        let host = NSHostingView(rootView: MenuStatusView(models: llamaModels, restriction: restriction))
        host.sizingOptions = []
        host.frame = NSRect(x: 0, y: 0, width: 260, height: 54)
        host.autoresizingMask = [.width]
        header.view = host
        header.isEnabled = false
        menu.addItem(header)
        if let release = Updater.shared.state.availableRelease {
            // Show notes and an explicit install button in About.
            menu.addItem(item(release.menuTitle, icon: "arrow.down.circle", action: #selector(openAbout)))
        }
        if !trusted {
            menu.addItem(item("Allow Accessibility…", icon: "accessibility", action: #selector(showOnboarding)))
        }
        if secureInputActive, let holder = secureInputHolder {
            menu.addItem(item("Secure Input in " + holder, icon: "lock.fill", enabled: false))
        }
        menu.addItem(.separator())

        if engine.isPaused || !settings.isEnabled {
            var title = settings.isEnabled ? "Resume TabType" : "Enable TabType"
            if settings.isEnabled, let until = engine.pausedUntil, until != .distantFuture {
                title += " (\(minutesLeft(until)) min left)"
            }
            menu.addItem(item(title, icon: "play.circle", action: #selector(resumeNow)))
        } else {
            menu.addItem(item("Pause TabType", icon: "pause.circle", action: #selector(toggleEnabled)))

            let pauseMenu = NSMenu()
            pauseMenu.autoenablesItems = false
            pauseMenu.addItem(item("For 15 Minutes", icon: "timer", action: #selector(pause15)))
            pauseMenu.addItem(item("For 1 Hour", icon: "timer", action: #selector(pause60)))
            pauseMenu.addItem(item("Until I Turn It Back On", icon: "moon.zzz", action: #selector(pauseIndefinitely)))
            if appEnabled, appPause == nil, let app, app.bundleIdentifier != Bundle.main.bundleIdentifier,
               let name = app.localizedName {
                pauseMenu.addItem(.separator())
                pauseMenu.addItem(item("In \(name) for 1 Hour", icon: "app.badge", action: #selector(pauseAppHour)))
            }
            let pauseItem = item("Pause For", icon: "timer")
            pauseItem.submenu = pauseMenu
            menu.addItem(pauseItem)
        }

        if let pause = appPause {
            let name = app?.localizedName ?? "This App"
            menu.addItem(item("Resume in \(name) (\(minutesLeft(pause.until)) min left)",
                              icon: "play.circle", action: #selector(resumeAppPause)))
        }

        menu.addItem(.separator())
        menu.addItem(item("Dashboard", pane: .dashboard, action: #selector(openDashboard)))
        menu.addItem(item("Settings…", pane: .general, action: #selector(openSettings), key: ","))
        menu.addItem(item("Manage Models…", pane: .engine, action: #selector(openModel)))
        menu.addItem(item("Apps and Websites…", pane: .apps, action: #selector(openApps)))
        menu.addItem(item("Statistics", pane: .statistics, action: #selector(openStatistics)))
        menu.addItem(.separator())
        menu.addItem(item("Open Log", icon: "doc.text.magnifyingglass", action: #selector(openLog)))
        menu.addItem(item("About TabType", pane: .about, action: #selector(openAbout)))

        menu.addItem(.separator())
        menu.addItem(item("Quit TabType", icon: "power", action: #selector(quit), key: "q"))
    }

    private func item(_ title: String, pane: SettingsPane, action: Selector, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.image = pane.menuImage()
        item.target = self
        return item
    }

    private func item(_ title: String, icon: String, action: Selector? = nil,
                      key: String = "", enabled: Bool = true) -> NSMenuItem {
        let menuItem = NSMenuItem(title: title, action: action, keyEquivalent: key)
        let config = NSImage.SymbolConfiguration(pointSize: InterfaceFont.menu.pointSize, weight: .regular)
        menuItem.image = NSImage(systemSymbolName: icon, accessibilityDescription: nil)?
            .withSymbolConfiguration(config)
        if action != nil { menuItem.target = self }
        // Submenu parents legitimately have no action — don't disable them.
        menuItem.isEnabled = enabled
        return menuItem
    }

    /// Another app holding macOS Secure Input silently blinds the keystroke tap —
    /// surface it instead of looking broken (Cotypist ships the same warning).
    private var secureInputActive = false
    /// The app holding Secure Input, when macOS reports it (often a password
    /// manager or a terminal with "Secure Keyboard Entry" on).
    private var secureInputHolder: String?

    /// Name of the process holding Secure Input, from the login session's
    /// `kCGSSessionSecureInputPID`.
    private static func secureInputHolderName() -> String? {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any],
              let pid = (session["kCGSSessionSecureInputPID"] as? NSNumber)?.int32Value, pid > 0 else { return nil }
        return NSRunningApplication(processIdentifier: pid)?.localizedName
    }
    private var secureInputTimer: Timer?

    private func updateStatusDescription(_ release: UpdateRelease?) {
        let warning = secureInputActive
            ? "\(secureInputHolder ?? "Another app") has Secure Input on. TabType can’t see keystrokes until it turns off."
            : nil
        updateBadge.show(version: release?.version, warning: warning)
    }

    func startSecureInputWatch() {
        secureInputTimer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let active = IsSecureEventInputEnabled()
                let holder = active ? Self.secureInputHolderName() : nil
                guard active != self.secureInputActive || holder != self.secureInputHolder else { return }
                self.secureInputActive = active
                self.secureInputHolder = holder
                self.updateStatusDescription(Updater.shared.state.availableRelease)
                if active {
                    Log.shared.info("Secure Input active (held by \(holder ?? "unknown app")) — keystroke tap is blind")
                }
            }
        }
    }

    private func minutesLeft(_ date: Date) -> Int {
        max(1, Int(ceil(date.timeIntervalSinceNow / 60)))
    }

    // MARK: - Actions

    @objc private func toggleEnabled() {
        settings.isEnabled.toggle()
    }

    @objc private func pause15() { engine.pause(minutes: 15) }
    @objc private func pause60() { engine.pause(minutes: 60) }
    @objc private func pauseIndefinitely() { engine.pause(minutes: nil) }
    @objc private func resumeNow() {
        engine.resume()
        if !settings.isEnabled { settings.isEnabled = true }
    }
    @objc private func resumeAppPause() { engine.resumeFrontmostAppPause() }
    @objc private func pauseAppHour() { engine.pauseFrontmostApp(minutes: 60) }

    @objc private func openDashboard() { showWorkspace(.dashboard) }
    @objc private func openModel() { showWorkspace(.engine) }
    @objc private func openApps() { showWorkspace(.apps) }
    @objc private func openStatistics() { showWorkspace(.statistics) }
    @objc private func openAbout() { showWorkspace(.about) }

    @objc private func openSettings() {
        let saved = UserDefaults.standard.string(forKey: "settings.lastPreference")
        showWorkspace(SettingsPane.preference(for: saved))
    }

    private func showWorkspace(_ pane: SettingsPane) {
        SettingsNavigator.shared.pendingSection = pane
        if settingsWindow == nil {
            let view = SettingsView().environmentObject(settings).environmentObject(llamaModels)
                .environmentObject(engine)
            let window = SettingsWindow.make(rootView: view)
            window.delegate = self
            settingsWindow = window
        }
        // Give TabType a Dock icon + Cmd-Tab entry while Settings is open — as a
        // menu-bar-only (.accessory) app, clicking another app would otherwise send
        // this window behind it with no way back except reopening from the menu bar.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        if settingsWindow?.isMiniaturized == true { settingsWindow?.deminiaturize(nil) }
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    @objc private func showOnboarding() {
        if onboardingWindow == nil {
            let view = OnboardingView(
                onGrant: { AccessibilityBridge.requestTrust() },
                onGrantScreen: { _ = ScreenContextProvider.shared.requestPermission() },
                onDone: { [weak self] in
                    self?.onboardingWindow?.close()
                    self?.showWorkspace(.setup)
                }
            ).environmentObject(settings)
            onboardingWindow = SettingsWindow.welcome(rootView: view)
        }
        NSApp.activate(ignoringOtherApps: true)
        if onboardingWindow?.isMiniaturized == true { onboardingWindow?.deminiaturize(nil) }
        onboardingWindow?.makeKeyAndOrderFront(nil)
    }

    @objc private func openLog() {
        NSWorkspace.shared.open(Log.fileURL)
    }

    /// Best-effort: write the global default that controls macOS inline predictive
    /// text so it doesn't conflict with TabType. Fully applies after log out/in.
    private func applyMacOSPredictiveText() {
        MacOSPredictionPreference().apply(disabled: settings.disableMacOSPredictiveText)
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }

    // MARK: - NSWindowDelegate

    func windowWillClose(_ notification: Notification) {
        guard notification.object as? NSWindow === settingsWindow else { return }
        // Revert to menu-bar-only now that Settings is closed.
        NSApp.setActivationPolicy(.accessory)
    }

    // MARK: - Permission polling

    private func waitForTrustThenStart() {
        trustTimer?.invalidate()
        trustTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if AccessibilityBridge.isTrusted() {
                    self.trustTimer?.invalidate()
                    self.trustTimer = nil
                    _ = self.engine.start()
                }
            }
        }
    }
}
