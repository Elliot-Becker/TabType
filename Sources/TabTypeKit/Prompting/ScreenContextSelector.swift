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
/// Transcripts prioritize the latest turn. For screenshots, the line closest
/// to the caret can be in the middle of the page. Both keep reading order.
public enum ScreenContextSelector {
    /// Share of the budget older relevant lines may take; the rest stays newest-first.
    static let relevantShare = 0.5
    /// Characters of the typed text that supply keywords.
    static let queryWindow = 400

    /// The newest-only cut: the last `budget` characters, starting on a whole line.
    public static func newest(_ text: String, budget: Int) -> String {
        guard budget > 0 else { return "" }
        guard text.count > budget else { return text }
        let cut = text.suffix(budget)
        if text[text.index(before: cut.startIndex)] != "\n", let newline = cut.firstIndex(of: "\n") {
            return String(cut[cut.index(after: newline)...])
        }
        return String(cut)
    }

    /// - nearestFirst: OCR line indices in order of proximity to the caret.
    ///   Omit for transcripts. If redaction removed lines, discard stale indices.
    /// - fallback: the newest-only cut to return when no older line is relevant
    ///   (defaults to `newest`; the app passes its own line-based cut).
    public static func select(_ text: String, budget: Int, typedText: String, extraQuery: [String] = [],
                              nearestFirst: [Int]? = nil,
                              fallback: ((String, Int) -> String)? = nil) -> String {
        guard budget > 0 else { return "" }
        guard text.count > budget else { return text }
        let lines = text.components(separatedBy: "\n")
        let byDistance = nearestFirst.flatMap { order in
            order.count == lines.count && Set(order) == Set(lines.indices) ? order : nil
        }
        let priority = byDistance ?? Array(lines.indices.reversed())
        func render(_ indices: Set<Int>) -> String {
            indices.sorted().map { lines[$0] }.joined(separator: "\n")
        }
        var kept = Set<Int>()
        var used = 0
        for i in priority {
            let cost = lines[i].count + (kept.isEmpty ? 0 : 1)
            guard used + cost <= budget else {
                if byDistance == nil || kept.isEmpty { break }
                continue
            }
            used += cost
            kept.insert(i)
        }
        func control() -> String {
            if let first = byDistance?.first {
                return kept.isEmpty ? String(lines[first].suffix(budget)) : render(kept)
            }
            return fallback?(text, budget) ?? newest(text, budget: budget)
        }
        guard let anchor = priority.first(where: { !lines[$0].trimmingCharacters(in: .whitespaces).isEmpty }),
              kept.contains(anchor) else { return control() }
        let query = keywords(typedText: typedText, extra: extraQuery)
        guard !query.words.isEmpty || query.partial != nil else { return control() }

        // Score only dropped lines. Ties favor closer lines or newer messages.
        var scored: [(index: Int, score: Int, rank: Int)] = []
        for (rank, i) in priority.enumerated() where !kept.contains(i) {
            let line = lines[i]
            guard !line.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
            let s = score(line, query)
            if s > 0 { scored.append((i, s, rank)) }
        }
        guard !scored.isEmpty else { return control() }
        scored.sort { $0.score != $1.score ? $0.score > $1.score : $0.rank < $1.rank }
        var chosen: Set<Int> = [anchor]
        var total = lines[anchor].count
        let relevantBudget = Int(Double(budget) * relevantShare)
        var relevantUsed = 0
        for (i, _, _) in scored {
            let c = lines[i].count + 1
            guard relevantUsed + c <= relevantBudget, total + c <= budget else { continue }
            chosen.insert(i); total += c; relevantUsed += c
        }
        guard relevantUsed > 0 else { return control() }
        for i in priority where !chosen.contains(i) {
            let c = lines[i].count + 1
            guard total + c <= budget else {
                if byDistance == nil { break }
                continue
            }
            chosen.insert(i); total += c
        }
        return render(chosen)
    }

    struct Query {
        var words: [String: Int]
        /// A possible partial word or reference (e.g. gate B2 for B22).
        var partial: String?
    }

    static func keywords(typedText: String, extra: [String]) -> Query {
        let window = String(typedText.suffix(queryWindow))
        let endsMidword = window.last.map { $0.isLetter || $0.isNumber } ?? false
        let tokens = tokenize(window)
        var partial: String?
        // A cursor immediately after a word does not mean that word is
        // unfinished. Keep the exact token in the query as well as its prefix.
        if endsMidword, let last = tokens.last?.text.lowercased(), !stopwords.contains(last),
           last.count >= 3 || (last.count >= 2 && last.contains(where: \.isNumber)) {
            partial = last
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
                words[lower] = max(words[lower] ?? 0, 1)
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
            else if let p = query.partial, lower.count > p.count, lower.hasPrefix(p) { total += 2 }
        }
        return total
    }

    struct Token { var text: String; var capitalized: Bool; var sentenceStart: Bool }

    static func tokenize(_ text: String) -> [Token] {
        var tokens: [Token] = []
        var current = ""
        var afterStop = true
        func flush() {
            // Only an internal apostrophe is accepted below. Trim closing
            // quotes without allocating a CharacterSet for every screen word.
            while current.last == "'" { current.removeLast() }
            if current.hasSuffix("'s") { current.removeLast(2) }
            guard !current.isEmpty else { return }
            tokens.append(Token(text: current, capitalized: current.first?.isUppercase ?? false,
                                sentenceStart: afterStop))
            afterStop = false
            current = ""
        }
        for ch in text {
            if ch.isLetter || ch.isNumber {
                current.append(ch)
            } else if (ch == "'" || ch == "’") && !current.isEmpty {
                current.append("'")
            } else {
                flush()
                if ch == "." || ch == "!" || ch == "?" || ch == "\n" || ch == ":" { afterStop = true }
            }
        }
        flush()
        return tokens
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
