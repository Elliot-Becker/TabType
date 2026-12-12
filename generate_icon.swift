import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// Run from the repository root with xcrun swift generate_icon.swift.
// The app icon and the single-color menu bar template share the same mark.
let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let assets = root.appendingPathComponent("Sources/TabType/Resources/Assets.xcassets")
let appIcons = assets.appendingPathComponent("AppIcon.appiconset")
let menuIcons = assets.appendingPathComponent("MenuBarIcon.imageset")
let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

func color(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat, alpha: CGFloat = 1) -> CGColor {
    CGColor(red: red, green: green, blue: blue, alpha: alpha)
}

func rounded(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, _ radius: CGFloat) -> CGPath {
    CGPath(roundedRect: CGRect(x: x, y: y, width: width, height: height),
           cornerWidth: radius, cornerHeight: radius, transform: nil)
}

func gradient(_ colors: [CGColor], at locations: [CGFloat]) -> CGGradient {
    CGGradient(colorsSpace: colorSpace, colors: colors as CFArray, locations: locations)!
}

func drawMark(in context: CGContext, ink: CGColor, caret: CGColor) {
    let letter = CGMutablePath()
    letter.addPath(rounded(279, 621, 336, 76, 31))
    letter.addPath(rounded(409, 320, 76, 335, 30))
    context.setFillColor(ink)
    context.addPath(letter)
    context.fillPath()

    let insertionPoint = CGMutablePath()
    insertionPoint.addPath(rounded(660, 320, 49, 270, 22))
    insertionPoint.addPath(rounded(624, 552, 121, 38, 17))
    insertionPoint.addPath(rounded(624, 320, 121, 38, 17))
    context.setFillColor(caret)
    context.addPath(insertionPoint)
    context.fillPath()
}

func drawAppIcon(in context: CGContext) {
    let tile = rounded(101, 101, 822, 822, 187)
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -18), blur: 37, color: color(0.03, 0.08, 0.18, alpha: 0.36))
    context.setFillColor(color(0.10, 0.22, 0.42))
    context.addPath(tile)
    context.fillPath()
    context.restoreGState()

    context.saveGState()
    context.addPath(tile)
    context.clip()
    context.drawLinearGradient(
        gradient([color(0.29, 0.58, 0.91), color(0.21, 0.38, 0.72), color(0.07, 0.13, 0.30)], at: [0, 0.44, 1]),
        start: CGPoint(x: 220, y: 904), end: CGPoint(x: 788, y: 143),
        options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    context.drawRadialGradient(
        gradient([color(0.71, 0.90, 1, alpha: 0.30), color(0.71, 0.90, 1, alpha: 0)], at: [0, 1]),
        startCenter: CGPoint(x: 255, y: 891), startRadius: 4,
        endCenter: CGPoint(x: 320, y: 817), endRadius: 620, options: [])
    context.restoreGState()

    context.addPath(rounded(103, 103, 818, 818, 186))
    context.setStrokeColor(color(0.83, 0.93, 1, alpha: 0.35))
    context.setLineWidth(3)
    context.strokePath()

    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -7), blur: 16, color: color(0.02, 0.07, 0.22, alpha: 0.36))
    drawMark(in: context, ink: color(0.98, 0.99, 1), caret: color(0.67, 0.89, 1))
    context.restoreGState()
}

func render(_ side: Int, draw: (CGContext) -> Void) -> CGImage {
    let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                            space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let scale = CGFloat(side) / 1_024
    context.scaleBy(x: scale, y: scale)
    draw(context)
    return context.makeImage()!
}

func writePNG(_ image: CGImage, at url: URL) throws {
    guard let writer = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
        throw CocoaError(.fileWriteUnknown)
    }
    CGImageDestinationAddImage(writer, image, nil)
    guard CGImageDestinationFinalize(writer) else { throw CocoaError(.fileWriteUnknown) }
}

let iconset = FileManager.default.temporaryDirectory
    .appendingPathComponent("TabType-\(UUID().uuidString).iconset")
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: false)
defer { try? FileManager.default.removeItem(at: iconset) }

for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = points * scale
        let image = render(pixels, draw: drawAppIcon)
        let assetName = pixels == 1_024 ? "AppIcon.png" : "AppIcon-\(pixels).png"
        try writePNG(image, at: appIcons.appendingPathComponent(assetName))
        let suffix = scale == 1 ? "" : "@2x"
        try writePNG(image, at: iconset.appendingPathComponent("icon_\(points)x\(points)\(suffix).png"))
    }
}

for scale in [1, 2] {
    let image = render(18 * scale) { context in
        context.translateBy(x: -238, y: -247)
        context.scaleBy(x: 1.46, y: 1.46)
        drawMark(in: context, ink: color(0, 0, 0), caret: color(0, 0, 0))
    }
    let name = scale == 1 ? "MenuBarIcon.png" : "MenuBarIcon@2x.png"
    try writePNG(image, at: menuIcons.appendingPathComponent(name))
}

let compiler = Process()
compiler.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
compiler.arguments = ["-c", "icns", iconset.path, "-o", root.appendingPathComponent("Resources/AppIcon.icns").path]
try compiler.run()
compiler.waitUntilExit()
guard compiler.terminationStatus == 0 else { throw CocoaError(.fileWriteUnknown) }
