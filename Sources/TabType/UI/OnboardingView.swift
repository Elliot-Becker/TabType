import SwiftUI

struct OnboardingView: View {
    let onGrant: () -> Void
    let onGrantScreen: () -> Void
    let onDone: () -> Void

    @State private var trusted = AccessibilityBridge.isTrusted()
    @State private var screenOK = ScreenContextProvider.shared.hasPermission()
    private let poll = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 5) {
                Text("Welcome to TabType").font(InterfaceFont.title)
                Text("TabType suggests words and phrases as you type. Suggestions run on your Mac.")
                    .foregroundStyle(.secondary)
            }
            SuggestionPreview()

            VStack(spacing: 14) {
                PermissionRow(screen: false, granted: trusted, action: onGrant)
                SettingsRule()
                PermissionRow(screen: true, granted: screenOK, action: onGrantScreen)
            }

            SettingsRule()
            HStack(spacing: 16) {
                Text(trusted ? "Next, choose a model." : "Allow Accessibility in System Settings to continue.")
                    .font(InterfaceFont.secondary).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button("Continue to Setup", action: onDone)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!trusted)
            }
        }
        .font(InterfaceFont.body)
        .padding(.horizontal, 28).padding(.bottom, 24).padding(.top, 8)
        .frame(width: 520)
        .fixedSize(horizontal: false, vertical: true)
        .onReceive(poll) { _ in
            trusted = AccessibilityBridge.isTrusted()
            screenOK = ScreenContextProvider.shared.hasPermission()
        }
    }
}

struct PermissionRow: View {
    let screen: Bool
    let granted: Bool
    let action: () -> Void

    private var name: String { screen ? "Screen Recording" : "Accessibility" }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: screen ? "macwindow" : "accessibility")
                .font(.system(size: 16)).frame(width: 22).foregroundStyle(.secondary)
                .accessibilityHidden(true)
            SettingDescription(title: name + (screen ? " (optional)" : " (required)"),
                detail: screen
                    ? "Use local screenshots to match text or read document context. Chat context uses Accessibility."
                    : "Read the active text field and insert accepted suggestions.")
            Spacer(minLength: 0)
            if granted {
                Label("Allowed", systemImage: "checkmark.circle.fill")
                    .font(InterfaceFont.secondary.weight(.medium)).foregroundStyle(.tint)
                    .fixedSize()
            } else {
                Button("Allow…", action: action)
                    .accessibilityLabel("Allow " + name)
                    .frame(minWidth: 70)
            }
        }
    }
}
