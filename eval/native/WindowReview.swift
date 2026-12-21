// One-time review on an isolated Mac runner, using the app's exact Settings
// hierarchy and packaging path without starting permissions, models or the tap.
import AppKit
import SwiftUI
import ScreenCaptureKit

@main
struct WindowReview {
    @MainActor static func main() {
        let app = NSApplication.shared
        let delegate = ReviewDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        withExtendedLifetime(delegate) { app.run() }
    }
}

@MainActor
final class ReviewDelegate: NSObject, NSApplicationDelegate {
    var window: NSWindow?

    nonisolated static func capture(_ windowNumber: Int) async throws -> Data? {
        guard #available(macOS 14.4, *) else { return nil }
        let content = try await SCShareableContent.currentProcess
        guard let item = content.windows.first(where: { $0.windowID == windowNumber }) else { return nil }
        let filter = SCContentFilter(desktopIndependentWindow: item)
        let config = SCStreamConfiguration()
        config.width = Int(item.frame.width * CGFloat(filter.pointPixelScale))
        config.height = Int(item.frame.height * CGFloat(filter.pointPixelScale))
        config.showsCursor = false
        config.ignoreShadowsSingleWindow = true
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        let prefs = UserDefaults(suiteName: "TabTypeWindowReview." + UUID().uuidString)!
        let settings = AppSettings(defaults: prefs)
        settings.authorName = "Jamie Chen"
        let engine = Engine(settings: settings)
        let view = SettingsView().defaultAppStorage(prefs)
            .environmentObject(settings).environmentObject(LlamaModelManager.shared).environmentObject(engine)
        let win = SettingsWindow.make(rootView: view)
        window = win
        win.appearance = NSAppearance(named: .darkAqua)
        win.setContentSize(NSSize(width: 1000, height: 672))
        win.center()
        win.acceptsMouseMovedEvents = true
        win.makeKeyAndOrderFront(nil)
        win.makeMain()
        win.makeFirstResponder(nil)
        NSApp.activate(ignoringOtherApps: true)
        Task { @MainActor in
            let folder = Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("review")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let close = win.standardWindowButton(.closeButton)!
            let zoom = win.standardWindowButton(.zoomButton)!
            let root = win.contentView!.superview!
            @MainActor func render(_ name: String) throws {
                root.layoutSubtreeIfNeeded()
                let image = root.bitmapImageRepForCachingDisplay(in: root.bounds)!
                root.cacheDisplay(in: root.bounds, to: image)
                try image.representation(using: .png, properties: [:])!.write(to: folder.appendingPathComponent(name + ".png"))
                let span = zoom.convert(zoom.bounds, to: nil).midX - close.convert(close.bounds, to: nil).midX
                let position = close.convert(win.mouseLocationOutsideOfEventStream, from: nil)
                let line = "Active \(NSApp.isActive) key \(win.isKeyWindow) close \(close.bounds.size) span \(span) pointer in close \(close.bounds.contains(position))"
                try line.write(to: folder.appendingPathComponent(name + ".txt"), atomically: true, encoding: .utf8)
            }
            @MainActor func screenshot(_ window: NSWindow, _ name: String) async {
                do {
                    let data = try await Self.capture(window.windowNumber)
                    try data?.write(to: folder.appendingPathComponent(name + "-composited.png"))
                } catch {
                    try? error.localizedDescription.write(to: folder.appendingPathComponent(name + "-error.txt"), atomically: true, encoding: .utf8)
                }
            }
            try await Task.sleep(for: .seconds(1))
            try render("dashboard")
            await screenshot(win, "dashboard")
            // Pointer motion only on the disposable Mac. No click or outside capture.
            let center = win.convertToScreen(close.convert(close.bounds, to: nil))
            let point = CGPoint(x: center.midX, y: NSScreen.screens[0].frame.height - center.midY)
            CGWarpMouseCursorPosition(point)
            let hit = close.convert(close.bounds, to: nil)
            let location = NSPoint(x: hit.midX, y: hit.midY)
            if let move = NSEvent.mouseEvent(with: .mouseMoved, location: location, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: win.windowNumber,
                context: nil, eventNumber: 1, clickCount: 0, pressure: 0) {
                win.sendEvent(move)
            }
            try await Task.sleep(for: .milliseconds(400))
            try render("hover")
            await screenshot(win, "hover")
            let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: true)
            let overlay = SuggestionOverlay(panel: panel)
            let caret = CGRect(x: point.x + 205, y: point.y + 180, width: 1, height: 18)
            let phrase = " review the international conference arrangements together before tomorrow’s transportation planning meeting"
            for theme in ["dark", "light"] {
                panel.appearance = NSAppearance(named: theme == "dark" ? .darkAqua : .aqua)
                let prefix = "We can "
                func mode(_ suffix: String, style: SuggestionDisplayStyle = .automatic) -> SuggestionPresentation {
                    let line = CaretLine(text: prefix + suffix,
                        selection: NSRange(location: prefix.utf16.count, length: 0))
                    return SuggestionPresentation.resolve(line: line, hasCaret: true, hasSelection: false, style: style)
                }
                precondition(mode("\nLater that day") == .inline)
                precondition(overlay.showInline(text: "visit the gallery", at: caret, font: .systemFont(ofSize: 15),
                    opacity: 0.70, color: theme == "dark" ? .white : .black))
                precondition(!overlay.isShowingBubble && overlay.isShowing("visit the gallery"))
                try await Task.sleep(for: .milliseconds(240))
                await screenshot(panel, "inline-" + theme)
                precondition(mode("this Friday.") == .bubble)
                overlay.showBubble(text: "visit the gallery ", above: caret, shortcut: "Tab")
                precondition(overlay.isShowingBubble && overlay.isShowing("visit the gallery "))
                try await Task.sleep(for: .milliseconds(330))
                await screenshot(panel, "word-ahead-" + theme)
                let picker = AlternativesController()
                var changes = 0
                picker.onChange = { changes += 1 }
                picker.show(candidates: ["."], caretRect: caret, avoidingBubble: panel.frame)
                precondition(!picker.isActive)
                picker.show(candidates: ["visit", "see", "Visit"], caretRect: caret, avoidingBubble: panel.frame)
                precondition(picker.isActive && picker.candidate(at: 1) == "visit"
                             && picker.candidate(at: 2) == "see" && picker.candidate(at: 3) == nil)
                if let choices = NSApp.windows.first(where: { $0 !== panel && $0 is NSPanel && $0.isVisible }) {
                    choices.appearance = panel.appearance
                    try await Task.sleep(for: .milliseconds(330))
                    await screenshot(choices, "choices-" + theme)
                }
                picker.hide()
                precondition(changes == 2 && picker.candidate(at: 1) == nil)
                precondition(overlay.advance(typed: "visit ", remainder: "the gallery "))
                try await Task.sleep(for: .milliseconds(310))
                await screenshot(panel, "advance-" + theme)
                precondition(mode("", style: .separatePreview) == .bubble)
                overlay.showBubble(text: "WORLD!", above: caret, shortcut: "Tab")
                try await Task.sleep(for: .milliseconds(330))
                await screenshot(panel, "bubble-only-" + theme)
                overlay.showBubble(text: phrase, above: caret, shortcut: "Tab")
                try await Task.sleep(for: .milliseconds(500))
                await screenshot(panel, "preview-" + theme)
                overlay.showMirror(typedTail: "We can", suggestion: " review the draft before Friday.",
                    fieldRect: CGRect(x: point.x + 204, y: point.y + 235, width: 450, height: 25), opacity: 0.54, shortcut: "Tab")
                try await Task.sleep(for: .milliseconds(240))
                await screenshot(panel, "mirror-" + theme)
            }
            overlay.hide()
            NSApp.terminate(nil)
        }
    }
}
