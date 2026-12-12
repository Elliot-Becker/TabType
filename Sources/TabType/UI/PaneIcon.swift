import AppKit
import SwiftUI

extension SettingsPane {
    /// Both renderers use the same stroked outline, in top-left coordinates.
    func iconPath(in rect: CGRect, progress: CGFloat = 0) -> CGPath {
        let path = CGMutablePath()
        for stroke in artwork(progress: progress) {
            switch stroke {
            case .line(let start, let end):
                path.move(to: start)
                path.addLine(to: end)
            case .curve(let start, let first, let second, let end):
                path.move(to: start)
                path.addCurve(to: end, control1: first, control2: second)
            case .circle(let center, let radius):
                path.addEllipse(in: CGRect(x: center.x - radius, y: center.y - radius,
                                           width: 2 * radius, height: 2 * radius))
            case .box(let box, let radius):
                path.addRoundedRect(in: box, cornerWidth: radius, cornerHeight: radius)
            case .outline(let points):
                path.addLines(between: points)
                path.closeSubpath()
            }
        }
        let scale = min(rect.width, rect.height) / 24
        var transform = CGAffineTransform(translationX: rect.midX - 12 * scale, y: rect.midY - 12 * scale)
            .scaledBy(x: scale, y: scale)
        let ink = path.copy(strokingWithWidth: IconStroke.width, lineCap: .round, lineJoin: .round, miterLimit: 1)
        return ink.copy(using: &transform) ?? ink
    }

    /// Native menus manage their own hover, selection, and high-contrast colors.
    @MainActor func menuImage() -> NSImage {
        let image = NSImage(size: NSSize(width: 17, height: 17), flipped: true) { bounds in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.setFillColor(gray: 0, alpha: 1)
            context.addPath(self.iconPath(in: bounds))
            context.fillPath()
            return true
        }
        image.isTemplate = true
        return image
    }
}

struct PaneIcon: View {
    let pane: SettingsPane
    var progress: CGFloat = 0

    var body: some View {
        let size: CGFloat = 17
        let scale = size / 24
        ZStack {
            if let fill = pane.iconHighlight(progress: progress), !fill.isEmpty {
                let rect = fill.applying(CGAffineTransform(scaleX: scale, y: scale))
                Path(roundedRect: rect, cornerRadius: min(1.4 * scale, rect.width / 2, rect.height / 2))
                    .fill(.foreground).opacity(0.32)
            }
            Path(pane.iconPath(in: CGRect(x: 0, y: 0, width: size, height: size), progress: progress))
                .fill(.foreground)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

struct PaneRow: View {
    let pane: SettingsPane
    let selected: Bool
    var title: String? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false
    @State private var play = 0
    @State private var nextStart = ContinuousClock.now

    // Re-entering a moving row should let its current gesture finish.
    private func animateOnce() {
        let now = ContinuousClock.now
        guard !reduceMotion, now >= nextStart else { return }
        nextStart = now.advanced(by: .seconds(pane.iconDuration))
        play += 1
    }

    var body: some View {
        HStack(spacing: 9) {
            if reduceMotion {
                PaneIcon(pane: pane)
            } else {
                KeyframeAnimator(initialValue: CGFloat.zero, trigger: play) { progress in
                    PaneIcon(pane: pane, progress: progress)
                } keyframes: { _ in
                    MoveKeyframe(CGFloat.zero)
                    LinearKeyframe(CGFloat(1), duration: pane.iconDuration)
                }
            }
            Text(title ?? pane.rawValue).font(InterfaceFont.body)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 3)
        .contentShape(Rectangle())
        .onHover { inside in
            hovering = inside
            if inside { animateOnce() }
        }
        .onChange(of: selected) { _, active in
            if active && !hovering { animateOnce() }
        }
    }
}
