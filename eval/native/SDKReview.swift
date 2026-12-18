import AppKit
import SwiftUI
import Metal

@MainActor final class SettingsNavigator {
    static let shared = SettingsNavigator()
    var pendingSection: String?
}
enum SettingsPageLayout { static let sidebarWidth: CGFloat = 216 }

@main
struct SDKReview {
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
    var windows: [NSWindow] = []
    func applicationDidFinishLaunching(_ notification: Notification) {
        let reference = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 360),
            styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        reference.toolbar = NSToolbar(identifier: "Native")
        reference.toolbarStyle = .unified
        windows = [reference, SettingsWindow.make(rootView: Text("Test window"))]
        NSApp.activate(ignoringOtherApps: true)
        Task { @MainActor in
            var report = "Metal \\(MTLCreateSystemDefaultDevice() != nil)  Reduce Transparency \\(NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency)  Increase Contrast \\(NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast)\\n"
            for (index, win) in windows.enumerated() {
                win.center()
                win.appearance = NSAppearance(named: .darkAqua)
                win.makeKeyAndOrderFront(nil)
                try await Task.sleep(for: .milliseconds(700))
                let close = win.standardWindowButton(.closeButton)!
                let zoom = win.standardWindowButton(.zoomButton)!
                let span = zoom.convert(zoom.bounds, to: nil).midX - close.convert(close.bounds, to: nil).midX
                report += "\\(index == 0 ? "Stock" : "TabType") at \\(win.backingScaleFactor)x  Active \\(NSApp.isActive) key \\(win.isKeyWindow) close \\(close.bounds.size) span \\(span)\\n"
                let root = win.contentView!.superview!
                let area = root.convert(close.bounds, from: close).insetBy(dx: -18, dy: -16)
                let rect = NSRect(x: area.minX, y: area.minY, width: 122, height: area.height)
                let image = root.bitmapImageRepForCachingDisplay(in: rect)!
                root.cacheDisplay(in: rect, to: image)
                try image.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "controls-\\(index).png"))
                win.orderOut(nil)
            }
            try report.write(toFile: "review.txt", atomically: true, encoding: .utf8)
            NSApp.terminate(nil)
        }
    }
}
