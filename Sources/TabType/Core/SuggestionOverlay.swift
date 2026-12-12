import AppKit

/// Draws the ghost run with its own text system: no cell insets, no line-fragment
/// padding, so x and baseline land exactly where they're computed. Line 1 starts at
/// `firstLineIndent`; wrapped lines at 0; the last visible line truncates.
final class GhostTextView: NSView {
    private let storage = NSTextStorage()
    private let layout = NSLayoutManager()
    private let container = NSTextContainer()
    private var fieldColor: NSColor?
    private var fieldBackground: NSColor?
    private var opacity = 0.45
    private var appearanceName: NSAppearance.Name?
    private(set) var appearanceRevision: UInt64 = 0
    var onAppearanceChange: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
    }

    required init?(coder: NSCoder) { fatalError("unused") }

    override var isFlipped: Bool { true }

    /// Lays out `text` in `width`; returns the used height and line 1's baseline
    /// (from the top).
    func configure(text: String, font: NSFont, color: NSColor?, background: NSColor? = nil,
                   opacity: Double = 1, width: CGFloat,
                   firstLineIndent: CGFloat, maxLines: Int) -> (height: CGFloat, firstBaseline: CGFloat) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byWordWrapping
        paragraph.firstLineHeadIndent = firstLineIndent
        paragraph.headIndent = 0
        storage.setAttributedString(NSAttributedString(string: text, attributes: [
            .font: font, .paragraphStyle: paragraph,
        ]))
        self.opacity = opacity
        updateColors(color: color, background: background)
        container.size = NSSize(width: width, height: .greatestFiniteMagnitude)
        container.maximumNumberOfLines = maxLines
        container.lineBreakMode = .byTruncatingTail
        let glyphs = layout.glyphRange(for: container)
        let used = layout.usedRect(for: container)
        var baseline = font.ascender
        if glyphs.length > 0 {
            let fragment = layout.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil)
            baseline = fragment.minY + layout.location(forGlyphAt: 0).y
        }
        needsDisplay = true
        return (ceil(used.maxY), baseline)
    }

    func updateColors(color: NSColor?, background: NSColor?) {
        appearanceName = effectiveAppearance.name
        fieldColor = color
        fieldBackground = background
        updateForeground()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        guard appearanceName != effectiveAppearance.name else { return }
        appearanceName = effectiveAppearance.name
        appearanceRevision &+= 1
        // AX and screenshot colors describe the field before the theme change.
        fieldColor = nil
        fieldBackground = nil
        updateForeground()
        onAppearanceChange?()
    }

    private func updateForeground() {
        guard storage.length > 0 else { return }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let color: NSColor
            if let fieldBackground {
                color = Self.readableInk(fieldColor ?? .textColor, over: fieldBackground, opacity: opacity)
            } else if let fieldColor {
                // A host can use its own theme. Preserve its reported ink when
                // the actual field background is unknown.
                color = fieldColor.withAlphaComponent(min(max(opacity, 0), 1))
            } else {
                color = Self.readableInk(.textColor, over: .textBackgroundColor, opacity: opacity)
            }
            storage.addAttribute(.foregroundColor, value: color, range: NSRange(location: 0, length: storage.length))
        }
        needsDisplay = true
    }

    /// Keep the requested dimming when it remains readable against the measured
    /// field background, or the native text background when no sample exists.
    private static func readableInk(_ preferred: NSColor, over background: NSColor, opacity: Double) -> NSColor {
        let bg = background.usingColorSpace(.sRGB) ?? NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
        let backdrop = [bg.redComponent, bg.greenComponent, bg.blueComponent]
        func luminance(_ rgb: [CGFloat]) -> CGFloat {
            let linear = rgb.map { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
            return 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2]
        }
        let bgLum = luminance(backdrop)
        let blackContrast = (bgLum + 0.05) / 0.05
        let whiteContrast = 1.05 / (bgLum + 0.05)
        let level: CGFloat = blackContrast > whiteContrast ? 0 : 1
        let fallback = NSColor(srgbRed: level, green: level, blue: level, alpha: 1)
        let maximum = max(blackContrast, whiteContrast)
        // Leave a little room for pixel rounding on typical light/dark fields.
        let target = min(4.65, maximum)
        func contrast(_ ink: NSColor, alpha: CGFloat) -> CGFloat {
            let fg = [ink.redComponent, ink.greenComponent, ink.blueComponent]
            let lum = luminance(zip(fg, backdrop).map { alpha * $0 + (1 - alpha) * $1 })
            return (max(lum, bgLum) + 0.05) / (min(lum, bgLum) + 0.05)
        }
        var ink = preferred.usingColorSpace(.sRGB) ?? fallback
        if contrast(ink, alpha: 1) < target { ink = fallback }
        var low = min(max(opacity, 0), 1)
        if contrast(ink, alpha: low) >= target { return ink.withAlphaComponent(low) }
        var high = 1.0
        for _ in 0..<12 {
            let alpha = (low + high) / 2
            if contrast(ink, alpha: alpha) >= target { high = alpha }
            else { low = alpha }
        }
        return ink.withAlphaComponent(high)
    }

    override func draw(_ dirtyRect: NSRect) {
        let glyphs = layout.glyphRange(for: container)
        layout.drawGlyphs(forGlyphRange: glyphs, at: .zero)
    }
}

/// A borderless, non-activating overlay window that shows the suggestion either as
/// dimmed inline "ghost text" at the caret (when precise caret bounds are known) or
/// as a floating pill anchored to the focused window (HUD fallback for Electron /
/// Catalyst apps that don't expose caret bounds). It never takes focus or intercepts
/// mouse events.
@MainActor
final class SuggestionOverlay {

    enum PresentationMode: Equatable { case inline, bubble, hud, hidden }

    /// Shared display decision, kept separate from window drawing for regressions.
    nonisolated static func presentationMode(hasCaret: Bool, noTextAhead: Bool,
                                             hasSelection: Bool, laggyCaret: Bool,
                                             style: SuggestionDisplayStyle = .automatic) -> PresentationMode {
        if hasSelection { return .hidden }
        guard hasCaret else { return .hud }
        if style == .separatePreview { return .bubble }
        // Inline preference relaxes the app-wide fallback, not the live proof
        // that the insertion point is clear. Settling and final geometry checks
        // in Engine still apply, including in apps with delayed AX updates.
        return noTextAhead && (style == .inlinePreferred || !laggyCaret) ? .inline : .bubble
    }

    private var panel: NSPanel?
    private let label = NSTextField(labelWithString: "")
    /// The inline ghost (the HUD and bubble use `label`).
    private let ghost = GhostTextView(frame: .zero)
    private let background = TypingSurface.background(radius: 14)
    private var shortcutLabel: NSTextField?
    /// Text mirror: a blinking caret between the typed tail and the suggestion.
    private let mirrorCaret = NSView()
    private var caretBlink: Timer?

    var appearanceRevision: UInt64 { ghost.appearanceRevision }
    var onAppearanceChange: (() -> Void)?

    init(panel providedPanel: NSPanel? = nil) {
        let panel = providedPanel ?? NSPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none   // appear instantly, no fade-in
        // Never part of anyone's AX tree (our own hit-tests included).
        panel.setAccessibilityElement(false)

        label.isBezeled = false
        label.isEditable = false
        label.drawsBackground = false
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1

        let container = NSView()
        container.addSubview(background)
        container.addSubview(label)
        container.addSubview(ghost)
        ghost.isHidden = true
        mirrorCaret.wantsLayer = true
        mirrorCaret.isHidden = true
        container.addSubview(mirrorCaret)
        panel.contentView = container
        self.panel = panel
        ghost.onAppearanceChange = { [weak self] in
            guard let self else { return }
            self.lastInline?.color = nil
            self.lastInline?.background = nil
            self.onAppearanceChange?()
        }
    }

    // MARK: Inline ghost text (native apps with caret bounds)

    /// Where a line of `font` text puts its baseline inside a caret line box
    /// (top-left global): the glyph box centred in the line box. Matches CSS
    /// half-leading in web views and is within a point for native text views.
    nonisolated static func defaultBaseline(caret: CGRect, font: NSFont) -> CGFloat {
        let glyphBox = font.ascender + abs(font.descender)
        return caret.minY + (caret.height - glyphBox) / 2 + font.ascender
    }

    /// Show `text` as ghost text continuing from the caret. `caretRect` is AX
    /// top-left global; `baseline` (same space) pins the text's baseline, else it's
    /// derived from the caret box. `color` is the field's text colour when known —
    /// `background` is the field background when sampled. Contrast takes
    /// precedence over dimming when the requested opacity would hide the text.
    ///
    /// With a sane `fieldRect` the ghost WRAPS like real text: line 1 from the
    /// caret, wrapped lines from `leftX` (the paragraph's left edge), never below
    /// the field. Returns false when there's no room for a couple of characters —
    /// the caller falls back to the HUD pill.
    @discardableResult
    func showInline(text: String, at caretRect: CGRect, font: NSFont, opacity: Double,
                    color: NSColor? = nil, background fieldBackground: NSColor? = nil,
                    maxRightX: CGFloat? = nil,
                    fieldRect: CGRect? = nil, leftX: CGFloat? = nil,
                    baseline: CGFloat? = nil) -> Bool {
        guard let panel, !text.isEmpty else { hide(); return true }
        lastInline = InlinePlacement(caretRect: caretRect, font: font, opacity: opacity, color: color,
                                     background: fieldBackground,
                                     maxRightX: maxRightX, fieldRect: fieldRect, leftX: leftX,
                                     baseline: baseline)
        shortcutLabel?.removeFromSuperview()
        shortcutLabel = nil
        background.isHidden = true
        label.isHidden = true
        caretBlink?.invalidate()
        mirrorCaret.isHidden = true

        let baselineY = baseline ?? Self.defaultBaseline(caret: caretRect, font: font)
        let caretX = caretRect.maxX + 1   // tight against the typed word, like real text

        var text = text
        let originX: CGFloat
        let width: CGFloat
        var indent: CGFloat
        let maxLines: Int
        var lineOffset: CGFloat = 0
        if let field = fieldRect, Self.isSaneFieldRect(field, caretRect: caretRect) {
            // Wrap like the field's own text (Cotypist's layout): line 1 continues
            // from the caret, later lines start at the paragraph's left edge, across
            // the field's full width, down to ~100pt below the caret line.
            let left = min(leftX ?? field.minX + 4, caretX)
            let rightInset = max(4, left - field.minX)
            var right = field.maxX - rightInset
            if let maxRightX { right = min(right, maxRightX) }
            width = right - left
            guard width >= 30 else { hide(); return false }
            indent = caretX - left
            let lineHeight = NSLayoutManager().defaultLineHeight(for: font)
            maxLines = max(1, Int((caretRect.height + 100) / lineHeight))
            // The first word doesn't fit after the caret: real text would break
            // there, so the ghost starts on the next line.
            let firstWord = text.drop(while: { $0 == " " }).prefix(while: { $0 != " " })
            let firstWidth = (String(text.prefix(while: { $0 == " " }) + firstWord) as NSString)
                .size(withAttributes: [.font: font]).width
            if indent + firstWidth > width {
                indent = 0
                lineOffset = lineHeight
                text = String(text.drop(while: { $0 == " " }))
            }
            originX = left
        } else {
            let natural = ceil((text as NSString).size(withAttributes: [.font: font]).width) + 2
            let available = (maxRightX ?? .greatestFiniteMagnitude) - caretX
            guard available >= 30 else { hide(); return false }
            width = min(natural, available)
            indent = 0
            maxLines = 1
            originX = caretX
        }

        let laid = ghost.configure(text: text, font: font, color: color, background: fieldBackground,
                                   opacity: opacity, width: width,
                                   firstLineIndent: indent, maxLines: maxLines)
        ghost.frame = CGRect(x: 0, y: 0, width: width, height: laid.height)
        ghost.isHidden = false
        let top = baselineY + lineOffset - laid.firstBaseline
        let flippedY = NSScreen.primaryHeight - (top + laid.height)
        panel.setFrame(CGRect(x: originX, y: flippedY, width: width, height: laid.height),
                       display: true)
        panel.orderFrontRegardless()
        return true
    }

    /// Everything the last inline ghost was placed with.
    private struct InlinePlacement {
        var caretRect: CGRect
        var font: NSFont
        var opacity: Double
        var color: NSColor?
        var background: NSColor?
        var maxRightX: CGFloat?
        var fieldRect: CGRect?
        var leftX: CGFloat?
        var baseline: CGFloat?
    }
    private var lastInline: InlinePlacement?

    func updateInlineColors(color: NSColor?, background: NSColor?, revision: UInt64) {
        guard appearanceRevision == revision, isVisible, !ghost.isHidden, lastInline != nil else { return }
        lastInline?.color = color
        lastInline?.background = background
        ghost.updateColors(color: color, background: background)
    }

    /// The user typed (or we inserted) `typed`, the head of the ghost: show
    /// `remainder` where real text now ends — the caret moved by `typed`'s width in
    /// the ghost's own font, which is the field's. Instant; no AX round trip.
    /// False when there's no inline ghost to move or it would leave its line.
    @discardableResult
    func advance(typed: String, remainder: String) -> Bool {
        guard isVisible, ghost.isHidden == false, var placed = lastInline, !remainder.isEmpty,
              !typed.contains("\n") else { return false }
        let width = (typed as NSString).size(withAttributes: [.font: placed.font]).width
        placed.caretRect = placed.caretRect.offsetBy(dx: width, dy: 0)
        if let right = placed.maxRightX ?? placed.fieldRect?.maxX, placed.caretRect.maxX + 30 > right {
            return false   // the typed text wrapped — let the settled caret decide
        }
        return showInline(text: remainder, at: placed.caretRect, font: placed.font, opacity: placed.opacity,
                          color: placed.color, background: placed.background,
                          maxRightX: placed.maxRightX, fieldRect: placed.fieldRect,
                          leftX: placed.leftX, baseline: placed.baseline)
    }

    /// A field rect is usable for wrapping only when it plausibly IS the input box
    /// (Electron sometimes reports degenerate or content-sized frames).
    private static func isSaneFieldRect(_ field: CGRect, caretRect: CGRect) -> Bool {
        guard field.width.isFinite, field.height.isFinite,
              field.width >= 60, field.width <= 2400,
              field.height >= 10, field.height <= 2000 else { return false }
        // The caret must sit inside (or very near) the field.
        return field.insetBy(dx: -8, dy: -8).contains(CGPoint(x: caretRect.midX, y: caretRect.midY))
    }

    // MARK: Floating suggestions and notices

    /// Only offer a key for actionable suggestions. Shortcut conflicts and
    /// Google Docs setup hints also use this panel.
    func showHUD(text: String, windowRect: CGRect?, shortcut: String? = nil) {
        guard let panel, !text.isEmpty else { hide(); return }
        prepareFloatingText(text)
        let (anchor, visible) = NSScreen.typingArea(for: windowRect)
        let key = shortcut.map { TypingSurface.keycap($0) }
        let extra: CGFloat = key.map { $0.frame.width + 12 } ?? 0
        let pad: CGFloat = 14
        let maxWidth = min(680, visible.width) - 2 * pad - extra
        let textWidth = min(ceil(label.intrinsicContentSize.width), maxWidth)
        let width = textWidth + extra + 2 * pad
        let height = max(36, ceil(label.intrinsicContentSize.height) + 16)
        label.frame = CGRect(x: pad, y: (height - label.intrinsicContentSize.height) / 2,
                             width: textWidth, height: label.intrinsicContentSize.height)
        if let key {
            key.frame.origin = CGPoint(x: pad + textWidth + 12, y: (height - key.frame.height) / 2)
            panel.contentView?.addSubview(key)
            shortcutLabel = key
        }

        let proposed = CGRect(x: (anchor?.midX ?? visible.midX) - width / 2,
                              y: anchor.map { $0.minY + 12 } ?? (visible.minY + 120),
                              width: width, height: height)
        showFloating(in: FloatingPlacement.clamped(proposed, in: visible))
    }

    /// Keep mid-line suggestions clear of the text after the caret.
    func showBubble(text: String, above caretRect: CGRect) {
        guard !text.isEmpty else { hide(); return }
        prepareFloatingText(text)
        let (anchor, visible) = NSScreen.typingArea(for: caretRect)
        guard let anchor else { hide(); return }
        let width = min(420, ceil(label.intrinsicContentSize.width), visible.width - 24)
        let height = ceil(label.intrinsicContentSize.height)
        label.frame = CGRect(x: 12, y: 7, width: width, height: height)
        let size = CGSize(width: width + 24, height: height + 14)
        showFloating(in: FloatingPlacement.frame(size: size, near: anchor, in: visible, preferAbove: true))
    }

    private func prepareFloatingText(_ text: String) {
        lastInline = nil
        background.isHidden = false
        label.isHidden = false
        ghost.isHidden = true
        caretBlink?.invalidate()
        mirrorCaret.isHidden = true
        shortcutLabel?.removeFromSuperview()
        shortcutLabel = nil
        label.preferredMaxLayoutWidth = 0
        label.maximumNumberOfLines = 1
        label.attributedStringValue = NSAttributedString(string: text, attributes: [
            .font: InterfaceFont.menu, .foregroundColor: NSColor.labelColor,
        ])
    }

    private func showFloating(in frame: CGRect) {
        background.frame = CGRect(origin: .zero, size: frame.size)
        panel?.setFrame(frame, display: true)
        panel?.orderFrontRegardless()
    }

    // MARK: Text mirror (per-app opt-in)

    /// Cotypist's text mirror, for apps where inline ghost text can't be placed:
    /// a floating copy of the end of the line being typed, a blinking caret, then
    /// the suggestion — just below the input field (above it near the screen's
    /// bottom). `fieldRect` is AX top-left global.
    func showMirror(typedTail: String, suggestion: String, fieldRect: CGRect, opacity: Double) {
        guard !suggestion.isEmpty else { hide(); return }
        let (anchor, visible) = NSScreen.typingArea(for: fieldRect)
        guard let anchor else { hide(); return }
        prepareFloatingText("")

        let font = NSFont.menuFont(ofSize: InterfaceFont.menu.pointSize + 1)
        let tail = String(typedTail.suffix(48))
        let attributed = NSMutableAttributedString(string: tail, attributes: [
            .font: font, .foregroundColor: NSColor.labelColor])
        attributed.append(NSAttributedString(string: suggestion, attributes: [
            .font: font, .foregroundColor: NSColor.labelColor.withAlphaComponent(max(opacity, 0.35))]))
        label.attributedStringValue = attributed
        label.maximumNumberOfLines = 2
        label.lineBreakMode = .byTruncatingTail

        let hPad: CGFloat = 12, vPad: CGFloat = 8
        let width = min(max(fieldRect.width, 240), 640, visible.width)
        label.preferredMaxLayoutWidth = width - hPad * 2
        let textHeight = ceil(label.sizeThatFits(NSSize(width: width - hPad * 2, height: 200)).height)
        let height = textHeight + vPad * 2
        label.frame = CGRect(x: hPad, y: vPad, width: width - hPad * 2, height: textHeight)

        // Caret right after the typed tail (single-line case; on wrap, at the end
        // of the tail's own width modulo the line).
        let tailWidth = ceil((tail as NSString).size(withAttributes: [.font: font]).width)
        let lineWidth = width - hPad * 2
        let caretX = hPad + tailWidth.truncatingRemainder(dividingBy: max(lineWidth, 1))
        let line = font.ascender + abs(font.descender) + font.leading
        let caretLine = floor(tailWidth / max(lineWidth, 1))
        mirrorCaret.frame = CGRect(x: caretX, y: height - vPad - line * (caretLine + 1) + 1, width: 1.5, height: line - 2)
        mirrorCaret.layer?.backgroundColor = NSColor.controlAccentColor.cgColor
        mirrorCaret.isHidden = false
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            caretBlink = Timer.scheduledTimer(withTimeInterval: 0.53, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.mirrorCaret.isHidden.toggle() }
            }
        }
        showFloating(in: FloatingPlacement.frame(size: CGSize(width: width, height: height),
                                                 near: anchor, in: visible))
    }

    func hide() {
        caretBlink?.invalidate()
        caretBlink = nil
        mirrorCaret.isHidden = true
        lastInline = nil
        panel?.orderOut(nil)
        shortcutLabel?.removeFromSuperview()
        shortcutLabel = nil
        label.stringValue = ""
    }

    var isVisible: Bool { panel?.isVisible ?? false }
}
