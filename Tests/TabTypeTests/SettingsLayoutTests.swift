import AppKit
import SwiftUI
import XCTest
@testable import TabType

@MainActor
final class SettingsLayoutTests: XCTestCase {
    /// Exercise the real hosted tree, including in-window jumps from the menu bar.
    func testSearchStaysInsideContentAtMinimumAndNormalSizes() throws {
        _ = NSApplication.shared
        let previousPolicy = ContentAccessPolicy.engineAllowsContent
        let suite = "TabType.Layout." + UUID().uuidString
        let fixtures = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { fixtures.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: fixtures)
        settings.authorName = "Jamie Chen"
        // Opening Personalization must never unlock the developer's writing
        // history, apply retention to it, or look up an iCloud passphrase.
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let vault = TestWritingKeyVault()
        let store = WritingStore(directory: directory, keyVault: vault)
        let sync = SyncManager(defaults: fixtures, settings: settings) { store }
        XCTAssertNil(store.storageIssue)
        XCTAssertFalse(sync.enabled)
        let stats = try makeActivity(in: fixtures)
        let updater = try makeUpdater(in: fixtures)
        let apps = [
            ("ChatGPT", "com.openai.codex", "bubble.left.and.text.bubble.right"),
            ("Claude", "com.anthropic.claudefordesktop", "asterisk"),
            ("Messages", "com.apple.MobileSMS", "message"),
            ("Notes", "com.apple.Notes", "note.text"),
            ("Safari", "com.apple.Safari", "safari"),
            ("Terminal", "com.apple.Terminal", "terminal")
        ].map { name, id, symbol in
            AppsSettingsView.RunningApp(id: id, name: name, icon: NSImage(systemSymbolName: symbol, accessibilityDescription: nil))
        }
        let env = ProcessInfo.processInfo.environment
        let rendering = env["GITHUB_ACTIONS"] == "true" && env["TABTYPE_LAYOUT_ARTIFACTS"] != nil
        let previousActivation = NSApp.activationPolicy()
        if rendering {
            NSApp.setActivationPolicy(.regular)
            if !NSApp.isRunning { NSApp.finishLaunching() }
        }
        let engine = Engine(settings: settings)
        let navigator = SettingsNavigator.shared
        let previousRequest = navigator.pendingSection
        defer {
            if rendering { NSApp.setActivationPolicy(previousActivation) }
            navigator.pendingSection = previousRequest
            ContentAccessPolicy.engineAllowsContent = previousPolicy
        }
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            for size in [SettingsWindow.minimumContentSize, NSSize(width: 860, height: 620), SettingsWindow.normalContentSize] {
                navigator.pendingSection = nil
                fixtures.set(SettingsPane.apps.rawValue, forKey: "settings.lastPane")
                fixtures.set(SettingsPane.apps.rawValue, forKey: "settings.lastPreference")
                let view = SettingsView(statistics: stats, updater: updater, runningApps: apps) {
                    PersonalizationPane(store: store, sync: sync)
                }
                    .defaultAppStorage(fixtures)
                    .environmentObject(settings)
                    .environmentObject(LlamaModelManager.shared)
                    .environmentObject(engine)
                let window = SettingsWindow.make(rootView: view)
                defer { window.close() }
                window.appearance = NSAppearance(named: appearance)
                window.setContentSize(size)
                if rendering {
                    window.makeKeyAndOrderFront(nil)
                    window.makeMain()
                    window.makeFirstResponder(nil)
                    NSApp.activate()
                }
                // Capture the actual cold-open Dashboard before expanding Settings.
                for pane in SettingsPane.allCases {
                    if pane != .dashboard { navigator.pendingSection = pane }
                    for _ in 0..<5 {
                        window.contentView?.layoutSubtreeIfNeeded()
                        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.02))
                    }
                    let context = "\(pane.rawValue) at \(size) / \(appearance)"
                    XCTAssertNil(navigator.pendingSection, context)
                    XCTAssertEqual(fixtures.string(forKey: "settings.lastPane"), pane.rawValue, context)
                    let preference = pane == .dashboard ? SettingsPane.apps : pane
                    XCTAssertEqual(fixtures.string(forKey: "settings.lastPreference"), preference.rawValue, context)
                    let content = window.contentLayoutRect
                    let root = try XCTUnwrap(window.contentView)
                    try captureIfRequested(window, pane: pane, size: size, appearance: appearance)
                    let field = try XCTUnwrap(findSearch(in: root), "Native settings search field in " + context)
                    let frame = field.convert(field.bounds, to: nil)
                    XCTAssertGreaterThan(frame.width, 0)
                    XCTAssertGreaterThan(frame.height, 0)
                    XCTAssertTrue(content.insetBy(dx: -1, dy: -1).contains(frame),
                        "Search \(frame) exceeds \(content) in \(context)")
                }
            }
        }
        XCTAssertEqual(store.documentCount, 0)
        XCTAssertEqual(vault.insertions, 1)
        XCTAssertFalse(sync.enabled)
    }

    /// An isolated feed with no request to GitHub and no installable file.
    private func makeUpdater(in defaults: UserDefaults) throws -> Updater {
        let channel = UpdateFeed.Channel(repo: "example/TabType", configured: true)
        let root = "https://github.com/\(channel.repo)/releases"
        let history = UpdateHistory(defaults: defaults, currentVersion: "2.3.0", channel: channel)
        history.record(UpdateRelease(version: "2.3.1", tag: "v2.3.1",
            page: try XCTUnwrap(URL(string: root + "/tag/v2.3.1")),
            dmg: try XCTUnwrap(URL(string: root + "/download/v2.3.1/TabType-2.3.1.dmg")),
            size: 1, sha256: String(repeating: "0", count: 64)))
        let updater = Updater(defaults: defaults, currentVersion: history.currentVersion, channel: channel) { _ in
            throw URLError(.notConnectedToInternet)
        }
        XCTAssertEqual(updater.state.availableRelease?.version, "2.3.1")
        return updater
    }

    /// Isolated activity for exercising nonempty charts at both window sizes.
    private func makeActivity(in defaults: UserDefaults) throws -> Statistics {
        var activity = WritingActivity()
        let counts = [33, 46, 29, 51, 63, 44, 38]
        let now = Date()
        for (offset, accepts) in counts.enumerated() {
            let date = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: offset - 6, to: now))
            for index in 0..<(accepts * 3) {
                activity.record(.shown, at: date, defaults: defaults)
                if index < accepts {
                    activity.record(.accepted(words: index.isMultiple(of: 2) ? 1 : 3), at: date, defaults: defaults)
                }
            }
        }
        let total = counts.reduce(0, +)
        let multi = counts.map { $0 / 2 }.reduce(0, +)
        defaults.set(total * 3, forKey: "stat_suggestionsShown")
        defaults.set(total, forKey: "stat_suggestionsAccepted")
        defaults.set(total + multi * 2, forKey: "stat_wordsCompleted")
        defaults.set(total - multi, forKey: "stat_acceptsSingleWord")
        defaults.set(multi, forKey: "stat_acceptsMultiWord")
        defaults.set(1_026, forKey: "stat_funnel_requested")
        defaults.set([62, 121, 105, 102, 183, 82, 100, 144, 75], forKey: "stat_latencySamples")
        return Statistics(defaults: defaults)
    }

    func testWelcomeUsesItsContentSize() {
        _ = NSApplication.shared
        let welcome = OnboardingView(onGrant: {}, onGrantScreen: {}, onDone: {})
            .environmentObject(AppSettings.shared)
        let window = SettingsWindow.welcome(rootView: welcome)
        defer { window.close() }
        let size = window.contentMinSize
        XCTAssertEqual(size.width, 520, accuracy: 1)
        XCTAssertGreaterThan(size.height, 300)
        XCTAssertLessThan(size.height, 680)
    }

    func testWelcomeAndDashboardUseIndependentNativeWindows() {
        _ = NSApplication.shared
        let welcome = SettingsWindow.welcome(rootView: Text("Welcome").frame(width: 520, height: 400))
        let dashboard = SettingsWindow.make(rootView: Text("Dashboard"))
        defer { welcome.close(); dashboard.close() }
        XCTAssertFalse(welcome === dashboard)
        XCTAssertEqual(welcome.title, "Welcome to TabType")
        XCTAssertEqual(dashboard.title, "TabType")
        XCTAssertEqual(welcome.frameAutosaveName, "TabType.Welcome")
        XCTAssertEqual(dashboard.frameAutosaveName, "TabType.Settings")
        XCTAssertGreaterThan(dashboard.contentMinSize.width, welcome.contentMinSize.width)
    }

    func testCloseReleasesWorkspaceAndClearsPendingNavigationButKeepsWelcome() {
        _ = NSApplication.shared
        let navigator = SettingsNavigator.shared
        let previous = navigator.pendingSection
        defer { navigator.pendingSection = previous }
        var lastCloses = 0
        let windows = WorkspaceWindows { lastCloses += 1 }
        let welcome = SettingsWindow.welcome(rootView: Text("Welcome").frame(width: 520, height: 400))
        let workspace = SettingsWindow.make(rootView: Text("Dashboard"))
        windows.welcome = welcome
        windows.workspace = workspace
        navigator.pendingSection = .apps
        workspace.close()
        XCTAssertNil(windows.workspace)
        XCTAssertNil(navigator.pendingSection)
        XCTAssertTrue(windows.windowToReopen === welcome)
        XCTAssertEqual(lastCloses, 0)
        welcome.close()
        XCTAssertNil(windows.windowToReopen)
        XCTAssertEqual(lastCloses, 1)
        XCTAssertFalse(windows.isQuitting)
    }

    func testQuitClosesBothWindowsBeforeAsyncShutdown() {
        _ = NSApplication.shared
        let navigator = SettingsNavigator.shared
        let previous = navigator.pendingSection
        defer { navigator.pendingSection = previous }
        let windows = WorkspaceWindows { XCTFail("Quit must not return to menu bar mode") }
        windows.welcome = SettingsWindow.welcome(rootView: Text("Welcome").frame(width: 520, height: 400))
        windows.workspace = SettingsWindow.make(rootView: Text("Dashboard"))
        windows.closeForQuit()
        XCTAssertTrue(windows.isQuitting)
        XCTAssertNil(windows.welcome)
        XCTAssertNil(windows.workspace)
        XCTAssertNil(windows.windowToReopen)
    }

    func testStandardWindowControls() throws {
        _ = NSApplication.shared
        let sample = Text("TabType").frame(width: 520, height: 400)
        for window in [SettingsWindow.make(rootView: sample), SettingsWindow.welcome(rootView: sample)] {
            defer { window.close() }
            window.contentView?.layoutSubtreeIfNeeded()
            XCTAssertTrue(window.styleMask.contains([.titled, .closable, .miniaturizable, .resizable]))
            XCTAssertEqual(window.toolbarStyle, .unified)
            XCTAssertEqual(window.tabbingMode, .disallowed)
            XCTAssertFalse(window.isRestorable)
            XCTAssertNotNil(window.toolbar)
            XCTAssertEqual(window.titleVisibility, .hidden)
            XCTAssertTrue(window.titlebarAppearsTransparent)
            XCTAssertTrue(window.styleMask.contains(.fullSizeContentView))
            for type in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
                let button = try XCTUnwrap(window.standardWindowButton(type))
                XCTAssertTrue(button.window === window)
                XCTAssertFalse(button.isHidden)
                XCTAssertGreaterThan(button.frame.width, 0)
            }
        }
    }

    func testUpdateBadgeSharesItsButtonAndPreservesOtherWarnings() {
        _ = NSApplication.shared
        let button = NSButton(frame: NSRect(x: 0, y: 0, width: 30, height: 22))
        let badge = UpdateBadgeView()
        badge.attach(to: button)
        XCTAssertTrue(badge.isHidden)
        badge.show(version: "2.2.0", warning: "Paused")
        button.layoutSubtreeIfNeeded()
        XCTAssertFalse(badge.isHidden)
        XCTAssertTrue(button.bounds.contains(badge.frame))
        XCTAssertEqual(badge.frame.width, 8, accuracy: 0.01)
        XCTAssertNil(badge.hitTest(NSPoint(x: badge.frame.midX, y: badge.frame.midY)))
        XCTAssertEqual(button.accessibilityLabel(), "TabType 2.2.0 update available")
        XCTAssertEqual(button.toolTip, "TabType 2.2.0 update available\nPaused")
        badge.show(version: nil, warning: "Paused")
        XCTAssertTrue(badge.isHidden)
        XCTAssertEqual(button.accessibilityLabel(), "TabType")
        XCTAssertEqual(button.toolTip, "Paused")
        badge.show(version: nil, warning: nil)
        XCTAssertNil(button.toolTip)
    }

    /// Exercise the actual status-bar button in the disposable test session.
    /// A local test run must leave the developer's menu bar alone.
    func testHostedStatusButtonWithAnUpdate() throws {
        guard ProcessInfo.processInfo.environment["GITHUB_ACTIONS"] == "true" else { return }
        _ = NSApplication.shared
        let suite = "TabType.Menu." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        defer { NSStatusBar.system.removeStatusItem(status) }
        let button = try XCTUnwrap(status.button)
        button.image = NSImage(systemSymbolName: "character.cursor.ibeam", accessibilityDescription: "TabType")
        let updater = try makeUpdater(in: defaults)
        var didOpen = false
        let controller = UpdateMenuController(updater: updater, button: button) { didOpen = true }
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.addItem(NSMenuItem())
        menu.addItem(try XCTUnwrap(controller.item))
        status.menu = menu
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.1))
        button.layoutSubtreeIfNeeded()
        XCTAssertFalse(controller.badge.isHidden)
        XCTAssertTrue(button.bounds.contains(controller.badge.frame))
        XCTAssertEqual(button.accessibilityLabel(), "TabType 2.3.1 update available")
        XCTAssertEqual(status.menu?.item(at: 1)?.title, "Update Available · 2.3.1…")
        menu.performActionForItem(at: 1)
        XCTAssertTrue(didOpen)
        XCTAssertFalse(updater.state.isBusy)
    }

    func testMenuTypographyAndTemplateArtwork() {
        _ = NSApplication.shared
        XCTAssertEqual(InterfaceFont.menu, NSFont.menuFont(ofSize: 0))
        XCTAssertGreaterThanOrEqual(InterfaceFont.detail.pointSize, 12)
        for pane in SettingsPane.allCases {
            let image = pane.menuImage()
            XCTAssertTrue(image.isTemplate, pane.rawValue)
            XCTAssertEqual(image.size, NSSize(width: 17, height: 17))
            let rect = CGRect(origin: .zero, size: image.size)
            let bounds = pane.iconPath(in: rect).boundingBoxOfPath
            XCTAssertFalse(bounds.isEmpty, pane.rawValue)
            XCTAssertTrue(rect.contains(bounds), pane.rawValue)
        }
    }

    /// Render only this test window on GitHub's disposable macOS runner.
    /// Never read the desktop, the active app or a developer's real settings.
    private func captureIfRequested(_ window: NSWindow, pane: SettingsPane, size: NSSize,
                                    appearance: NSAppearance.Name) throws {
        let env = ProcessInfo.processInfo.environment
        guard env["GITHUB_ACTIONS"] == "true", let directory = env["TABTYPE_LAYOUT_ARTIFACTS"],
              size == SettingsWindow.normalContentSize || size == SettingsWindow.minimumContentSize else { return }
        let folder = URL(fileURLWithPath: directory, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let theme = appearance == .aqua ? "light" : "dark"
        let name = "\(pane.rawValue)-\(theme)-\(Int(size.width)).png"
        if pane == .general, size == SettingsWindow.normalContentSize {
            let close = try XCTUnwrap(window.standardWindowButton(.closeButton))
            let zoom = try XCTUnwrap(window.standardWindowButton(.zoomButton))
            let span = zoom.convert(zoom.bounds, to: nil).midX - close.convert(close.bounds, to: nil).midX
            if #available(macOS 26.0, *) {
                // The legacy controls have 12pt buttons with a 40pt span.
                XCTAssertGreaterThanOrEqual(close.bounds.width, 14)
                XCTAssertGreaterThanOrEqual(abs(span), 46)
            }
            print("Window review \(theme) active \(NSApp.isActive) key \(window.isKeyWindow) close \(close.bounds.size) span \(span)")
        }
        let view = try XCTUnwrap(window.contentView?.superview)
        view.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: folder.appendingPathComponent(name))
    }

    private func findSearch(in view: NSView) -> NSTextField? {
        if let field = view as? NSTextField, field.placeholderString == "Find a setting" { return field }
        for child in view.subviews {
            if let field = findSearch(in: child) { return field }
        }
        return nil
    }
}
