import AppKit
import SwiftUI

/// The menu is the reference for UI text. Match its actual font and point size
/// across AppKit and SwiftUI, leaving inline completions in the host app's font.
@MainActor
enum InterfaceFont {
    static let menu = NSFont.menuFont(ofSize: 0)
    static let detail = NSFont.menuFont(ofSize: max(12, menu.pointSize - 1))
    static let body = Font(menu)
    static let secondary = Font(detail)
    static let heading = Font(NSFont.menuFont(ofSize: menu.pointSize + 1)).weight(.semibold)
    static let title = Font(NSFont.menuFont(ofSize: menu.pointSize + 6)).weight(.semibold)
    static let greeting = Font(NSFont.menuFont(ofSize: menu.pointSize + 13)).weight(.semibold)
    static let banner = Font(NSFont.menuFont(ofSize: menu.pointSize + 10)).weight(.semibold)
    static let sample = Font(NSFont.menuFont(ofSize: menu.pointSize + 3))
    static let key = secondary.weight(.medium).monospacedDigit()
}
