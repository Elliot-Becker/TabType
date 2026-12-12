import AppKit
import SwiftUI
import TabTypeKit

/// Setup and Model report the actual loaded ID, including a battery fallback.
struct ModelStatusRow: View {
    @EnvironmentObject private var models: LlamaModelManager

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            PaneIcon(pane: .engine)
                .frame(width: 22).foregroundStyle(.secondary)
            switch models.status {
            case .noModel:
                if let entry = models.entry(id: models.selectedID) {
                    let installed = models.isInstalled(entry.id)
                    let size = ByteCountFormatter.string(fromByteCount: entry.sizeBytes, countStyle: .file)
                    let fit = models.fit(entry)
                    VStack(alignment: .leading, spacing: 4) {
                        SettingDescription(title: entry.name,
                            detail: installed ? "Installed on this Mac" : "\(size) download · Runs on this Mac")
                        ModelWarning(fit: fit)
                    }
                    Spacer(minLength: 0)
                    Button(installed ? "Load" : "Download") { models.select(entry.id) }
                        .buttonStyle(.borderedProminent)
                        .disabled(fit.needsSpace)
                } else {
                    SettingDescription(title: "Choose a model",
                        detail: "Open Model to choose a download.")
                }
            case .downloading(let id, let fraction):
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Downloading \(name(id))").fontWeight(.medium)
                        Spacer()
                        Text(fraction, format: .percent.precision(.fractionLength(0))).monospacedDigit()
                    }
                    ProgressView(value: fraction).accessibilityLabel("Model download")
                }
                Button("Cancel") { models.cancelDownload() }
            case .loading(let id):
                Text("Loading \(name(id))…")
                Spacer()
                ProgressView().controlSize(.small)
            case .ready(let id):
                SettingDescription(title: name(id), detail: "Loaded on this Mac")
                Spacer()
                Label("Ready", systemImage: "checkmark.circle.fill")
                    .font(InterfaceFont.secondary.weight(.medium)).foregroundStyle(.tint)
                    .fixedSize()
            case .failed(let id, let message):
                SettingDescription(title: "Model unavailable", detail: message)
                Spacer(minLength: 0)
                if let id, models.entry(id: id) != nil {
                    Button("Retry") { models.select(id) }
                }
            }
        }
        .padding(.vertical, 3)
    }

    private func name(_ id: String) -> String { models.entry(id: id)?.name ?? id }
}

private extension ModelFit {
    var needsSpace: Bool {
        if case .insufficientDisk = self { return true }
        return false
    }
}

private struct ModelWarning: View {
    let fit: ModelFit

    var body: some View {
        if let message {
            Label(message, systemImage: "exclamationmark.triangle")
                .font(InterfaceFont.secondary).foregroundStyle(.secondary)
        }
    }

    private var message: String? {
        switch fit {
        case .good: return nil
        case .heavyMemory(let p): return "Uses about \(p)% of this Mac’s memory."
        case .tooLarge(let p): return "May be too large for this Mac (\(p)% of memory)."
        case .insufficientDisk(let need, let free):
            return "Needs \(ByteCountFormatter.string(fromByteCount: need, countStyle: .file)) free. Only \(ByteCountFormatter.string(fromByteCount: free, countStyle: .file)) available."
        }
    }
}

struct ModelSettingsView: View {
    @EnvironmentObject var models: LlamaModelManager
    @State private var deleting: TabTypeKit.ModelCatalog.Entry?

    var body: some View {
        SettingsPage {
            SettingsSection("Current model") {
                ModelStatusRow()
            }

            SettingsSection("Available models") {
                let offered = models.entries.filter { !$0.id.hasPrefix("custom:") }
                if offered.isEmpty {
                    Text(models.catalog.models.isEmpty
                        ? "The model catalog is unavailable. You can still add a local model below."
                        : "No catalog models match the \(models.ramGB) GB of memory available on this Mac.")
                        .font(InterfaceFont.secondary).foregroundStyle(.secondary)
                } else {
                    ForEach(offered, id: \.id) { entry in row(entry) }
                    Text("Base models continue your text. Instruct models follow directions more closely but suggest less often.")
                        .font(InterfaceFont.secondary).foregroundStyle(.secondary)
                }
            }

            let custom = models.entries.filter { $0.id.hasPrefix("custom:") }
            SettingsSection("Custom models") {
                ForEach(custom, id: \.id) { row($0) }
                HStack {
                    Text(custom.isEmpty ? "Add a trusted .gguf file to the models folder."
                                        : "Custom models use plain text completion.")
                        .font(InterfaceFont.secondary).foregroundStyle(.secondary)
                    Spacer()
                    Button("Open Models Folder") {
                        try? FileManager.default.createDirectory(at: models.store.directory,
                                                                 withIntermediateDirectories: true)
                        NSWorkspace.shared.open(models.store.directory)
                    }
                }
            }
        }
        .confirmationDialog("Delete downloaded model?", isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }
        ), presenting: deleting) { entry in
            Button("Delete " + entry.name, role: .destructive) { models.delete(entry.id) }
        } message: { _ in
            Text("You’ll need to download the model again to use it.")
        }
    }

    @ViewBuilder
    private func row(_ entry: TabTypeKit.ModelCatalog.Entry) -> some View {
        let installed = models.isInstalled(entry.id)
        let selected = models.selectedID == entry.id
        let fit = models.fit(entry)
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                .foregroundStyle(selected ? Color.accentColor : .secondary)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(entry.name).fontWeight(.medium)
                    if entry.id == models.recommendedID {
                        Text("Recommended").font(InterfaceFont.secondary).padding(.horizontal, 5).padding(.vertical, 1)
                            .background(Color.accentColor.opacity(0.15), in: Capsule())
                    }
                }
                Text("\(entry.summary) · \(ByteCountFormatter.string(fromByteCount: entry.sizeBytes, countStyle: .file))")
                    .font(InterfaceFont.secondary).foregroundStyle(.secondary)
                ModelWarning(fit: fit)
            }
            Spacer()
            if installed {
                if !selected || models.loadedID != entry.id {
                    Button("Use") { models.select(entry.id) }
                }
                if !entry.id.hasPrefix("custom:") {
                    Button(role: .destructive) { deleting = entry } label: {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Delete " + entry.name)
                    .help("Delete the downloaded file")
                }
            } else if case .downloading(entry.id, _) = models.status {
                EmptyView()
            } else {
                Button("Download") { models.select(entry.id) }
                    .disabled(fit.needsSpace)
            }
        }
        .padding(.vertical, 2)
    }
}
