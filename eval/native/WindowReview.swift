// One-time review on an isolated Mac runner, using the app's exact Settings
// hierarchy and packaging path without starting permissions, models or the tap.
import AppKit
import SwiftUI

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
            try await Task.sleep(for: .seconds(1))
            try render("dashboard")
            // Pointer motion only on the disposable Mac. No click or outside capture.
            let center = win.convertToScreen(close.convert(close.bounds, to: nil))
            let point = CGPoint(x: center.midX, y: NSScreen.screens[0].frame.height - center.midY)
            CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: point,
                    mouseButton: .left)?.post(tap: .cghidEventTap)
            try await Task.sleep(for: .milliseconds(400))
            try render("hover")
            NSApp.terminate(nil)
        }
    }
}
