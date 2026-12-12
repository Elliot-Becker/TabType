import SwiftUI

struct SetupPane: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var models: LlamaModelManager
    @State private var trusted = AccessibilityBridge.isTrusted()
    @State private var screenOK = ScreenContextProvider.shared.hasPermission()
    private let poll = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    private var complete: Bool { trusted && models.isLoaded }

    var body: some View {
        SettingsPage {
            SettingsSection(complete ? "Setup complete" : "Finish setup",
                            link: PaneLink(title: "Manage Models", destination: .engine)) {
                PermissionRow(screen: false, granted: trusted) {
                    _ = AccessibilityBridge.requestTrust()
                }
                ModelStatusRow()
                Toggle("Show suggestions", isOn: $settings.isEnabled)
            }

            SettingsSection("Optional", link: PaneLink(title: "Review Context", destination: .context)) {
                PermissionRow(screen: true, granted: screenOK) {
                    _ = ScreenContextProvider.shared.requestPermission()
                }
                Toggle(isOn: $settings.useClipboardContext) {
                    SettingDescription(title: "Use clipboard for context",
                        detail: "Include recent clipboard text in local suggestions.")
                }
                Toggle(isOn: $settings.disableMacOSPredictiveText) {
                    SettingDescription(title: "Disable macOS predictive text",
                        detail: "Helps prevent duplicate suggestions.")
                }
            }

            SettingsSection("Finish your thought") {
                SuggestionPreview(practice: true).padding(.vertical, 4)
                HStack {
                    PaneLink(title: "Adjust Suggestions", destination: .general)
                    Spacer()
                    Button("Open Dashboard") {
                        SettingsNavigator.shared.pendingSection = .dashboard
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
        }
        .onReceive(poll) { _ in
            trusted = AccessibilityBridge.isTrusted()
            screenOK = ScreenContextProvider.shared.hasPermission()
        }
    }
}
