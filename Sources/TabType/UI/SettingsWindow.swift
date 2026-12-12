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
        // A regular unified toolbar opts into the full-size macOS window chrome.
        // AppKit owns the traffic lights, including its hover glyphs and zoom menu.
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: initial),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.collectionBehavior.insert(.fullScreenPrimary)
        window.title = title
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.toolbarStyle = .unified
        let toolbar = NSToolbar(identifier: size == nil ? "Welcome" : "Workspace")
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        window.toolbar = toolbar
        window.backgroundColor = .textBackgroundColor
        if size != nil, let content = window.contentView {
            // Run the sidebar up behind the real window controls. Its contents
            // still start below the toolbar, even in full screen.
            let material = NSVisualEffectView()
            material.material = .sidebar
            material.blendingMode = .behindWindow
            material.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(material)
            NSLayoutConstraint.activate([
                material.widthAnchor.constraint(equalToConstant: SettingsPageLayout.sidebarWidth),
                material.leadingAnchor.constraint(equalTo: content.leadingAnchor),
                material.topAnchor.constraint(equalTo: content.topAnchor),
                material.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            ])
        }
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
        let inset = max(0, window.frame.height - window.contentLayoutRect.height)
        // With full-size content the frame includes the toolbar.
        let limit = minimum ?? NSSize(width: initial.width, height: initial.height + inset)
        window.contentMinSize = limit
        if size == nil { window.setContentSize(limit) }
        window.isReleasedWhenClosed = false
        window.animationBehavior = .documentWindow
        let name = size == nil ? "TabType.Welcome" : "TabType.Settings"
        if !window.setFrameUsingName(name) { window.center() }
        window.setFrameAutosaveName(name)
        return window
    }
}
