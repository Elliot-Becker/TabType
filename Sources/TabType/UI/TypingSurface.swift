import AppKit

/// Native material for floating suggestions only. The inline glyphs are always
/// drawn directly over the field, with no glass, shadow or animation.
@MainActor
enum TypingSurface {
    static func background(radius: CGFloat) -> NSView {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.cornerRadius = radius
            return glass
        }
        #endif
        let effect = NSVisualEffectView()
        effect.material = .popover
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = radius
        effect.layer?.cornerCurve = .continuous
        effect.layer?.masksToBounds = true
        return effect
    }

    /// A small keyboard hint, sized to fit remapped shortcuts as well as Tab.
    static func keycap(_ text: String) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.alignment = .center
        field.font = InterfaceFont.detail
        // A semantic AppKit background follows changes of appearance while
        // visible, including hosts with a different theme from the system.
        field.drawsBackground = true
        field.backgroundColor = .quaternaryLabelColor
        field.wantsLayer = true
        field.layer?.cornerRadius = 4
        field.layer?.cornerCurve = .continuous
        field.layer?.masksToBounds = true
        field.sizeToFit()
        field.frame.size.width = max(18, field.frame.width + 8)
        return field
    }
}
