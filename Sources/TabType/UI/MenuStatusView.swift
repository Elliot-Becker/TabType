import SwiftUI

/// The header is informational. All commands remain native NSMenuItems so
/// keyboard navigation, key equivalents and system menu materials still work.
struct MenuStatusView: View {
    @ObservedObject var models: LlamaModelManager
    var restriction: String?

    private var status: (symbol: String, text: String) {
        if let restriction { return ("pause.circle", restriction) }
        switch models.status {
        case .noModel: return ("arrow.down.circle", "Choose a model to start")
        case .downloading(_, let fraction):
            let percent = fraction.formatted(.percent.precision(.fractionLength(0)))
            return ("arrow.down.circle", "Downloading model · " + percent)
        case .loading: return ("cpu", "Loading model…")
        case .ready(let id):
            let name = models.entry(id: id)?.name ?? id
            return ("character.cursor.ibeam", "Suggestions on · " + name)
        case .failed: return ("exclamationmark.triangle", "Model needs attention")
        }
    }

    var body: some View {
        let current = status
        HStack(spacing: 10) {
            Image(systemName: current.symbol)
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(restriction == nil ? Color.accentColor : .secondary)
                .frame(width: 34, height: 34)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 11))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("TabType").font(InterfaceFont.heading)
                Text(current.text)
                    .font(InterfaceFont.secondary).monospacedDigit().foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
            }
        }
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
