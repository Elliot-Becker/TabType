import Foundation

/// Compare pooled history, app-level history, and the same conversation-aware
/// lookup used by TabType. App-level evaluation deliberately pools contacts.
public enum EvalHistoryScope: String, Sendable {
    case global, app, conversation, allApps, currentApp

    public var usesScopedRanking: Bool { self == .app || self == .conversation }
}

@MainActor
public final class EvalHistory {
    private enum Index {
        case global(SuffixIndex)
        case currentApp(ScopedSuffixIndex)
        case scoped(ScopedWritingIndex)
    }

    private let documents: [CorpusEntry]
    public let scope: EvalHistoryScope
    // Generated cases use positional IDs into the history corpus. Handwritten
    // held-out cases have named IDs and share one index of the training data.
    private var indexes: [Int?: Index] = [:]

    public init(documents: [CorpusEntry], scope: EvalHistoryScope) {
        self.documents = documents
        self.scope = scope
    }

    public func hint(for evalCase: EvalCase, maxWords: Int = 4) -> RetrievalHint? {
        let source = Int(evalCase.id.split(separator: "-").first ?? "")
            .flatMap { documents.indices.contains($0) ? $0 : nil }
        let index = indexes[source] ?? makeIndex(excluding: source)
        indexes[source] = index
        switch index {
        case .global(let suffixes):
            return suffixes.continuation(after: evalCase.prefix, maxWords: maxWords)
        case .currentApp(let suffixes):
            guard let app = evalCase.app else { return nil }
            return suffixes.continuation(after: evalCase.prefix, bundleId: app, scope: .currentApp)
        case .scoped(let suffixes):
            return suffixes.continuation(after: evalCase.prefix, in: writingScope(for: evalCase),
                                         maxWords: maxWords)
        }
    }

    private func makeIndex(excluding source: Int?) -> Index {
        let training = documents.enumerated().filter { $0.offset != source }.map(\.element)
        if scope == .currentApp {
            return .currentApp(ScopedSuffixIndex(documents: training.map { .init(bundleId: $0.app ?? "", text: $0.text) }))
        }
        if !scope.usesScopedRanking { return .global(SuffixIndex(documents: training.map(\.text))) }
        return .scoped(ScopedWritingIndex(documents: training.map { entry in
            .init(text: entry.text, scope: writingScope(app: entry.app, category: entry.category,
                                                       conversationID: entry.conversationID))
        }))
    }

    public func writingScope(for evalCase: EvalCase) -> WritingScope {
        writingScope(app: evalCase.app, category: evalCase.category, conversationID: evalCase.conversationID)
    }

    private func writingScope(app: String?, category: String, conversationID: String?) -> WritingScope {
        let conversation = scope == .conversation && (category == "chat" || conversationID != nil)
        return WritingScope(bundleId: app ?? "", conversationID: conversation ? conversationID : nil,
                            isConversation: conversation)
    }
}

/// Scores potential history hints independently of model ranking.
@MainActor
public final class HistoryEvalBackend: CompletionBackend {
    public var name: String { "history-\(history.scope.rawValue)" }
    public let model = "writing corpus"
    private let history: EvalHistory
    private let maxWords: Int

    public init(history: EvalHistory, maxWords: Int = 4) {
        self.history = history
        self.maxWords = maxWords
    }

    public func complete(_ evalCase: EvalCase) async throws -> String? {
        history.hint(for: evalCase, maxWords: maxWords)?.text
    }
}
