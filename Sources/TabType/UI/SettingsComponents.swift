import SwiftUI

/// Explicit headers keep grouped forms and sections with trailing links in sync.
struct SettingsSection<Content: View>: View {
    let title: LocalizedStringKey
    let content: Content

    init(_ title: LocalizedStringKey, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        Section {
            content
        } header: {
            Text(title).font(InterfaceFont.heading)
        }
    }
}

struct SettingDescription: View {
    let title: String
    let detail: String

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(InterfaceFont.body)
            Text(detail).font(InterfaceFont.secondary).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct KeyHint: View {
    let key: KeyBinding
    let action: String

    var body: some View {
        HStack(spacing: 5) {
            Text(key.hint)
                .font(InterfaceFont.key)
                .padding(.horizontal, 5).padding(.vertical, 2)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 4))
                .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(.quaternary))
            Text(action).font(InterfaceFont.secondary).foregroundStyle(.secondary)
        }
        .fixedSize()
        .accessibilityElement(children: .combine)
    }
}

/// A static writing sample. Previewing settings never asks the model for text.
struct SuggestionPreview: View {
    @EnvironmentObject private var settings: AppSettings
    var practice = false
    @State private var accepted = false

    private var continuation: String {
        switch settings.completionLength {
        case "short": return "the draft."
        case "long": return "the draft this afternoon for your review."
        case "verylong": return "the draft this afternoon so we can review it together."
        default: return "the draft this afternoon."
        }
    }

    var body: some View {
        let separate = settings.suggestionDisplayStyle == .separatePreview
        VStack(alignment: .leading, spacing: 12) {
            if separate && !accepted {
                HStack(spacing: 10) {
                    Text(continuation).font(InterfaceFont.body)
                        .fixedSize(horizontal: false, vertical: true)
                    if settings.acceptWordKey.isSet {
                        Text(settings.acceptWordKey.hint).font(InterfaceFont.key)
                            .padding(.vertical, 2).padding(.horizontal, 5)
                            .background(.quaternary, in: RoundedRectangle(cornerRadius: 4))
                    }
                }
                .padding(.vertical, 7).padding(.horizontal, 10)
                .modifier(SettingsGlass(radius: 10))
                .accessibilityHidden(true)
            }
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                Text("I’ll send ").fixedSize()
                if accepted {
                    Text(continuation).fixedSize(horizontal: false, vertical: true)
                } else if separate {
                    RoundedRectangle(cornerRadius: 1).fill(.tint).frame(width: 2, height: 18)
                } else {
                    Text(continuation)
                        .foregroundStyle(Color.primary.opacity(settings.ghostOpacity))
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, 2)
                        .overlay(alignment: .topLeading) {
                            RoundedRectangle(cornerRadius: 1).fill(.tint).frame(width: 2, height: 18)
                        }
                }
            }
            .font(InterfaceFont.sample)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(accepted ? "Accepted. I’ll send \(continuation)" : "Example. I’ll send. Suggested text, \(continuation)")
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 16) { hints }
                VStack(alignment: .leading, spacing: 6) { hints }
            }
            if practice {
                Button(accepted ? "Try Again" : "Accept Suggestion") { accepted.toggle() }
                    .help("Practice here without inserting text into another app or changing your statistics.")
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(SettingsGlass(radius: 14))
    }

    @ViewBuilder private var hints: some View {
        KeyHint(key: settings.acceptWordKey, action: "Accept word")
        KeyHint(key: settings.acceptAllKey, action: "Accept all")
        KeyHint(key: settings.dismissKey, action: "Dismiss")
    }
}

struct PaneLink: View {
    let title: String
    let destination: SettingsPane

    var body: some View {
        Button {
            SettingsNavigator.shared.pendingSection = destination
        } label: {
            HStack(spacing: 4) {
                Text(title)
                Image(systemName: "chevron.forward").font(.caption2.weight(.semibold))
            }
        }
        .font(InterfaceFont.secondary.weight(.medium))
        .buttonStyle(.link)
    }
}

/// Let the system tint the sidebar from the desktop behind the window.
struct SettingsSidebarMaterial: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let material = NSVisualEffectView()
        material.material = .sidebar
        material.blendingMode = .behindWindow
        return material
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

/// Reserve glass for the search control and the writing sample. Ordinary
/// preference rows retain the native grouped form's opaque backgrounds.
struct SettingsGlass: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    let radius: CGFloat

    @ViewBuilder func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        if reduceTransparency {
            content.background(Color(nsColor: .textBackgroundColor), in: shape)
                .overlay(shape.strokeBorder(.secondary))
        } else {
            #if compiler(>=6.2)
            if #available(macOS 26.0, *) {
                content.glassEffect(.regular, in: shape)
            } else {
                content.background(.thinMaterial, in: shape).overlay(shape.strokeBorder(.quaternary))
            }
            #else
            content.background(.thinMaterial, in: shape).overlay(shape.strokeBorder(.quaternary))
            #endif
        }
    }
}
