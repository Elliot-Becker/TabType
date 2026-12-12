import SwiftUI

/// One reading column for every preference pane, including the narrow app inspector.
struct SettingsPage<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        GeometryReader { size in
            ScrollView {
                VStack(alignment: .leading, spacing: 30) { content }
                    .font(InterfaceFont.body)
                    .toggleStyle(SettingsSwitchStyle())
                    .pickerStyle(.menu)
                    .textFieldStyle(.roundedBorder)
                    .padding(.horizontal, size.size.width < 460 ? 18 : 30)
                    .padding(.top, 22).padding(.bottom, 36)
                    .frame(maxWidth: SettingsPageLayout.columnWidth, alignment: .leading)
                    .frame(maxWidth: .infinity)
            }
        }
    }
}

enum SettingsPageLayout {
    static let columnWidth: CGFloat = 820
    static let sidebarWidth: CGFloat = 216
}

/// A section is a typographic heading followed by quiet, edge-to-edge rules.
/// Apply these modifiers to the builder's children so conditional and dynamic
/// rows participate in the same layout on macOS 14 and newer.
struct SettingsSection<Content: View>: View {
    private let title: LocalizedStringKey?
    private let link: PaneLink?
    private let content: Content

    init(_ title: LocalizedStringKey? = nil, link: PaneLink? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.link = link
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let title {
                HStack(spacing: 8) {
                    Text(title).font(InterfaceFont.heading).accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 0)
                    link
                }
                .padding(.bottom, 6)
            }
            content
                .frame(maxWidth: .infinity, minHeight: 22, alignment: .leading)
                .padding(.vertical, 12)
                .overlay(alignment: .bottom) { SettingsRule() }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct SettingsRule: View {
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.displayScale) private var scale

    var body: some View {
        Rectangle().fill(.primary.opacity(contrast == .increased ? 0.42 : 0.11))
            .frame(height: 1 / max(scale, 1)).accessibilityHidden(true)
    }
}

private struct SettingsSwitchStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 16) {
            configuration.label.fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Toggle(isOn: configuration.$isOn) { configuration.label }
                .labelsHidden().toggleStyle(.switch).controlSize(.small)
                .fixedSize()
        }
        .accessibilityElement(children: .combine)
    }
}

/// Let long menu choices drop below their label in a narrow split view.
struct SettingsRow<Control: View>: View {
    let title: String
    let detail: String?
    private let control: Control

    init(_ title: String, detail: String? = nil, @ViewBuilder control: () -> Control) {
        self.title = title
        self.detail = detail
        self.control = control()
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 14) {
                // Probe the space for a readable column, not the unwrapped
                // length of its explanation. Only stack if the control needs it.
                label.frame(minWidth: 112, idealWidth: 145, maxWidth: .infinity, alignment: .leading)
                value.fixedSize()
            }
            VStack(alignment: .leading, spacing: 8) { label; value }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var label: some View {
        if let detail, !detail.isEmpty {
            SettingDescription(title: title, detail: detail)
        } else {
            Text(title).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var value: some View {
        control.labelsHidden().toggleStyle(.switch)
            .menuStyle(.borderlessButton)
            .accessibilityLabel(title)
    }
}

/// A compact value and disclosure mark. The menu contains a native, keyboard-
/// accessible picker with a checkmark on the current choice.
struct SettingsChoice<Value: Hashable>: View {
    let title: String
    @Binding var selection: Value
    let options: [(value: Value, label: String)]

    init(_ title: String, selection: Binding<Value>, options: [(Value, String)]) {
        self.title = title
        _selection = selection
        self.options = options
    }

    var body: some View {
        let value = options.first { $0.value == selection }?.label ?? "Default"
        Menu {
            Picker(title, selection: $selection) {
                ForEach(options.indices, id: \.self) { index in
                    Text(options[index].label).tag(options[index].value)
                }
            }
            .pickerStyle(.inline)
        } label: {
            HStack(spacing: 8) {
                Text(value)
                Image(systemName: "chevron.down")
                    .font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
            }
            .font(InterfaceFont.body)
            .frame(minHeight: 22)
            .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel(title)
        .accessibilityValue(value)
    }
}

struct SettingsSearchField: ViewModifier {
    @Environment(\.colorSchemeContrast) private var contrast
    var focused: Bool

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        content
            .font(InterfaceFont.body)
            .buttonStyle(.plain)
            .padding(.horizontal, 10).frame(minHeight: 31)
            .background(Color.primary.opacity(0.055), in: shape)
            .overlay(shape.strokeBorder(focused ? Color.accentColor :
                Color.primary.opacity(contrast == .increased ? 0.42 : 0.05), lineWidth: focused ? 2 : 1))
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

/// Glass is reserved for the writing sample and floating previews.
struct SettingsGlass: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    let radius: CGFloat

    @ViewBuilder func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        if reduceTransparency {
            content.background(.primary.opacity(0.035), in: shape)
                .overlay(shape.strokeBorder(.primary.opacity(0.14)))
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
