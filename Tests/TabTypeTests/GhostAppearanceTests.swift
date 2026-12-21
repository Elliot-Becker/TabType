import AppKit
import ApplicationServices
import XCTest
@testable import TabType
@testable import TabTypeKit

@MainActor
final class GhostAppearanceTests: XCTestCase {
    func testVisibleGlyphsRecoverFromLightToDarkAppearanceChange() throws {
        let (window, ghost) = fixture()
        window.appearance = NSAppearance(named: .aqua)
        let light = try sampledAppearance(background: 255, foreground: 0)
        paint(ghost, sample: light)
        try assertContrast(ghost, over: 1, named: "initial light sample")
        let lightRevision = ghost.appearanceRevision

        window.appearance = NSAppearance(named: .darkAqua)
        XCTAssertNotEqual(ghost.appearanceRevision, lightRevision)
        try assertContrast(ghost, over: 0.10, named: "visible suggestion after light to dark")
        let dark = try sampledAppearance(background: 26, foreground: 255)
        paint(ghost, sample: dark, text: " another fictional draft")
        try assertContrast(ghost, over: 26.0 / 255, named: "next dark suggestion with sample")
        let darkRevision = ghost.appearanceRevision

        window.appearance = NSAppearance(named: .aqua)
        XCTAssertNotEqual(ghost.appearanceRevision, darkRevision)
        try assertContrast(ghost, over: 1, named: "visible suggestion after dark to light")
        paint(ghost, sample: light, text: " a new fictional draft")
        try assertContrast(ghost, over: 1, named: "next light suggestion with sample")
    }

    func testNativeFallbackInBothThemesWithSamplingDisabledOrUnavailable() throws {
        let (window, ghost) = fixture()
        let failed = GhostAppearanceProbe.analyze(try strip(background: 26, foreground: 26))
        XCTAssertNil(failed)
        window.appearance = NSAppearance(named: .darkAqua)
        paint(ghost)
        try assertContrast(ghost, over: 0.10, named: "initial dark without sampling")
        paint(ghost, sample: failed)
        try assertContrast(ghost, over: 0.10, named: "dark with failed sample")
        window.appearance = NSAppearance(named: .aqua)
        try assertContrast(ghost, over: 1, named: "visible fallback after dark to light")
        paint(ghost, sample: failed)
        try assertContrast(ghost, over: 1, named: "next light with failed sample")
    }

    func testSampledFieldCanBeDarkInLightSystemAppearance() throws {
        let (window, ghost) = fixture()
        window.appearance = NSAppearance(named: .aqua)
        let dark = try sampledAppearance(background: 26, foreground: 255)
        paint(ghost, sample: dark)
        try assertContrast(ghost, over: 26.0 / 255, named: "dark field in light appearance")
    }

    func testOverlayKeepsAXForegroundForOppositeThemesWithoutBackgroundSample() throws {
        _ = NSApplication.shared
        let panel = OffscreenPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                   backing: .buffered, defer: true)
        let overlay = SuggestionOverlay(panel: panel)
        defer { overlay.hide() }
        let ghost = try XCTUnwrap(panel.contentView?.subviews.compactMap { $0 as? GhostTextView }.first)
        let caret = CGRect(x: 120, y: 120, width: 1, height: 25)
        let unavailable = GhostAppearanceProbe.analyze(try strip(background: 26, foreground: 26))
        XCTAssertNil(unavailable)

        for (theme, foreground, background, name) in [
            (NSAppearance.Name.aqua, NSColor.white, CGFloat(0.10), "AX white in a dark field under Aqua"),
            (.darkAqua, .black, 1, "AX black in a light field under Dark Aqua"),
        ] {
            panel.appearance = NSAppearance(named: theme)
            XCTAssertTrue(overlay.showInline(text: " plan the fictional draft", at: caret, font: .systemFont(ofSize: 22),
                                             opacity: 0.75, color: foreground, background: unavailable?.backgroundColor))
            try assertContrast(ghost, over: background, named: name)
        }
    }

    func testOverlayRejectsOldSampleAndKeepsRemainderReadable() throws {
        _ = NSApplication.shared
        let panel = OffscreenPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                   backing: .buffered, defer: true)
        let overlay = SuggestionOverlay(panel: panel)
        defer { overlay.hide() }
        let caret = CGRect(x: 120, y: 120, width: 1, height: 25)
        panel.appearance = NSAppearance(named: .aqua)
        XCTAssertTrue(overlay.showInline(text: " plan the fictional draft", at: caret, font: .systemFont(ofSize: 22),
                                         opacity: 0.45, color: .black, background: .white))
        let ghost = try XCTUnwrap(panel.contentView?.subviews.compactMap { $0 as? GhostTextView }.first)
        let lightRevision = overlay.appearanceRevision
        panel.appearance = NSAppearance(named: .darkAqua)
        overlay.updateInlineColors(color: .black, background: .white, revision: lightRevision)
        try assertContrast(ghost, over: 0.10, named: "inline overlay after late light sample")
        XCTAssertTrue(overlay.advance(typed: " plan", remainder: " the fictional draft"))
        try assertContrast(ghost, over: 0.10, named: "inline remainder after appearance change")

        overlay.showBubble(text: " the separate preview", above: caret)
        XCTAssertTrue(ghost.isHidden)
        let label = try XCTUnwrap(panel.contentView?.subviews.compactMap { $0 as? NSTextField }.first)
        XCTAssertFalse(label.isHidden)
        try assertContrast(label, over: 0.10, named: "dark separate preview label")
        panel.appearance = NSAppearance(named: .aqua)
        try assertContrast(label, over: 1, named: "visible separate preview after dark to light")
    }

    func testOnlyCompleteSuggestionsFitInline() {
        let (overlay, panel) = overlayFixture()
        defer { overlay.hide() }
        let caret = CGRect(x: 285, y: 142, width: 1, height: 20)
        let field = CGRect(x: 100, y: 140, width: 200, height: 24)
        let tall = CGRect(x: 100, y: 140, width: 200, height: 130)
        let font = NSFont.systemFont(ofSize: 14)
        let phrase = " tomorrow afternoon"
        XCTAssertFalse(overlay.showInline(text: phrase, at: caret, font: font, opacity: 0.5, fieldRect: field))
        XCTAssertFalse(overlay.showInline(text: phrase, at: caret, font: font, opacity: 0.5, maxRightX: 340))
        XCTAssertFalse(overlay.showInline(text: "orrow", at: caret, font: font, opacity: 0.5, fieldRect: tall))
        XCTAssertFalse(overlay.isShowingSuggestion)
        XCTAssertTrue(overlay.showInline(text: phrase, at: caret, font: font, opacity: 0.5, fieldRect: tall))
        XCTAssertTrue(overlay.isShowing(phrase))
        XCTAssertLessThanOrEqual(NSScreen.primaryHeight - panel.frame.minY, tall.maxY)
        XCTAssertFalse(overlay.showInline(text: String(repeating: phrase, count: 14), at: caret,
                                          font: font, opacity: 0.5, fieldRect: tall))
        XCTAssertFalse(overlay.isShowingSuggestion)
    }

    func testLookaheadThatOutgrowsItsLineNeverSwitchesToABubble() {
        let (overlay, panel) = overlayFixture()
        defer { overlay.hide() }
        let caret = CGRect(x: 120, y: 120, width: 1, height: 20)
        let key = KeyBinding.controlOptionSpace.hint
        XCTAssertTrue(overlay.showInline(text: " plan", at: caret, font: .systemFont(ofSize: 14),
                                         opacity: 0.5, maxRightX: 200, shortcut: key))
        let next = " the rest of the fictional exhibition together"
        XCTAssertFalse(overlay.advance(typed: " plan", remainder: next))
        XCTAssertFalse(overlay.isShowingSuggestion)
        XCTAssertFalse(overlay.isShowingBubble)
        XCTAssertTrue(panel.ignoresMouseEvents)
    }

    func testNarrowInlineAcceptanceInsertsOnlyTheVisiblePrefix() {
        let (overlay, _) = overlayFixture()
        defer { overlay.hide() }
        let caret = CGRect(x: 120, y: 120, width: 1, height: 20)
        var session = SuggestionSession()
        let phrase = " plan the exhibition together"
        session.register(phrase, isNew: true)
        var shown: String?
        overlay.onSuggestionVisibilityChange = {
            if let text = session.text, overlay.isShowing(text) { shown = text }
        }
        defer { overlay.onSuggestionVisibilityChange = nil }
        let font = NSFont.systemFont(ofSize: 14)
        let edge = caret.maxX + 6 + (" plan" as NSString).size(withAttributes: [.font: font]).width
        XCTAssertTrue(SuggestionPresentation.showFittingPrefix(of: phrase) { prefix in
            overlay.showInline(text: prefix, at: caret, font: font, opacity: 0.5, maxRightX: edge) {
                session.register(prefix, isNew: false)
            }
        })
        XCTAssertEqual(shown, " plan")
        XCTAssertFalse(overlay.isShowingBubble)
        XCTAssertEqual(session.accept(whole: true, options: .init())?.insert, shown)
    }

    func testBubbleAndInlineSwitchWithoutLeavingEmptyPanels() throws {
        let (overlay, panel) = overlayFixture()
        defer { overlay.hide() }
        let caret = CGRect(x: 160, y: 140, width: 1, height: 20)
        let root = try XCTUnwrap(panel.contentView)
        let hint = KeyBinding.controlOptionSpace.hint
        for (name, appearance) in [("dark", NSAppearance.Name.darkAqua), ("light", .aqua)] {
            panel.appearance = NSAppearance(named: appearance)
            overlay.showBubble(text: "the gallery ", above: caret, shortcut: hint)
            XCTAssertTrue(overlay.isShowingBubble)
            XCTAssertEqual(visibleLabels(in: root).map(\.stringValue), ["the gallery ", hint])
            XCTAssertTrue(visibleLabels(in: root).allSatisfy { root.bounds.contains($0.frame) })
            try saveOverlay(root, "bubble-\(name)")
            XCTAssertTrue(overlay.advance(typed: "the ", remainder: "gallery "))
            XCTAssertTrue(overlay.isShowing("gallery "))
            XCTAssertTrue(overlay.isShowingBubble)
            XCTAssertTrue(overlay.showInline(text: " the gallery", at: caret, font: .systemFont(ofSize: 14), opacity: 0.55))
            XCTAssertFalse(overlay.isShowingBubble)
            XCTAssertTrue(visibleLabels(in: root).isEmpty)
            try saveOverlay(root, "inline-\(name)")
            overlay.showBubble(text: " \u{200B} ", above: caret, shortcut: hint)
            XCTAssertFalse(overlay.isVisible)
            overlay.showNotice(text: "Paused", windowRect: nil)
            XCTAssertFalse(overlay.isShowingBubble)
            overlay.hide()
        }
    }

    private func saveOverlay(_ view: NSView, _ name: String) throws {
        let env = ProcessInfo.processInfo.environment
        guard env["GITHUB_ACTIONS"] == "true", let path = env["TABTYPE_LAYOUT_ARTIFACTS"] else { return }
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        view.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: folder.appendingPathComponent(name + ".png"))
    }

    func testAutomaticAlternativesRequireTwoRealDistinctChoices() {
        XCTAssertEqual(AlternativesController.automaticCandidates([".", "…", " "]), [])
        XCTAssertEqual(AlternativesController.automaticCandidates([" Today!", "today!", "."]), [])
        XCTAssertEqual(AlternativesController.automaticCandidates([" Plan", "PLAN", "…", "plot", "2", "draft", "next"]),
                       ["Plan", "plot", "2", "draft"])
    }

    func testAlternativeRespectsBoundariesAndExistingWords() {
        XCTAssertEqual(PredictionText.alternative("gallery", visible: " museum", before: "the",
                                                  after: " opens", trailingSpace: true), " gallery")
        XCTAssertEqual(PredictionText.alternative("gallery", visible: "museum ", before: "the ",
                                                  after: "opens", trailingSpace: false), "gallery ")
        XCTAssertEqual(PredictionText.alternative("opens", visible: "museum ", before: "the ",
                                                  after: "opens", trailingSpace: true), "")
        XCTAssertEqual(PredictionText.alternative("lery", visible: "axy", before: "gal",
                                                  after: "", trailingSpace: true), "lery ")
    }

    func testMirrorKeepsShortContextAndFollowsThePanelsAppearance() throws {
        let (overlay, panel) = overlayFixture()
        defer { overlay.hide() }
        let field = CGRect(x: 100, y: 180, width: 450, height: 25)
        let root = try XCTUnwrap(panel.contentView)
        panel.appearance = NSAppearance(named: .darkAqua)
        overlay.showMirror(typedTail: "We can", suggestion: " review the draft before Friday.",
                           fieldRect: field, opacity: 0.45, shortcut: "Tab")
        let fields = visibleLabels(in: root)
        XCTAssertEqual(fields.count, 3)
        let body = try XCTUnwrap(fields.first)
        let tail = try XCTUnwrap(fields.first { $0.stringValue == "We can" })
        XCTAssertGreaterThan(tail.frame.width, tail.intrinsicContentSize.width)
        XCTAssertLessThan(tail.frame.maxX, body.frame.minX)
        XCTAssertGreaterThanOrEqual(body.alphaValue, 0.65)
        try assertContrast(body, over: 0.10, named: "mirror in dark panel")
        panel.appearance = NSAppearance(named: .aqua)
        try assertContrast(body, over: 1, named: "mirror after switching to light")
        overlay.showHUD(text: " some other words", windowRect: nil)
        XCTAssertEqual(body.alphaValue, 1)
    }

    func testVisibleSuggestionMatchesThePreviewThroughEachTransition() throws {
        let (overlay, panel) = overlayFixture()
        defer { overlay.hide() }
        let root = try XCTUnwrap(panel.contentView)
        let field = CGRect(x: 100, y: 180, width: 280, height: 24)
        let caret = CGRect(x: 180, y: 182, width: 0, height: 18)
        let key = KeyBinding.controlOptionSpace.hint
        let phrase = " review the international conference arrangements together before tomorrow’s transportation planning meeting"
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            panel.appearance = NSAppearance(named: appearance)
            var changes: [Bool] = []
            overlay.onSuggestionVisibilityChange = { [weak overlay] in
                changes.append(overlay?.isShowingSuggestion == true)
            }
            overlay.showBubble(text: phrase, above: caret, shortcut: key)
            let labels = visibleLabels(in: root)
            XCTAssertEqual(labels.map(\.stringValue), [phrase, key])
            let body = try XCTUnwrap(labels.first)
            XCTAssertGreaterThan(body.frame.height, InterfaceFont.menu.pointSize * 2)
            XCTAssertEqual(body.lineBreakMode, .byWordWrapping)
            XCTAssertTrue(overlay.isShowing(phrase))
            try assertContrast(body, over: appearance == .aqua ? 1 : 0.10, named: "wrapped preview")
            XCTAssertTrue(overlay.advance(typed: " review", remainder: " tomorrow"))
            XCTAssertEqual(visibleLabels(in: root).map(\.stringValue), [" tomorrow", key])
            overlay.showHUD(text: " outline", windowRect: nil)
            XCTAssertEqual(visibleLabels(in: root).map(\.stringValue), [" outline"])
            XCTAssertTrue(overlay.isShowing(" outline"))
            let tail = String(repeating: "📌", count: 60)
            overlay.showMirror(typedTail: tail, suggestion: " review the draft", fieldRect: field,
                               opacity: 0.45, shortcut: key)
            let mirror = visibleLabels(in: root)
            XCTAssertEqual(mirror.map(\.stringValue), [" review the draft", String(tail.suffix(48)), key])
            for label in mirror { XCTAssertTrue(root.bounds.contains(label.frame)) }
            XCTAssertTrue(overlay.advance(typed: " review", remainder: " the draft"))
            XCTAssertTrue(overlay.isShowing(" the draft"))
            overlay.showNotice(text: "Choose another shortcut in Settings.", windowRect: nil)
            XCTAssertTrue(overlay.isVisible)
            XCTAssertFalse(overlay.isShowingSuggestion)
            XCTAssertTrue(root.subviews.contains { $0 is NSImageView && !$0.isHidden })
            XCTAssertFalse(overlay.advance(typed: " a", remainder: " draft"))
            XCTAssertEqual(changes, [true, true, true, true, true, false])
            overlay.showBubble(text: " one more", above: caret)
            overlay.hide()
            XCTAssertFalse(overlay.isShowingSuggestion)
            XCTAssertEqual(changes.suffix(2), [true, false])
            XCTAssertTrue(root.subviews.compactMap { $0 as? NSTextField }.allSatisfy { $0.stringValue.isEmpty })
        }
    }

    private func overlayFixture() -> (SuggestionOverlay, NSPanel) {
        _ = NSApplication.shared
        let panel = OffscreenPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                   backing: .buffered, defer: true)
        return (SuggestionOverlay(panel: panel), panel)
    }

    private func visibleLabels(in view: NSView) -> [NSTextField] {
        view.subviews.compactMap { $0 as? NSTextField }.filter { !$0.isHidden }
    }

    func testInvalidatingAppearanceWhileAwaitingCaptureDiscardsTheResult() async throws {
        let interruption = CaptureInterruption()
        let old = try sampledAppearance(background: 255, foreground: 0)
        let new = try sampledAppearance(background: 26, foreground: 255)
        let origin = captureOrigin()
        let caret = CGRect(x: 302, y: 120, width: 1, height: 30)
        let probe = GhostAppearanceProbe(canCapture: { true }, isCurrent: { _ in true }) { _, _ in
            await interruption.run() ? old : new
        }
        interruption.once = { [weak probe] in probe?.invalidate() }

        let stale = await probe.refresh(caretRect: caret, origin: origin, revision: 1)
        XCTAssertNil(stale)
        XCTAssertNil(probe.current(origin: origin, revision: 1))
        let fresh = await probe.refresh(caretRect: caret, origin: origin, revision: 2)
        XCTAssertEqual(fresh?.backgroundColor, new.backgroundColor)
        XCTAssertNil(probe.current(origin: origin, revision: 1))
        XCTAssertEqual(probe.current(origin: origin, revision: 2)?.backgroundColor, new.backgroundColor)
    }

    func testInvalidatingFieldFitWhileAwaitingCaptureDiscardsTheResult() async throws {
        let interruption = CaptureInterruption()
        let origin = captureOrigin()
        let caret = CGRect(x: 302, y: 120, width: 1, height: 30)
        let text = "We'll take a look at the fictional draft"
        let image = try fontStrip(text)
        let cache = FieldFitCache(canCapture: { true }, isCurrent: { _ in true }) { _, _ in
            _ = await interruption.run()
            return (image, 2)
        }
        interruption.once = { [weak cache] in cache?.invalidate() }

        let stale = await cache.fit(caret: caret, fieldFrame: nil, key: "fixture", lineText: text,
                                    verbose: false, origin: origin, knownSize: 15)
        XCTAssertNil(stale)
        XCTAssertNil(cache.cached(key: "fixture"))
        let fresh = await cache.fit(caret: caret, fieldFrame: nil, key: "fixture", lineText: text,
                                    verbose: false, origin: origin, knownSize: 15)
        XCTAssertNotNil(fresh)
        XCTAssertNotNil(cache.cached(key: "fixture"))
    }

    /// Interleave one invalidation with an in-flight synthetic capture.
    @MainActor
    private final class CaptureInterruption {
        var once: (() -> Void)?

        func run() async -> Bool {
            await Task.yield()
            let action = once
            once = nil
            action?()
            return action != nil
        }
    }

    private func captureOrigin() -> ContentAccessPolicy.Snapshot {
        let pid = getpid()
        return .init(generation: 1, pid: pid, bundleId: "com.example.fixture", host: nil, pageURL: nil,
                     element: AXUIElementCreateApplication(pid), window: nil,
                     windowFrame: CGRect(x: 0, y: 0, width: 640, height: 480),
                     windowTitle: "Fictional draft", isConversation: false, conversation: nil)
    }

    /// Exercise the real overlay layout and drawing without ordering any window
    /// on screen or taking focus from the desktop.
    private final class OffscreenPanel: NSPanel {
        private var shown = false
        override var isVisible: Bool { shown }
        override func orderFrontRegardless() { shown = true }
        override func orderOut(_ sender: Any?) { shown = false }
    }

    private func fixture() -> (NSWindow, GhostTextView) {
        _ = NSApplication.shared
        let ghost = GhostTextView(frame: NSRect(x: 0, y: 0, width: 280, height: 45))
        let window = NSWindow(contentRect: ghost.frame, styleMask: .borderless, backing: .buffered, defer: true)
        window.contentView = ghost
        return (window, ghost)
    }

    private func paint(_ ghost: GhostTextView, sample: GhostAppearanceProbe.Appearance? = nil,
                       text: String = " the fictional draft") {
        _ = ghost.configure(text: text, font: .systemFont(ofSize: 22), color: sample?.textColor,
                            background: sample?.backgroundColor, opacity: 0.45, width: 280,
                            firstLineIndent: 0, maxLines: 1)
    }

    private func sampledAppearance(background: UInt8, foreground: UInt8) throws -> GhostAppearanceProbe.Appearance {
        try XCTUnwrap(GhostAppearanceProbe.analyze(try strip(background: background, foreground: foreground)))
    }

    private func strip(background: UInt8, foreground: UInt8) throws -> CGImage {
        let width = 60, height = 20
        var pixels: [UInt8] = []
        for y in 0..<height {
            for x in 0..<width {
                let value = (6...12).contains(y) && x.isMultiple(of: 5) ? foreground : background
                pixels.append(contentsOf: [value, value, value, 255])
            }
        }
        return try stripImage(pixels, width: width, height: height)
    }

    private func fontStrip(_ text: String) throws -> CGImage {
        let width = 608, height = 84
        let font = FontFitter.makeFont(FontFitter.systemFamily, pixelSize: 30)
        let coverage = try XCTUnwrap(FontFitter.render(text, font: font, width: width, height: height,
                                                      rightX: 600, baselineFromTop: 52))
        let pixels = coverage.flatMap { alpha -> [UInt8] in
            let channel = UInt8((255 * (1 - alpha)).rounded())
            return [channel, channel, channel, 255]
        }
        return try stripImage(pixels, width: width, height: height)
    }

    private func stripImage(_ pixels: [UInt8], width: Int, height: Int) throws -> CGImage {
        let provider = try XCTUnwrap(CGDataProvider(data: Data(pixels) as CFData))
        return try XCTUnwrap(CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                     bytesPerRow: 4 * width, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                     bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                                     provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
    }

    private func assertContrast(_ ghost: NSView, over background: CGFloat, named name: String,
                                file: StaticString = #filePath, line: UInt = #line) throws {
        let ratio = try contrast(in: ghost, over: background)
        print("Ghost glyph contrast \(name): \(String(format: "%.2f", ratio)):1")
        XCTAssertGreaterThanOrEqual(ratio, 4.5, name, file: file, line: line)
    }

    /// Render the AppKit text layer, then composite the strongest glyph pixels
    /// against the fixture background in sRGB to measure the ink contrast.
    private func contrast(in ghost: NSView, over background: CGFloat) throws -> Double {
        let bounds = ghost.bounds
        let bitmap = try XCTUnwrap(ghost.bitmapImageRepForCachingDisplay(in: bounds))
        ghost.cacheDisplay(in: bounds, to: bitmap)
        func luminance(_ v: CGFloat) -> CGFloat {
            v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        let bg = luminance(background)
        var ratios: [CGFloat] = []
        for y in 0..<bitmap.pixelsHigh {
            for x in 0..<bitmap.pixelsWide {
                guard let ink = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), ink.alphaComponent > 0.2 else { continue }
                let alpha = ink.alphaComponent
                func composite(_ channel: CGFloat) -> CGFloat { luminance(alpha * channel + (1 - alpha) * background) }
                let fg = 0.2126 * composite(ink.redComponent) + 0.7152 * composite(ink.greenComponent) + 0.0722 * composite(ink.blueComponent)
                ratios.append((max(bg, fg) + 0.05) / (min(bg, fg) + 0.05))
            }
        }
        XCTAssertGreaterThan(ratios.count, 20, "Expected real AppKit glyph pixels")
        return Double(ratios.sorted(by: >).dropFirst(10).first ?? 0)
    }
}
