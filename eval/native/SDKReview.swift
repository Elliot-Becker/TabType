import ScreenCaptureKit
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
        let reference = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 360),
            styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        reference.toolbar = NSToolbar(identifier: "Native")
        reference.toolbarStyle = .unified
        windows = [reference, SettingsWindow.make(rootView: Text("Test window"))]
        NSApp.activate(ignoringOtherApps: true)
        Task { @MainActor in
            var report = "Metal \(MTLCreateSystemDefaultDevice() != nil)  Reduce Transparency \(NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency)  Increase Contrast \(NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast)\n"
            for (index, win) in windows.enumerated() {
                win.center()
                win.acceptsMouseMovedEvents = true
                win.appearance = NSAppearance(named: .darkAqua)
                win.makeKeyAndOrderFront(nil)
                CGWarpMouseCursorPosition(CGPoint(x: 76, y: 96))
                try await Task.sleep(for: .milliseconds(700))
                let close = win.standardWindowButton(.closeButton)!
                let zoom = win.standardWindowButton(.zoomButton)!
                let span = zoom.convert(zoom.bounds, to: nil).midX - close.convert(close.bounds, to: nil).midX
                report += "\(index == 0 ? "Stock" : "TabType") at \(win.backingScaleFactor)x  Active \(NSApp.isActive) key \(win.isKeyWindow) close \(close.bounds.size) span \(span)\n"
                let root = win.contentView!.superview!
                let area = root.convert(close.bounds, from: close).insetBy(dx: -18, dy: -16)
                let rect = NSRect(x: area.minX, y: area.minY, width: 122, height: area.height)
                let image = root.bitmapImageRepForCachingDisplay(in: rect)!
                root.cacheDisplay(in: rect, to: image)
                try image.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "controls-\(index).png"))
                let hit = close.convert(close.bounds, to: nil)
                let center = win.convertToScreen(hit)
                if let data = try? await Self.capture(win.windowNumber) {
                    try data.write(to: URL(fileURLWithPath: "controls-composited-\(index).png"))
                }
                CGWarpMouseCursorPosition(CGPoint(x: center.midX, y: NSScreen.screens[0].frame.height - center.midY))
                if let move = NSEvent.mouseEvent(with: .mouseMoved, location: NSPoint(x: hit.midX, y: hit.midY),
                    modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: win.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 0, pressure: 0) {
                    win.sendEvent(move)
                }
                try await Task.sleep(for: .milliseconds(340))
                root.cacheDisplay(in: rect, to: image)
                try image.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "hover-\(index).png"))
                report += "Pointer in Close \(hit.contains(win.mouseLocationOutsideOfEventStream))\n"
                if let data = try? await Self.capture(win.windowNumber) {
                    try data.write(to: URL(fileURLWithPath: "hover-composited-\(index).png"))
                }
                win.orderOut(nil)
            }
            try report.write(toFile: "review.txt", atomically: true, encoding: .utf8)
            NSApp.terminate(nil)
        }
    }
}
