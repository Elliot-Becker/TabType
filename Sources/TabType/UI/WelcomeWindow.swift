import AppKit
import SwiftUI

@MainActor
enum WelcomeWindow {
    static let contentSize = NSSize(width: 594, height: 505)
    static let minimumContentSize = NSSize(width: 520, height: 440)

    static func make<Content: View>(rootView: Content) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: contentSize),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        let content = NSHostingView(rootView: rootView)
        content.sizingOptions = []
        window.contentView = content
        window.title = "TabType"
        window.contentMinSize = minimumContentSize
        window.isReleasedWhenClosed = false
        window.animationBehavior = .documentWindow
        if !window.setFrameUsingName("TabType.Welcome") { window.center() }
        window.setFrameAutosaveName("TabType.Welcome")
        return window
    }
}
