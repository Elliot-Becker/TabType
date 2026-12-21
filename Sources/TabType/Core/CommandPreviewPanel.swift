import AppKit

/// A click-through strip near the caret for commands, emoji and word choices.
@MainActor
final class CommandPreviewPanel {
    private let panel: NSPanel
    private let background = TypingSurface.background(radius: 14)
    private let content = NSView()

    init() {
        panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: true)
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.setAccessibilityElement(false)

        let container = NSView()
        container.addSubview(background)
        container.addSubview(content)
        panel.contentView = container
    }

    func show(text: String, caretRect: CGRect?, shortcut: String? = nil) {
        guard !text.isEmpty else { hide(); return }
        var items: [NSView] = [label(text)]
        if let shortcut { items.append(TypingSurface.keycap(shortcut)) }
        render(items, spacing: 10, caretRect: caretRect)
    }

    func showAlternatives(_ words: [String], caretRect: CGRect?, avoiding bubble: CGRect? = nil) -> Bool {
        guard !words.isEmpty else { hide(); return false }
        var items: [NSView] = []
        for (index, word) in words.enumerated() {
            if word != AlternativesController.placeholder {
                items.append(TypingSurface.keycap(String(index + 1)))
            }
            let name = label(word)
            name.frame.size.width = min(name.frame.width, 120)
            items.append(name)
        }
        return render(items, spacing: 6, caretRect: caretRect, avoiding: bubble)
    }

    func showEmojiCandidates(_ candidates: [Emoji], selectedIndex: Int, caretRect: CGRect?) {
        guard !candidates.isEmpty else { hide(); return }
        let tone = SkinTone(rawValue: AppSettings.shared.emojiSkinTone) ?? .none
        var items: [NSView] = []
        for (index, emoji) in candidates.enumerated() {
            let tile = NSView(frame: NSRect(x: 0, y: 0, width: 32, height: 32))
            let glyph = label(EmojiMatcher.shared.applyTone(emoji, tone), font: .systemFont(ofSize: 20))
            glyph.frame.origin = CGPoint(x: (32 - glyph.frame.width) / 2, y: (32 - glyph.frame.height) / 2)
            tile.addSubview(glyph)
            if index == selectedIndex {
                tile.wantsLayer = true
                tile.layer?.cornerRadius = 9
                tile.layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.18).cgColor
                tile.layer?.borderColor = NSColor.controlAccentColor.cgColor
                tile.layer?.borderWidth = 1.5
            }
            items.append(tile)
        }
        if candidates.count > 1 {
            let arrows = label("↑ ↓", font: InterfaceFont.detail)
            arrows.textColor = .secondaryLabelColor
            items.append(arrows)
        }
        render(items, spacing: 4, caretRect: caretRect)
    }

    private func label(_ text: String, font: NSFont = InterfaceFont.menu) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.maximumNumberOfLines = 1
        field.lineBreakMode = .byTruncatingTail
        field.font = font
        field.sizeToFit()
        field.frame.size.width = min(field.frame.width, 480)
        return field
    }

    @discardableResult
    private func render(_ items: [NSView], spacing: CGFloat, caretRect: CGRect?,
                        avoiding bubble: CGRect? = nil) -> Bool {
        content.subviews.forEach { $0.removeFromSuperview() }
        let height = max(34, (items.map { $0.frame.height }.max() ?? 0) + 10)
        let inset: CGFloat = height > 36 ? 6 : 11
        var x = inset
        for item in items {
            item.frame.origin = CGPoint(x: x, y: ((height - item.frame.height) / 2).rounded())
            content.addSubview(item)
            x += item.frame.width + spacing
        }
        let size = CGSize(width: x - spacing + inset, height: height)
        let (anchor, visible) = NSScreen.typingArea(for: caretRect)
        let fallback = CGRect(x: visible.midX - size.width / 2, y: visible.minY + 140, width: 0, height: 0)
        let frame = FloatingPlacement.frame(size: size, near: anchor ?? fallback, in: visible)
        if let bubble, frame.intersects(bubble) || frame.width < size.width { hide(); return false }
        background.frame = CGRect(origin: .zero, size: frame.size)
        content.frame = background.frame
        panel.setFrame(frame, display: true)
        panel.orderFrontRegardless()
        return panel.isVisible
    }

    func hide() {
        panel.orderOut(nil)
        content.subviews.forEach { $0.removeFromSuperview() }
    }
}
