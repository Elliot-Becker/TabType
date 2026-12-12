import AppKit
import Combine

/// Both the closed status button and the first command in its menu follow the
/// same published state. Keep that row in place while AppKit tracks the menu,
/// including when a check finishes with the pointer over another command.
@MainActor
final class UpdateMenuController: NSObject {
    let item: NSMenuItem?
    let badge = UpdateBadgeView()
    private let updater: Updater
    private let showAbout: () -> Void
    private var observation: AnyCancellable?

    var warning: String? {
        didSet { badge.show(version: updater.state.availableRelease?.version, warning: warning) }
    }

    init(updater: Updater, button: NSButton?, showAbout: @escaping () -> Void) {
        self.updater = updater
        self.showAbout = showAbout
        item = updater.isLocalFork ? nil : NSMenuItem()
        super.init()
        if let button { badge.attach(to: button) }
        item?.target = self
        item?.action = #selector(openUpdates)
        observation = updater.$state.sink { [weak self] state in self?.display(state) }
    }

    private func display(_ state: Updater.State) {
        let release = state.availableRelease
        badge.show(version: release?.version, warning: warning)
        guard let item else { return }
        let symbol: String
        if let release {
            item.title = release.menuTitle
            symbol = "arrow.down.circle.fill"
        } else {
            switch state {
            case .checking: item.title = "Checking for Updates…"
            case .installing: item.title = "Installing Update…"
            default: item.title = "Check for Updates…"
            }
            symbol = "arrow.triangle.2.circlepath"
        }
        let config = NSImage.SymbolConfiguration(pointSize: InterfaceFont.menu.pointSize, weight: .regular)
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(config)
    }

    /// The user can check on demand even with automatic checks off. Installation
    /// always requires a second, explicit action in About.
    @objc private func openUpdates() {
        showAbout()
        guard !updater.state.isBusy, updater.state.availableRelease == nil else { return }
        Task { await updater.check() }
    }
}

/// A separate accent dot leaves the menu-bar glyph as a native template image,
/// so AppKit still handles dark backgrounds, highlights and disabled suggestions.
final class UpdateBadgeView: NSView {
    func attach(to button: NSButton) {
        isHidden = true
        setAccessibilityElement(false)
        translatesAutoresizingMaskIntoConstraints = false
        button.addSubview(self)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 8),
            heightAnchor.constraint(equalToConstant: 8),
            trailingAnchor.constraint(equalTo: button.trailingAnchor, constant: -2),
            topAnchor.constraint(equalTo: button.topAnchor, constant: 2)
        ])
    }

    /// Keep both the visible cue and its spoken equivalent on the same button.
    func show(version: String?, warning: String?) {
        isHidden = version == nil
        let label = version.map { "TabType \($0) update available" }
        superview?.setAccessibilityLabel(label ?? "TabType")
        let lines = [label, warning].compactMap { $0 }
        superview?.toolTip = lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    override func draw(_ dirtyRect: NSRect) {
        // The menu bar can sit on wallpaper close to the system accent. Use
        // the menu foreground as a contrasting outline in both appearances.
        NSColor.labelColor.setFill()
        NSBezierPath(ovalIn: bounds).fill()
        NSColor.controlAccentColor.setFill()
        NSBezierPath(ovalIn: bounds.insetBy(dx: 1, dy: 1)).fill()
    }

    // Clicking the dot must behave exactly like clicking the status item.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
