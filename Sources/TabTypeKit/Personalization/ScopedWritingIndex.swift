import Foundation

/// The source of writing. A browser host is a distinct surface. A conversation
/// ID must come from a verified composer or active conversation, never a body.
public struct WritingScope: Codable, Hashable, Sendable {
    public let bundleId: String
    public let host: String?
    public let conversationID: String?
    public let isConversation: Bool

    public init(bundleId: String, host: String? = nil, conversationID: String? = nil, isConversation: Bool = false) {
        self.bundleId = bundleId
        self.host = host?.lowercased()
        self.conversationID = conversationID
        self.isConversation = isConversation || conversationID != nil
    }

    fileprivate var app: WritingScope { WritingScope(bundleId: bundleId, host: host) }
}

/// Searches the user's own writing with the current conversation preferred, then
/// the current app or site. A person's writing never becomes somebody else's hint.
public final class ScopedWritingIndex: Sendable {
    public struct Document: Sendable {
        let text: String
        let scope: WritingScope
        let updated: Date?
        let isLegacy: Bool
        let allowsCrossAppReuse: Bool

        public init(text: String, scope: WritingScope, updated: Date? = nil, isLegacy: Bool = false,
                    allowsCrossAppReuse: Bool = false) {
            self.text = text
            self.scope = scope
            self.updated = updated
            self.isLegacy = isLegacy
            self.allowsCrossAppReuse = allowsCrossAppReuse
        }
    }

    private let current: [WritingScope: SuffixIndex]
    private let legacy: [WritingScope: SuffixIndex]
    private let shared: SuffixIndex
    public let byteCount: Int
    public var isEmpty: Bool { byteCount == 0 }

    public init(documents: [Document]) {
        var current: [WritingScope: [(text: String, updated: Date?)]] = [:]
        var legacy: [WritingScope: [String]] = [:]
        var shared: [String] = []
        // Stable input order breaks a timestamp tie, including synthetic inputs
        // and old imports that lacked timestamps at the source.
        let ordered = documents.enumerated().sorted { a, b in
            let old = a.element.updated ?? .distantPast
            let new = b.element.updated ?? .distantPast
            return old == new ? a.offset < b.offset : old < new
        }
        for (_, document) in ordered {
            let scope = document.scope
            if document.isLegacy {
                guard !scope.isConversation, scope.conversationID == nil else { continue }
                legacy[scope, default: []].append(document.text)
            } else if scope.conversationID != nil || !scope.isConversation {
                current[scope, default: []].append((document.text, document.updated))
            }
            if document.allowsCrossAppReuse, !scope.isConversation, scope.conversationID == nil, scope.bundleId != "imported" {
                shared.append(document.text)
            }
        }
        self.current = current.mapValues { SuffixIndex(entries: $0) }
        self.legacy = legacy.mapValues { SuffixIndex(documents: $0) }
        self.shared = SuffixIndex(documents: shared)
        byteCount = self.current.values.reduce(0) { $0 + $1.byteCount }
            + self.legacy.values.reduce(0) { $0 + $1.byteCount } + self.shared.byteCount
    }

    public func continuation(after typed: String, in scope: WritingScope, minimumMatch: Int? = nil,
                             maxWords: Int = 4, reuse: PersonalizationScope = .currentApp) -> RetrievalHint? {
        if scope.conversationID != nil {
            // Repeated, short greetings and conversational phrases can carry
            // useful evidence with less text than a general-purpose app match.
            if let match = current[scope]?.rankedContinuation(after: typed, minimumMatch: minimumMatch ?? 7, maxWords: maxWords) {
                return match.hint(from: .conversation)
            }
        }
        let appMinimum = minimumMatch ?? 10
        let isConversation = scope.isConversation || scope.conversationID != nil
        if let match = current[scope.app]?.rankedContinuation(after: typed, minimumMatch: appMinimum,
                                                              maxWords: isConversation ? min(2, maxWords) : maxWords,
                                                              minimumSupport: isConversation ? 2 : 1) {
            return match.hint(from: .app)
        }
        // Pre-upgrade writing has no verified recipient. Its app and website
        // provenance can still be used on the same non-conversation surface.
        guard !isConversation else { return nil }
        if let match = legacy[scope.app]?.rankedContinuation(after: typed, minimumMatch: appMinimum, maxWords: maxWords) {
            return match.hint(from: .legacy)
        }
        guard reuse == .allApps else { return nil }
        if let match = shared.rankedContinuation(after: typed, minimumMatch: appMinimum, maxWords: maxWords) {
            return match.hint(from: .unscoped)
        }
        // The old anonymous snippets have no app identity. Only reuse one word
        // from them with a distinctive tail and repeated agreeing examples.
        let imported = WritingScope(bundleId: "imported")
        return legacy[imported]?.rankedContinuation(after: typed, minimumMatch: max(20, appMinimum),
                                                     maxWords: min(1, maxWords), minimumSupport: 2)?.hint(from: .legacy)
    }
}
