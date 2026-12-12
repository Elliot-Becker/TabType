import Combine

/// Shared by menu items and in-window links, including when the window is closed.
@MainActor
final class SettingsNavigator: ObservableObject {
    static let shared = SettingsNavigator()
    @Published var pendingSection: SettingsPane?
    private init() {}
}
