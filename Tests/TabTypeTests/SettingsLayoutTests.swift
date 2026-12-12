import AppKit
import SwiftUI
import XCTest
@testable import TabType

@MainActor
final class SettingsLayoutTests: XCTestCase {
    /// Exercise the real hosted tree, including in-window jumps from the menu bar.
    func testSearchStaysInsideContentAtMinimumAndNormalSizes() throws {
        _ = NSApplication.shared
        let defaults = UserDefaults.standard
        let previousPane = defaults.object(forKey: "settings.lastPane")
        let previousPreference = defaults.object(forKey: "settings.lastPreference")
        let previousPolicy = ContentAccessPolicy.engineAllowsContent
        let suite = "TabType.Layout." + UUID().uuidString
        let fixtures = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { fixtures.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: fixtures)
        settings.authorName = "Jamie Chen"
        let stats = try makeActivity(in: fixtures)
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
            NSApp.activate()
        }
        let engine = Engine()
        let navigator = SettingsNavigator.shared
        let previousRequest = navigator.pendingSection
        defer {
            if rendering { NSApp.setActivationPolicy(previousActivation) }
            navigator.pendingSection = previousRequest
            defaults.set(previousPane, forKey: "settings.lastPane")
            defaults.set(previousPreference, forKey: "settings.lastPreference")
            ContentAccessPolicy.engineAllowsContent = previousPolicy
        }
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            for size in [SettingsWindow.minimumContentSize, NSSize(width: 860, height: 620), SettingsWindow.normalContentSize] {
                navigator.pendingSection = .general
                let view = SettingsView(statistics: stats, runningApps: apps).environmentObject(settings)
                    .environmentObject(LlamaModelManager.shared)
                    .environmentObject(engine)
                let window = SettingsWindow.make(rootView: view)
                defer { window.close() }
                window.appearance = NSAppearance(named: appearance)
                window.setContentSize(size)
                if rendering {
                    window.makeKeyAndOrderFront(nil)
                    window.makeFirstResponder(nil)
                }
                for pane in [SettingsPane.general] + SettingsPane.allCases.filter({ $0 != .general }) {
                    navigator.pendingSection = pane
                    for _ in 0..<5 {
                        window.contentView?.layoutSubtreeIfNeeded()
                        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.02))
                    }
                    let context = "\(pane.rawValue) at \(size) / \(appearance)"
                    XCTAssertNil(navigator.pendingSection, context)
                    XCTAssertEqual(defaults.string(forKey: "settings.lastPane"), pane.rawValue, context)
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

    func testStandardWindowControls() throws {
        _ = NSApplication.shared
        let sample = Text("TabType").frame(width: 520, height: 400)
        for window in [SettingsWindow.make(rootView: sample), SettingsWindow.welcome(rootView: sample)] {
            defer { window.close() }
            window.contentView?.layoutSubtreeIfNeeded()
            XCTAssertTrue(window.styleMask.contains([.titled, .closable, .miniaturizable, .resizable]))
            XCTAssertEqual(window.toolbarStyle, .unified)
            XCTAssertNotNil(window.toolbar)
            XCTAssertEqual(window.titleVisibility, .hidden)
            XCTAssertTrue(window.titlebarAppearsTransparent)
            XCTAssertTrue(window.styleMask.contains(.fullSizeContentView))
            for type in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
                let button = try XCTUnwrap(window.standardWindowButton(type))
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
