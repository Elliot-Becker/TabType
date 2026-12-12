import Foundation

/// How screen text is cut down to its character budget.
public enum ScreenSelection: String, Sendable, Equatable {
    /// Keep the newest lines (the long-standing behavior).
    case newest
    /// Keep the newest line, add older whole lines that share words with what is
    /// being typed, fill the rest with the newest lines, and restore their order.
    case relevant
}

/// Picks which whole lines of over-budget screen text reach the prompt.
///
/// Deterministic and cheap: one pass to collect keywords from the typed text, one
/// pass to score each line. When no line older than the newest-only window shares
/// a keyword, the result is exactly the newest-only selection.
public enum ScreenContextSelector {
    /// Share of the budget older relevant lines may take; the rest stays newest-first.
    static let relevantShare = 0.5
    /// Characters of the typed text that supply keywords.
    static let queryWindow = 400

    /// The newest-only cut: the last `budget` characters, starting on a whole line.
    public static func newest(_ text: String, budget: Int) -> String {
        guard text.count > budget else { return text }
        var cut = String(text.suffix(budget))
        if let newline = cut.firstIndex(of: "\n") { cut = String(cut[cut.index(after: newline)...]) }
        return cut
    }

    /// - fallback: the newest-only cut to return when no older line is relevant
    ///   (defaults to `newest`; the app passes its own line-based cut).
    public static func select(_ text: String, budget: Int, typedText: String, extraQuery: [String] = [],
                              fallback: ((String, Int) -> String)? = nil) -> String {
        let control = fallback?(text, budget) ?? newest(text, budget: budget)
        guard text.count > budget else { return control }
        let lines = text.components(separatedBy: "\n")
        // Lines the newest-only cut already keeps (it always ends with whole lines).
        var keptByControl = 0
        var used = 0
        for line in lines.reversed() {
            let cost = line.count + (keptByControl == 0 ? 0 : 1)
            guard used + cost <= budget else { break }
            used += cost
            keptByControl += 1
        }
        let firstKept = lines.count - keptByControl
        let query = keywords(typedText: typedText, extra: extraQuery)
        guard !query.words.isEmpty || query.partial != nil else { return control }

        // Score only lines the newest-only cut drops.
        var scored: [(index: Int, score: Int)] = []
        for i in 0..<firstKept {
            let line = lines[i]
            guard !line.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
            let s = score(line, query)
            if s > 0 { scored.append((i, s)) }
        }
        guard !scored.isEmpty else { return control }
        // Highest score first; newer wins ties.
        scored.sort { $0.score != $1.score ? $0.score > $1.score : $0.index > $1.index }

        var chosen = Set<Int>()
        var total = 0
        func cost(_ i: Int) -> Int { lines[i].count + (chosen.isEmpty ? 0 : 1) }
        // The newest non-empty line always stays.
        guard let newestIndex = lines.lastIndex(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }),
              lines[newestIndex].count <= budget else { return control }
        chosen.insert(newestIndex); total = lines[newestIndex].count
        let relevantBudget = Int(Double(budget) * relevantShare)
        var relevantUsed = 0
        for (i, _) in scored where !chosen.contains(i) {
            let c = cost(i)
            guard relevantUsed + c <= relevantBudget, total + c <= budget else { continue }
            chosen.insert(i); total += c; relevantUsed += c
        }
        guard relevantUsed > 0 else { return control }
        // Fill with the newest lines until the budget runs out.
        for i in stride(from: newestIndex - 1, through: 0, by: -1) where !chosen.contains(i) {
            let c = cost(i)
            guard total + c <= budget else { break }
            chosen.insert(i); total += c
        }
        return chosen.sorted().map { lines[$0] }.joined(separator: "\n")
    }

    struct Query {
        var words: [String: Int]
        /// The half-typed last word (lowercased, ≥ 3 letters), matched as a prefix.
        var partial: String?
    }

    static func keywords(typedText: String, extra: [String]) -> Query {
        let window = String(typedText.suffix(queryWindow))
        let endsMidword = !(window.last.map { $0.isWhitespace || $0.isPunctuation } ?? true)
        var tokens = tokenize(window)
        var partial: String?
        if endsMidword, let last = tokens.popLast(), last.text.count >= 3, last.text.allSatisfy(\.isLetter) {
            partial = last.text.lowercased()
        }
        var words: [String: Int] = [:]
        let recentStart = max(0, tokens.count - 12)
        for (n, token) in tokens.enumerated() {
            let lower = token.text.lowercased()
            let isNumber = token.text.contains(where: \.isNumber)
            guard isNumber || (lower.count >= 3 && !stopwords.contains(lower)) else { continue }
            var weight = n >= recentStart ? 2 : 1
            if isNumber { weight += 1 }
            if token.capitalized && !token.sentenceStart { weight += 1 }
            words[lower] = max(words[lower] ?? 0, weight)
        }
        for value in extra {
            for token in tokenize(value) {
                let lower = token.text.lowercased()
                guard lower.count >= 3, !stopwords.contains(lower) else { continue }
                words[lower] = max(words[lower] ?? 0, 2)
            }
        }
        return Query(words: words, partial: partial)
    }

    static func score(_ line: String, _ query: Query) -> Int {
        var seen = Set<String>()
        var total = 0
        // Skip a "Name:" speaker label so a name alone doesn't make a line relevant.
        var body = Substring(line)
        if let colon = line.firstIndex(of: ":"), line.distance(from: line.startIndex, to: colon) <= 32,
           line[line.index(after: colon)...].hasPrefix(" ") {
            body = line[line.index(after: colon)...]
        }
        for token in tokenize(String(body)) {
            let lower = token.text.lowercased()
            guard seen.insert(lower).inserted else { continue }
            if let w = query.words[lower] { total += w }
            if let p = query.partial, lower.count > p.count, lower.hasPrefix(p) { total += 2 }
        }
        return total
    }

    struct Token { var text: String; var capitalized: Bool; var sentenceStart: Bool }

    static func tokenize(_ text: String) -> [Token] {
        var tokens: [Token] = []
        var current = ""
        var afterStop = true
        func flush() {
            guard !current.isEmpty else { return }
            tokens.append(Token(text: current, capitalized: current.first?.isUppercase ?? false,
                                sentenceStart: afterStop))
            afterStop = false
            current = ""
        }
        for ch in text {
            if ch.isLetter || ch.isNumber || (ch == "'" && !current.isEmpty) {
                current.append(ch)
            } else {
                flush()
                if ch == "." || ch == "!" || ch == "?" || ch == "\n" || ch == ":" { afterStop = true }
            }
        }
        flush()
        return tokens.map { t in
            var t = t
            if t.text.hasSuffix("'s") { t.text.removeLast(2) }
            t.text = t.text.trimmingCharacters(in: CharacterSet(charactersIn: "'"))
            return t
        }.filter { !$0.text.isEmpty }
    }

    static let stopwords: Set<String> = [
        "the", "and", "for", "are", "but", "not", "you", "your", "all", "any", "can", "had", "her", "was",
        "one", "our", "out", "has", "him", "his", "how", "its", "may", "new", "now", "see", "two", "who",
        "did", "get", "got", "let", "say", "she", "too", "use", "way", "yes", "yeah", "that", "this", "with",
        "have", "from", "they", "will", "would", "there", "their", "what", "about", "which", "when", "make",
        "like", "time", "just", "know", "take", "into", "year", "good", "some", "could", "them", "than",
        "then", "look", "only", "come", "over", "think", "also", "back", "after", "work", "first", "well",
        "even", "want", "because", "these", "give", "most", "were", "been", "being", "here", "thanks",
        "thank", "please", "sure", "okay", "i'm", "i'll", "it's", "don't", "that's", "we're", "you're",
        "can't", "won't", "didn't", "doesn't", "let's", "should", "still", "need", "going", "really",
        "right", "where", "does", "very", "much", "more", "something", "anything", "everything", "hey",
        "again", "today", "tomorrow", "week", "day", "morning", "tonight", "great", "sounds", "send",
    ]
}
