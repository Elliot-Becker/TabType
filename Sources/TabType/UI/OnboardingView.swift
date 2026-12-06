import AppKit
import Combine
import SwiftUI

/// The same entry window serves first-time setup and a quick refresher later.
struct OnboardingView: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var models: LlamaModelManager
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @ScaledMetric(relativeTo: .largeTitle) private var titleSize = 38.0

    let onGrant: () -> Void
    let onOpenSettings: (SettingsView.Section?) -> Void
    let onDone: () -> Void
    let isTemporarilyPaused: () -> Bool

    @State private var trusted = AccessibilityBridge.isTrusted()
    @State private var acceptedSample = false
    @State private var temporarilyPaused = false
    private let poll = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(spacing: 26) {
                    hero
                    practice
                    actions
                }
                .frame(maxWidth: 460)
                .padding(.horizontal, 32)
                .padding(.vertical, 30)
                .frame(maxWidth: .infinity, minHeight: geometry.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .background {
            Color(nsColor: .windowBackgroundColor)
            if !reduceTransparency {
                RadialGradient(colors: [.accentColor.opacity(0.10), .clear],
                               center: .top, startRadius: 4, endRadius: 390)
            }
        }
        .onAppear(perform: refreshReadiness)
        .onReceive(poll) { _ in refreshReadiness() }
    }

    private func refreshReadiness() {
        trusted = AccessibilityBridge.isTrusted()
        temporarilyPaused = isTemporarilyPaused()
    }

    private var hero: some View {
        VStack(spacing: 9) {
            Image(nsImage: NSApplication.shared.applicationIconImage)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(width: 90, height: 90)
                .accessibilityHidden(true)
                .padding(.bottom, 2)
            Text("Finish your thought.")
                .font(.system(size: titleSize, weight: .semibold))
                .tracking(-0.9)
                .accessibilityAddTraits(.isHeader)
            Text("TabType suggests your next words as you type, right on your Mac.")
                .font(.title3)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .multilineTextAlignment(.center)
    }

    private var practice: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                Text("Try a suggestion")
                    .font(.subheadline.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
                        acceptedSample.toggle()
                    }
                } label: {
                    Label(acceptedSample ? "Reset" : "Accept",
                          systemImage: acceptedSample ? "arrow.counterclockwise" : "arrow.right.to.line")
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("welcome.practice.accept")
            }

            (
                Text("I’ll send the draft ")
                    .foregroundColor(.primary)
                + Text("after lunch.")
                    .foregroundColor(acceptedSample ? .primary : .secondary)
            )
            .font(.title3)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityLabel(acceptedSample
                ? "Accepted sample. I’ll send the draft after lunch."
                : "Sample. I’ll send the draft. Suggested continuation, after lunch.")
            .accessibilityIdentifier("welcome.practice.sample")

            if settings.acceptAllKey.isSet {
                HStack(spacing: 6) {
                    Text(settings.acceptAllKey.displayString)
                        .font(.caption.monospaced().weight(.medium))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 5))
                        .accessibilityHidden(true)
                    Text("accepts the full suggestion while you write")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(settings.acceptAllKey.displayString) accepts the full suggestion while you write")
            } else {
                Text("Choose an accept shortcut in Settings → Shortcuts.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 15))
        .overlay {
            RoundedRectangle(cornerRadius: 15)
                .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.75)
        }
    }

    private var actions: some View {
        VStack(alignment: .leading, spacing: 16) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: 12) {
                    readiness
                    Spacer(minLength: 4)
                    actionButtons
                }
                VStack(alignment: .leading, spacing: 12) {
                    readiness
                    actionButtons.frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
        }
    }

    private var readiness: some View {
        VStack(alignment: .leading, spacing: 5) {
            Label(status.title, systemImage: status.symbol)
                .font(.subheadline.weight(.semibold))
                .labelStyle(.titleAndIcon)
                .accessibilityIdentifier("welcome.status")
            if trusted, case .downloading(_, let fraction) = models.status {
                ProgressView(value: min(1, max(0, fraction)))
                    .controlSize(.small)
                    .frame(maxWidth: 110)
                    .accessibilityLabel("Model download")
            } else {
                Text(status.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var actionButtons: some View {
        HStack(spacing: 8) {
            Button("Settings…") { onOpenSettings(nil) }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("welcome.settings")
            Button(status.action) {
                if !trusted {
                    onGrant()
                } else if case .noModel = models.status {
                    onOpenSettings(.engine)
                } else if case .failed = models.status {
                    onOpenSettings(.engine)
                } else {
                    onDone()
                }
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
            .accessibilityIdentifier("welcome.primary")
        }
        .controlSize(.large)
        .fixedSize(horizontal: true, vertical: false)
    }

    private var status: (title: String, detail: String, symbol: String, action: String) {
        guard trusted else {
            return ("Accessibility needed", "Lets TabType read the active field and insert suggestions.",
                    "hand.raised", "Allow Access")
        }
        switch models.status {
        case .noModel:
            return ("Set up a local model", "Choose a model to start getting suggestions.", "arrow.down.circle", "Choose Model")
        case .downloading:
            return ("Downloading model", "", "arrow.down.circle", "Done")
        case .loading:
            return ("Loading model", "TabType can finish setup in the background.", "circle.dotted", "Done")
        case .failed:
            return ("Model needs attention", "Open Model settings for details.", "exclamationmark.circle", "Model Settings")
        case .ready:
            return settings.isEnabled && !temporarilyPaused
                ? ("Local model ready", "Open a writing app to begin.", "checkmark.circle", "Start Writing")
                : ("Suggestions paused", "You can enable them in Settings or the menu bar.", "pause.circle", "Done")
        }
    }
}
