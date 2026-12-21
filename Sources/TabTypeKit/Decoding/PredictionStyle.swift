import Foundation

/// Confidence/phrase-length preferences, shared by the app and offline evaluator.
public enum PredictionStyle: String, Codable, CaseIterable, Sendable {
    case careful, balanced, frequent

    public var extensionThreshold: Double {
        switch self {
        case .careful: return 0.15
        case .balanced: return 0.05
        case .frequent: return 0.025
        }
    }

    public func threshold(base: Double, midword: Bool,
                          followsHint: Bool = false, hintSupport: Int = 0,
                          repeatedPhraseFactor: Double = 0.5,
                          words: [WordScore] = []) -> Double {
        // Before a new word there are many plausible guesses. Ask for more
        // evidence unless the continuation is already likely or the writer
        // has repeatedly used this phrase. Keep partial-word completion eager.
        let repeated = followsHint && hintSupport >= 2
        let supported = repeated || words.first?.matchedContext == true
            || (words.dropFirst().first?.probability ?? 0) >= 0.5
        let factor: Double
        switch self {
        case .careful: factor = midword ? 0.5 : (supported ? 1 : 1.5)
        case .balanced: factor = midword ? 0.4 : (supported ? 0.75 : 1.25)
        case .frequent: factor = midword ? 0.25 : 0.5
        }
        return base * factor * (repeated ? repeatedPhraseFactor : 1)
    }

    public static func isMidword(_ prefix: String) -> Bool {
        prefix.last.map { $0.isLetter || $0.isNumber } ?? false
    }
}

/// Finish the current thought without beginning a new sentence or skipping
/// a weak word to show later words.
public enum ScoredPhrase {
    /// A concrete word in the current prompt can support a low-confidence
    /// choice. For a phrase, require its first two words together on one line.
    /// No extra source is queried and this never bypasses the original gate.
    static func matchesContext(_ words: [WordScore], in screen: String) -> Bool {
        let query = ScreenContextSelector.tokenize(words.prefix(2).map(\.text).joined())
            .prefix(2).map { $0.text.lowercased() }
        guard let first = query.first, first.count >= 4,
              !ScreenContextSelector.stopwords.contains(first) else { return false }
        for line in screen.split(whereSeparator: \.isNewline) {
            guard line.localizedCaseInsensitiveContains(first) else { continue }
            let tokens = ScreenContextSelector.tokenize(String(line)).map { $0.text.lowercased() }
            for i in tokens.indices where tokens[i] == first {
                if tokens[i...].starts(with: query) { return true }
            }
        }
        return false
    }

    public static func prefix(_ words: [WordScore], extensionThreshold: Double) -> [WordScore] {
        guard let first = words.first else { return [] }
        var kept = [first]
        for (previous, word) in zip(words, words.dropFirst()) {
            guard word.probability >= extensionThreshold,
                  !sentenceBreak(after: previous.text, before: word.text) else { break }
            // For Balanced and Careful, each pair of *additional* words
            // should clear the extension floor together. The first word has
            // its own gate. Frequent and raw replays keep the per-word rule.
            if kept.count >= 2, extensionThreshold >= PredictionStyle.balanced.extensionThreshold,
               previous.probability * word.probability < extensionThreshold { break }
            kept.append(word)
        }
        return kept
    }

    private static let abbreviations: Set<String> = [
        "mr", "ms", "mx", "mrs", "dr", "prof", "sr", "jr", "st", "vs", "no", "fig", "dept", "approx",
        "jan", "feb", "mar", "apr", "jun", "jul", "aug", "sep", "sept", "oct", "nov", "dec"
    ]

    private static func sentenceBreak(after token: String, before next: String) -> Bool {
        let end = token.reversed().drop(while: { "\"'”’»)]}".contains($0) || $0.isWhitespace })
        guard let mark = end.first else { return false }
        if "!?。！？؟।".contains(mark) { return true }
        guard mark == ".", let start = next.first(where: { !$0.isWhitespace }),
              start.isUppercase || start.isNumber || "\"“‘".contains(start) else { return false }
        let stem = String(end.dropFirst().reversed()).trimmingCharacters(in: .whitespaces)
        // Preserve initials, dotted abbreviations, titles, dates and numbered lists.
        if stem.count == 1 && stem.first?.isUppercase == true { return false }
        if stem.contains(".") && stem.last?.isLetter == true { return false }
        if !stem.isEmpty && stem.allSatisfy(\.isNumber) { return false }
        return !abbreviations.contains(stem.lowercased())
    }
}
