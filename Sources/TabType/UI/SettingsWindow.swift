import AppKit
import SwiftUI

/// Keep the hosting view inside AppKit's unobscured content area.
@MainActor
enum SettingsWindow {
    static let minimumContentSize = NSSize(width: 780, height: 540)
    static let normalContentSize = NSSize(width: 1000, height: 672)

    static func make<Content: View>(rootView: Content) -> NSWindow {
        makeWindow(rootView, title: "TabType", size: normalContentSize,
                   minimum: minimumContentSize)
    }

    static func welcome<Content: View>(rootView: Content) -> NSWindow {
        makeWindow(rootView.frame(maxWidth: .infinity, maxHeight: .infinity), title: "Welcome to TabType")
    }

    private static func makeWindow<Content: View>(_ content: Content, title: String,
                                                   size: NSSize? = nil, minimum: NSSize? = nil) -> NSWindow {
        let hosting = NSHostingView(rootView: content)
        let initial = size ?? hosting.fittingSize
        // Let AppKit draw and track all three controls, including their group
        // hover, Option-click zoom, inactive and full-screen appearances.
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: initial),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: false)
        window.collectionBehavior.insert(.fullScreenPrimary)
        hosting.sizingOptions = []
        hosting.safeAreaRegions = []
        hosting.translatesAutoresizingMaskIntoConstraints = false
        window.contentView?.addSubview(hosting)
        let guide = window.contentLayoutGuide as! NSLayoutGuide
        NSLayoutConstraint.activate([
            hosting.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
            hosting.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
            hosting.topAnchor.constraint(equalTo: guide.topAnchor),
            hosting.bottomAnchor.constraint(equalTo: guide.bottomAnchor),
        ])
        window.contentMinSize = minimum ?? initial
        window.isReleasedWhenClosed = false
        window.title = title
        window.animationBehavior = .documentWindow
        let name = size == nil ? "TabType.Welcome" : "TabType.Settings"
        if !window.setFrameUsingName(name) { window.center() }
        window.setFrameAutosaveName(name)
        return window
    }
}
