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

/// Buttons only change their ink on hover. Motion belongs to activation, which
/// also covers a second click on an already selected destination.
struct SidebarButtonStyle: ButtonStyle {
    let selected: Bool
    @Environment(\.colorSchemeContrast) private var contrast

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(.primary)
            .background(.primary.opacity(configuration.isPressed ? 0.19 : selected ? 0.115 : 0),
                        in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay {
                if selected && contrast == .increased {
                    RoundedRectangle(cornerRadius: 9).strokeBorder(.primary)
                }
            }
    }
}

struct PaneRow: View {
    let item: SidebarItem
    let expanded: Bool
    let activation: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 10) {
            switch item {
            case .pane(let pane):
                if reduceMotion {
                    PaneIcon(pane: pane)
                } else {
                    KeyframeAnimator(initialValue: CGFloat.zero, trigger: activation) { progress in
                        PaneIcon(pane: pane, progress: progress)
                    } keyframes: { _ in
                        MoveKeyframe(CGFloat.zero)
                        LinearKeyframe(CGFloat(1), duration: pane.iconDuration)
                    }
                }
                Text(pane.rawValue)
            case .settings:
                Image(systemName: "switch.2").font(.system(size: 15))
                    .frame(width: 17).accessibilityHidden(true)
                Text("Settings")
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                    .rotationEffect(.degrees(expanded ? 90 : 0))
                    .accessibilityHidden(true)
            }
        }
        .font(InterfaceFont.body)
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
        .contentShape(Rectangle())
    }
}

/// Reveal an unchanged stack from its top edge. The children's height stays
/// constant, including during fast reversals of the disclosure animation.
struct SidebarReveal: Layout {
    var progress: CGFloat

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let stack = subviews.first else { return .zero }
        let size = stack.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(width: size.width, height: size.height * max(0, min(progress, 1)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, anchor: .topLeading,
                              proposal: ProposedViewSize(width: bounds.width, height: nil))
    }
}
