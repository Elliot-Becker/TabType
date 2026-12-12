import AppKit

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
        NSColor.windowBackgroundColor.setFill()
        NSBezierPath(ovalIn: bounds).fill()
        NSColor.controlAccentColor.setFill()
        NSBezierPath(ovalIn: bounds.insetBy(dx: 1, dy: 1)).fill()
    }

    // Clicking the dot must behave exactly like clicking the status item.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
