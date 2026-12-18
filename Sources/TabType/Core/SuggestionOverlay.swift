import AppKit

/// Draws the ghost run with its own text system: no cell insets, no line-fragment
/// padding, so x and baseline land exactly where they're computed. Line 1 starts at
/// `firstLineIndent`; wrapped lines at 0. Use an unlimited layout (maxLines = 0)
/// when deciding whether the entire suggestion fits in the host field.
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
                   firstLineIndent: CGFloat, maxLines: Int) -> (height: CGFloat, firstBaseline: CGFloat, singleLine: Bool) {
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
        container.lineBreakMode = maxLines == 0 ? .byWordWrapping : .byTruncatingTail
        let glyphs = layout.glyphRange(for: container)
        let used = layout.usedRect(for: container)
        var baseline = font.ascender
        var firstLine = NSRange()
        if glyphs.length > 0 {
            let fragment = layout.lineFragmentRect(forGlyphAt: 0, effectiveRange: &firstLine)
            baseline = fragment.minY + layout.location(forGlyphAt: 0).y
        }
        needsDisplay = true
        return (ceil(used.maxY), baseline, firstLine == glyphs)
    }

    func clear() {
        guard storage.length > 0 else { return }
        storage.setAttributedString(NSAttributedString(string: ""))
        fieldColor = nil
        fieldBackground = nil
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
    private let label = NSTextField(wrappingLabelWithString: "")
    /// The inline ghost (the HUD and bubble use `label`).
    private let ghost = GhostTextView(frame: .zero)
    private let background = TypingSurface.background(radius: 14)
    private var shortcutLabel: NSTextField?
    private let noticeIcon = NSImageView()
    /// Text mirror: a blinking caret between the typed tail and the suggestion.
    private let mirrorTail = NSTextField(labelWithString: "")
    private let mirrorCaret = NSView()
    private var caretBlink: Timer?

    var appearanceRevision: UInt64 { ghost.appearanceRevision }
    var onAppearanceChange: (() -> Void)?
    var onSuggestionVisibilityChange: (() -> Void)?
    private var displayedSuggestion: String?

    /// A pending result, an informational notice and a panel hidden during
    /// scrolling must never cause Tab to insert text the user cannot see.
    var isShowingSuggestion: Bool { isVisible && displayedSuggestion != nil }

    func isShowing(_ suggestion: String) -> Bool {
        isShowingSuggestion && displayedSuggestion == suggestion
    }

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
        label.lineBreakMode = .byWordWrapping
        label.maximumNumberOfLines = 0
        mirrorTail.lineBreakMode = .byTruncatingHead
        mirrorTail.alignment = .right
        mirrorTail.maximumNumberOfLines = 1
        mirrorTail.isHidden = true
        noticeIcon.image = NSImage(systemSymbolName: "info.circle", accessibilityDescription: nil)
        noticeIcon.contentTintColor = .secondaryLabelColor
        noticeIcon.isHidden = true

        let container = NSView()
        container.addSubview(background)
        container.addSubview(label)
        container.addSubview(noticeIcon)
        container.addSubview(mirrorTail)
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
    /// A completion must fit in its entirety. The caller uses a separate
    /// preview when wrapping would paint outside the input or hide words
    /// that an Accept All shortcut would still insert.
    @discardableResult
    func showInline(text: String, at caretRect: CGRect, font: NSFont, opacity: Double,
                    color: NSColor? = nil, background fieldBackground: NSColor? = nil,
                    maxRightX: CGFloat? = nil,
                    fieldRect: CGRect? = nil, leftX: CGFloat? = nil,
                    baseline: CGFloat? = nil, shortcut: String? = nil) -> Bool {
        guard let panel, text.contains(where: { !$0.isWhitespace }),
              !text.contains(where: \.isNewline), caretRect.height > 0 else { hide(); return false }
        let (_, visible) = NSScreen.typingArea(for: caretRect)
        let primaryHeight = NSScreen.primaryHeight
        let caretX = caretRect.maxX + 1
        let baselineY = baseline ?? Self.defaultBaseline(caret: caretRect, font: font)
        guard caretX.isFinite, baselineY.isFinite, caretX >= visible.minX, caretX < visible.maxX
        else { hide(); return false }

        let field = fieldRect.flatMap { Self.isSaneFieldRect($0, caretRect: caretRect) ? $0 : nil }
        var right = min(maxRightX ?? visible.maxX, visible.maxX)
        if let field { right = min(right, field.maxX - 4) }
        let natural = ceil((text as NSString).size(withAttributes: [.font: font]).width) + 2
        var originX = caretX
        var width = natural
        var indent: CGFloat = 0
        var lineOffset: CGFloat = 0
        var run = text
        if caretX + natural > right {
            // Engine only supplies a field for wrapping at a confirmed end.
            guard let field else { hide(); return false }
            let left = min(max(leftX ?? field.minX + 4, field.minX), caretX)
            right = min(right, field.maxX - max(4, left - field.minX))
            guard left >= visible.minX, right - left >= 30 else { hide(); return false }
            originX = left
            width = right - left
            indent = caretX - left
            let word = text.drop(while: { $0 == " " }).prefix(while: { $0 != " " })
            let firstWidth = (String(text.prefix(while: { $0 == " " }) + word) as NSString)
                .size(withAttributes: [.font: font]).width
            if indent + firstWidth > width {
                // A suffix detached from the partial word would be misleading.
                guard text.first == " " else { hide(); return false }
                lineOffset = NSLayoutManager().defaultLineHeight(for: font)
                indent = 0
                run = String(text.drop(while: { $0 == " " }))
            }
        }

        let laid = ghost.configure(text: run, font: font, color: color, background: fieldBackground,
                                   opacity: opacity, width: width, firstLineIndent: indent, maxLines: 0)
        let top = baselineY + lineOffset - laid.firstBaseline
        let frame = CGRect(x: originX, y: primaryHeight - (top + laid.height), width: width, height: laid.height)
        guard laid.height > 0, visible.contains(frame),
              field != nil || laid.singleLine,
              top >= (field?.minY ?? top) - 1,
              top + laid.height <= min(field?.maxY ?? .greatestFiniteMagnitude, caretRect.maxY + 100) + 1
        else { hide(); return false }

        lastInline = InlinePlacement(caretRect: caretRect, font: font, opacity: opacity, color: color,
                                     background: fieldBackground, maxRightX: maxRightX, fieldRect: field,
                                     leftX: leftX, baseline: baseline, shortcut: shortcut)
        resetPreview()
        background.isHidden = true
        label.isHidden = true
        ghost.frame = CGRect(origin: .zero, size: frame.size)
        ghost.isHidden = false
        panel.hasShadow = false
        panel.setFrame(frame, display: true)
        panel.orderFrontRegardless()
        displayedSuggestion = text
        onSuggestionVisibilityChange?()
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
        var shortcut: String?
    }
    private var lastInline: InlinePlacement?

    func updateInlineColors(color: NSColor?, background: NSColor?, revision: UInt64) {
        guard appearanceRevision == revision, isVisible, !ghost.isHidden, lastInline != nil else { return }
        lastInline?.color = color
        lastInline?.background = background
        ghost.updateColors(color: color, background: background)
    }

    /// Show the exact remainder immediately. A floating preview keeps its
    /// anchor until AX catches up, so accepting words in sequence doesn't
    /// blank the preview between keystrokes.
    @discardableResult
    func advance(typed: String, remainder: String) -> Bool {
        guard isShowingSuggestion, remainder.contains(where: { !$0.isWhitespace }),
              !typed.contains(where: \.isNewline) else { return false }
        if let preview = lastPreview {
            showPreview(text: remainder, at: preview, shortcut: shortcutLabel?.stringValue,
                        typedTail: mirrorTail.stringValue + typed)
            return isShowing(remainder)
        }
        guard var placed = lastInline else { return false }
        let width = (typed as NSString).size(withAttributes: [.font: placed.font]).width
        placed.caretRect = placed.caretRect.offsetBy(dx: width, dy: 0)
        if let right = placed.maxRightX ?? placed.fieldRect?.maxX, placed.caretRect.maxX > right {
            return false   // the typed text wrapped — let the settled caret decide
        }
        if !showInline(text: remainder, at: placed.caretRect, font: placed.font, opacity: placed.opacity,
                       color: placed.color, background: placed.background,
                       maxRightX: placed.maxRightX, fieldRect: placed.fieldRect,
                       leftX: placed.leftX, baseline: placed.baseline, shortcut: placed.shortcut) {
            showBubble(text: remainder, above: placed.caretRect, shortcut: placed.shortcut)
        }
        return isShowing(remainder)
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

    private enum Preview {
        case caret(CGRect)
        case mirror(CGRect, opacity: Double)
        case window(CGRect?)
        case notice(CGRect?)
    }
    private var lastPreview: Preview?

    func showNotice(text: String, windowRect: CGRect?) {
        showPreview(text: text, at: .notice(windowRect), shortcut: nil)
    }

    func showHUD(text: String, windowRect: CGRect?, shortcut: String? = nil) {
        showPreview(text: text, at: .window(windowRect), shortcut: shortcut)
    }

    func showBubble(text: String, above caretRect: CGRect, shortcut: String? = nil) {
        showPreview(text: text, at: .caret(caretRect), shortcut: shortcut)
    }

    func showMirror(typedTail: String, suggestion: String, fieldRect: CGRect, opacity: Double,
                    shortcut: String? = nil) {
        showPreview(text: suggestion, at: .mirror(fieldRect, opacity: opacity),
                    shortcut: shortcut, typedTail: typedTail)
    }

    /// Only the user's already-typed mirror context may be shortened. Always
    /// reserve room for the effective shortcut and wrap the *entire* insertion.
    private func showPreview(text: String, at preview: Preview, shortcut: String?, typedTail: String = "") {
        guard let panel, text.contains(where: { !$0.isWhitespace }) else { hide(); return }
        resetPreview()
        let rect: CGRect?
        var maxWidth: CGFloat = 680
        var opacity: CGFloat = 1
        var font = InterfaceFont.menu
        switch preview {
        case .caret(let caret):
            rect = caret
            maxWidth = 480
        case .window(let window):
            rect = window
        case .notice(let window):
            rect = window
            noticeIcon.isHidden = false
        case .mirror(let field, let dimming):
            rect = field
            maxWidth = min(max(field.width, 320), 640)
            font = NSFont.menuFont(ofSize: font.pointSize + 1)
            if !NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast {
                opacity = min(max(dimming, 0.65), 1)
            }
            mirrorTail.font = font
            mirrorTail.stringValue = String(typedTail.suffix(48))
            mirrorTail.isHidden = false
        }
        let (anchor, visible) = NSScreen.typingArea(for: rect)
        let key = shortcut.map { TypingSurface.keycap($0) }
        let padding: CGFloat = 12
        let keySpace = key.map { $0.frame.width + 10 } ?? 0
        let iconSpace: CGFloat = noticeIcon.isHidden ? 0 : 24
        let available = min(visible.width, maxWidth) - 2 * padding - keySpace - iconSpace
        guard available >= 40 else { hide(); return }

        label.font = font
        // Resolving a color with alpha here can freeze the app's appearance
        // even when the floating panel is in the opposite appearance. Let
        // AppKit resolve the ink in the panel and dim the result as a view.
        label.textColor = .labelColor
        label.alphaValue = opacity
        label.stringValue = text
        let natural = ceil((text as NSString).size(withAttributes: [.font: font]).width) + 5
        let isMirror = !mirrorTail.isHidden
        // A truncating cell needs a little more room than its intrinsic width
        // to avoid putting an ellipsis on a short, fully visible line.
        let tailWidth = isMirror ? min(ceil(mirrorTail.intrinsicContentSize.width) + 6, floor(available * 0.4)) : 0
        let tailSpace = isMirror ? tailWidth + 4 : 0
        let textWidth = min(natural, available - tailSpace)
        label.preferredMaxLayoutWidth = textWidth
        let textHeight = ceil(label.sizeThatFits(NSSize(width: textWidth, height: .greatestFiniteMagnitude)).height)
        let width = 2 * padding + iconSpace + tailSpace + textWidth + keySpace
        let height = max(34, max(textHeight, key?.frame.height ?? 0) + 14)
        guard textHeight > 0, height <= visible.height else { hide(); return }
        let size = CGSize(width: width, height: height)
        let frame: CGRect
        switch preview {
        case .caret:
            guard let anchor, let result = FloatingPlacement.caretFrame(size: size, near: anchor, in: visible)
            else { hide(); return }
            frame = result
        case .mirror:
            guard let anchor, anchor.intersects(visible) else { hide(); return }
            frame = FloatingPlacement.frame(size: size, near: anchor, in: visible)
        case .window, .notice:
            if let anchor, !anchor.intersects(visible) { hide(); return }
            let proposed = CGRect(x: (anchor?.midX ?? visible.midX) - width / 2,
                                  y: anchor.map { $0.minY + 12 } ?? (visible.minY + 120),
                                  width: width, height: height)
            frame = FloatingPlacement.clamped(proposed, in: visible)
        }

        label.frame = CGRect(x: padding + iconSpace + tailSpace, y: (height - textHeight) / 2,
                             width: textWidth, height: textHeight)
        if let key {
            key.frame.origin = CGPoint(x: width - padding - key.frame.width, y: (height - key.frame.height) / 2)
            panel.contentView?.addSubview(key)
            shortcutLabel = key
        }
        if !noticeIcon.isHidden {
            noticeIcon.frame = CGRect(x: padding, y: (height - 16) / 2, width: 16, height: 16)
        }
        if isMirror {
            // Keep the caret on the first line even with a wide emoji tail.
            // Width modulo a line is not a valid UTF-16 insertion position.
            let line = ceil(mirrorTail.intrinsicContentSize.height)
            let y = label.frame.maxY - line
            mirrorTail.frame = CGRect(x: padding, y: y, width: tailWidth, height: line)
            mirrorCaret.frame = CGRect(x: padding + tailWidth + 1, y: y + 1, width: 1.5, height: line - 2)
            mirrorCaret.layer?.backgroundColor = NSColor.controlAccentColor.cgColor
            mirrorCaret.isHidden = false
            if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                caretBlink = Timer.scheduledTimer(withTimeInterval: 0.53, repeats: true) { [weak self] timer in
                    guard let self else { timer.invalidate(); return }
                    MainActor.assumeIsolated { self.mirrorCaret.isHidden.toggle() }
                }
            }
        }

        lastInline = nil
        ghost.isHidden = true
        ghost.clear()
        background.isHidden = false
        background.frame = CGRect(origin: .zero, size: frame.size)
        label.isHidden = false
        panel.hasShadow = true
        panel.setFrame(frame, display: true)
        panel.orderFrontRegardless()
        lastPreview = preview
        displayedSuggestion = noticeIcon.isHidden ? text : nil
        onSuggestionVisibilityChange?()
    }

    private func resetPreview() {
        lastPreview = nil
        caretBlink?.invalidate()
        caretBlink = nil
        mirrorCaret.isHidden = true
        mirrorTail.isHidden = true
        mirrorTail.stringValue = ""
        noticeIcon.isHidden = true
        shortcutLabel?.removeFromSuperview()
        shortcutLabel = nil
        label.stringValue = ""
    }

    func hide() {
        panel?.orderOut(nil)
        resetPreview()
        lastInline = nil
        ghost.clear()
        if displayedSuggestion != nil {
            displayedSuggestion = nil
            onSuggestionVisibilityChange?()
        }
    }

    var isVisible: Bool { panel?.isVisible ?? false }
}
