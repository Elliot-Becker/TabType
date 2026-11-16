import AppKit
import XCTest
@testable import TabType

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
        paint(ghost, color: .black, sample: failed)
        try assertContrast(ghost, over: 0.10, named: "dark with failed sample and dark AX color")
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

    private func paint(_ ghost: GhostTextView, color: NSColor? = nil,
                       sample: GhostAppearanceProbe.Appearance? = nil, text: String = " the fictional draft") {
        ghost.configure(text: text, font: .systemFont(ofSize: 22), color: color ?? sample?.textColor,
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
