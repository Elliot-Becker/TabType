import AppKit
import SwiftUI

/// The dashboard and status menu share the same pause state. Never start a
/// second engine just to inspect whether the first one is running.
struct DashboardStatus: View {
    @EnvironmentObject private var engine: Engine
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var models: LlamaModelManager
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var colorScheme
    @State private var trusted = AccessibilityBridge.isTrusted()

    private enum Action {
        case setup, model, resume, pause, retry
    }

    private struct Status {
        let title: String
        let detail: String
        let action: Action
    }

    private var status: Status {
        if !trusted {
            return Status(title: "Finish setup", detail: "Allow Accessibility to insert suggestions.", action: .setup)
        }
        if !engine.isRunning {
            return Status(title: "Typing assistance is offline", detail: "Check Accessibility and try again.", action: .retry)
        }
        if !settings.isEnabled {
            return Status(title: "Suggestions are off", detail: "Turn them on when you’re ready to write.", action: .resume)
        }
        if let until = engine.pausedUntil, until > Date() {
            let detail = until == .distantFuture ? "Resume whenever you’re ready."
                : "Resumes at \(until.formatted(date: .omitted, time: .shortened))."
            return Status(title: "Suggestions paused", detail: detail, action: .resume)
        }
        switch models.status {
        case .noModel:
            return Status(title: "Choose a model", detail: "Download a model to start writing on this Mac.", action: .setup)
        case .failed:
            return Status(title: "Model unavailable", detail: "Try again or switch to another model.", action: .model)
        case .downloading(_, let fraction):
            let amount = fraction.formatted(.percent.precision(.fractionLength(0)))
            return Status(title: "Downloading model", detail: "\(amount) complete", action: .model)
        case .loading:
            return Status(title: "Loading model", detail: "Getting suggestions ready on this Mac.", action: .model)
        case .ready(let id):
            let name = models.catalog.entry(id: id)?.name ?? models.entry(id: id)?.name ?? id
            return Status(title: "Suggestions are on", detail: "\(name) · Running on this Mac", action: .pause)
        }
    }

    var body: some View {
        // A scheduled wake-up expires a timed pause even with no new keystrokes.
        let deadline = engine.pausedUntil
        let now = Date()
        let wakeTimes = [now] + [deadline].compactMap { $0 }.filter { $0 > now && $0 != .distantFuture }
        TimelineView(.explicit(wakeTimes)) { _ in
            let current = status
            VStack(alignment: .leading, spacing: 7) {
                Text(current.title).font(InterfaceFont.banner)
                    .accessibilityIdentifier("dashboard.status")
                Text(current.detail).font(InterfaceFont.body)
                    .foregroundStyle(.primary.opacity(0.8))
                    .lineLimit(2).truncationMode(.middle)
                HStack(spacing: 16) {
                    control(for: current.action)
                        .controlSize(.large)
                        .buttonStyle(.borderedProminent)
                        .buttonBorderShape(.capsule)
                    if current.action == .pause {
                        Button("Change Model") { open(.engine) }
                            .buttonStyle(.plain).font(InterfaceFont.body.weight(.medium))
                    }
                }
                .padding(.top, 10)
            }
            .padding(.vertical, 22).padding(.horizontal, 24)
            .frame(maxWidth: .infinity, minHeight: 158, alignment: .leading)
        }
        .id(deadline)
        .background {
            if contrast == .increased {
                Color(nsColor: .controlBackgroundColor)
            } else {
                landscape
                    .resizable().scaledToFill().accessibilityHidden(true)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 21, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 21, style: .continuous).strokeBorder(.quaternary))
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            trusted = AccessibilityBridge.isTrusted()
        }
    }

    private var landscape: Image {
        #if DEBUG
        // SwiftPM's test host copies the raw catalog. Xcode app builds
        // instead resolve the correct appearance from the compiled catalog.
        if let raw = Bundle.module.url(forResource: colorScheme == .dark ? "Dusk" : "Dawn",
                                      withExtension: "png", subdirectory: "Assets.xcassets/DashboardLandscape.imageset"),
           let image = NSImage(contentsOf: raw) { return Image(nsImage: image) }
        #endif
        return Image("DashboardLandscape", bundle: .module)
    }

    @ViewBuilder private func control(for action: Action) -> some View {
        switch action {
        case .setup:
            Button("Open Setup") { open(.setup) }
        case .model:
            Button("Manage Models") { open(.engine) }
        case .retry:
            Button("Try Again") {
                if !engine.start() { open(.setup) }
            }
        case .resume:
            Button {
                engine.resume()
                settings.isEnabled = true
            } label: {
                Label(settings.isEnabled ? "Resume" : "Enable Suggestions", systemImage: "play.fill")
            }
        case .pause:
            Menu {
                Button("For 15 Minutes") { engine.pause(minutes: 15) }
                Button("For 1 Hour") { engine.pause(minutes: 60) }
                Button("Until I Turn It Back On") { engine.pause(minutes: nil) }
            } label: {
                Label("Pause", systemImage: "pause.fill")
            }
            .menuStyle(.button).fixedSize()
        }
    }

    private func open(_ pane: SettingsPane) {
        SettingsNavigator.shared.pendingSection = pane
    }
}
