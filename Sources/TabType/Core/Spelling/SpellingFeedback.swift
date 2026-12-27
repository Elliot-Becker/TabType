import Foundation
import TabTypeKit

/// The word before autocorrection includes any letters accepted with Tab.
struct SpellingChange: Codable, Equatable, Sendable {
    let original: String
    let corrected: String
}

/// Short-lived, field-local proof of the exact edit that Backspace can reverse.
/// Preserve the accepted ending, punctuation and any following phrase.
struct SpellingUndo {
    let change: SpellingChange
    let trailing: String
    let left: String
    let after: String
    let caret: Int
    let created: Date
    static let lifetime: TimeInterval = 5

    var replacement: String { change.original + trailing }
    var inserted: String { change.corrected + trailing }

    func matches(before: String, after: String, selection: NSRange?, now: Date,
                 restored: Bool = false) -> Bool {
        let expected = restored ? replacement : inserted
        let offset = caret - inserted.utf16.count + expected.utf16.count
        return (0..<Self.lifetime).contains(now.timeIntervalSince(created))
            && selection == NSRange(location: offset, length: 0)
            && before.hasSuffix(left + expected) && self.after == after
    }
}

/// Only the word pair, language and exact stored scope are retained. Never
/// include a prompt, neighboring text or a raw conversation name here.
struct SpellingMemory: Codable {
    struct Entry: Codable {
        let scope: WritingScope
        let language: String
        let change: SpellingChange
        let count: Int
        let updated: Date
    }

    var entries: [Entry] = []

    mutating func reject(_ change: SpellingChange, scope: WritingScope, language: String, now: Date) {
        guard !scope.isConversation || scope.conversationID?.isEmpty == false,
              change.original.lowercased() != change.corrected.lowercased(),
              [change.original, change.corrected].allSatisfy({
                  (3...32).contains($0.count) && $0.allSatisfy(\.isLetter)
              }) else { return }
        var count = 1
        if let i = entries.firstIndex(where: {
            $0.scope == scope && $0.language == language &&
                $0.change.original.lowercased() == change.original.lowercased()
        }) {
            let old = entries.remove(at: i)
            if old.change.corrected.lowercased() == change.corrected.lowercased() {
                count = min(2, old.count + 1)
            }
        }
        entries.append(Entry(scope: scope, language: language, change: change, count: count, updated: now))
        if entries.count > 500 { entries.removeFirst(entries.count - 500) }
    }

    func preferences(scope: WritingScope, language: String, since: Date) -> SpellingPreferences {
        let matches = entries.reversed().compactMap { entry -> SpellingChange? in
            guard entry.scope == scope, entry.language == language, entry.updated >= since,
                  entry.count >= 2 else { return nil }
            return entry.change
        }
        return SpellingPreferences(changes: matches)
    }
}

struct SpellingPreferences {
    var changes: [SpellingChange] = []

    func protects(_ word: String) -> Bool {
        changes.contains { $0.original.lowercased() == word.lowercased() }
    }

    /// Adapt a suggested word, never overwrite an explicitly typed valid word.
    /// A distinctive typed prefix can also complete a learned spelling locally.
    func suggestion(before: String, raw: String?) -> String? {
        guard !changes.isEmpty else { return raw }
        let partial = String(before.reversed().prefix(while: \.isLetter).reversed())
        let text = raw ?? ""
        let spaces = text.prefix(while: { $0 == " " })
        guard !spaces.isEmpty || before.dropLast(partial.count).last?.isWhitespace != false else { return raw }
        let prefix = spaces.isEmpty ? partial : ""
        let suffix = text.dropFirst(spaces.count).prefix(while: \.isLetter)
        let predicted = prefix + suffix
        let rest = text.dropFirst(spaces.count + suffix.count)
        if !suffix.isEmpty, rest.first.map({ $0.isWhitespace || ".,!?;:".contains($0) }) ?? true,
           let pair = changes.first(where: {
               $0.corrected.lowercased() == predicted.lowercased() && $0.original.lowercased().hasPrefix(prefix.lowercased())
           }) {
            return String(spaces) + pair.original.dropFirst(prefix.count) + rest
        }
        if spaces.isEmpty, partial.count >= 3, !protects(partial) {
            let options = changes.filter { $0.original.lowercased().hasPrefix(partial.lowercased()) }
            if options.count == 1, let word = options.first?.original,
               !(partial + suffix).lowercased().hasPrefix(word.lowercased()) {
                return String(word.dropFirst(partial.count))
            }
        }
        return raw
    }
}
