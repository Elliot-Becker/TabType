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
        // Do not bring a superseded answer back into a crowded transcript.
        // Document labels such as "Destination:" are not speakers.
        let text = nearestFirst == nil ? removingSupersededTurns(text) : text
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

        // Include near and recent matches so an older mention cannot displace
        // a more recent correction just because the older one was dropped.
        var scored: [(index: Int, score: Int, rank: Int)] = []
        for (rank, i) in priority.enumerated() where i != anchor {
            let s = score(lines[i], query, skipSpeaker: byDistance == nil)
            if s > 0 { scored.append((i, s, rank)) }
        }
        guard scored.contains(where: { !kept.contains($0.index) }) else { return control() }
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

    /// Only discard a single short statement when its author immediately
    /// restates it as an explicit correction with the same opening words.
    /// Preserve replies, different topics, and multi-sentence messages.
    static func removingSupersededTurns(_ text: String) -> String {
        guard text.range(of: "correction", options: [.caseInsensitive, .literal]) != nil else { return text }
        func message(_ line: Substring) -> (speaker: Substring, body: Substring)? {
            guard let colon = line.prefix(33).firstIndex(of: ":"), colon != line.startIndex else { return nil }
            let body = line[line.index(after: colon)...]
            guard body.first == " " else { return nil }
            return (line[..<colon], body.dropFirst())
        }
        var kept: [Substring] = []
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            defer { kept.append(line) }
            guard let previous = kept.last, let old = message(previous), let new = message(line),
                  old.speaker == new.speaker, old.body.count <= 160,
                  !old.body.dropLast().contains(where: { ".!?".contains($0) }) else { continue }
            let cue = new.body.prefix(12).lowercased()
            guard cue.hasPrefix("correction: ") || cue.hasPrefix("correction. ") else { continue }
            let first = tokenize(String(old.body)).map { $0.text.lowercased() }
            let second = tokenize(String(new.body.dropFirst(12))).map { $0.text.lowercased() }
            let shared = zip(first, second).prefix(while: { $0 == $1 })
            if shared.count >= 3, shared.contains(where: { $0.0.count >= 3 && !stopwords.contains($0.0) }) {
                kept.removeLast()
            }
        }
        return kept.joined(separator: "\n")
    }

    struct Query {
        var words: [String: Int]
        /// A possible partial word or reference (e.g. gate B2 for B22).
        var partial: String?
        let initials: Set<UInt8>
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
        var initials = Set(words.keys.compactMap { $0.utf8.first })
        if let first = partial?.utf8.first { initials.insert(first) }
        return Query(words: words, partial: partial, initials: initials)
    }

    static func score(_ line: String, _ query: Query, skipSpeaker: Bool = true) -> Int {
        var seen = Set<String>()
        var total = 0
        // Only transcripts have speaker labels. A document prefix like
        // "Destination:" can be the very keyword we're looking for.
        var body = Substring(line)
        if skipSpeaker, let colon = line.firstIndex(of: ":"), line.distance(from: line.startIndex, to: colon) <= 32,
           line[line.index(after: colon)...].hasPrefix(" ") {
            body = line[line.index(after: colon)...]
        }
        func count(_ lower: String) {
            if let weight = query.words[lower] {
                if seen.insert(lower).inserted { total += weight }
            } else if let p = query.partial, lower.count > p.count, lower.hasPrefix(p),
                      seen.insert(lower).inserted { total += 2 }
        }
        // Avoid allocating every word of a long transcript on the typing path.
        // A plain ASCII line needs only the words whose first byte could match.
        // Quotes and other scripts retain the shared Unicode tokenizer.
        let scanned = body.utf8.withContiguousStorageIfAvailable { bytes -> Bool in
            guard bytes.allSatisfy({ $0 < 128 && $0 != 39 }) else { return false }
            var start = 0
            for end in 0...bytes.count {
                if end < bytes.count {
                    let byte = bytes[end]
                    if (65...90).contains(byte) || (97...122).contains(byte) || (48...57).contains(byte) { continue }
                }
                if start < end {
                    let initial = bytes[start]
                    let lower = (65...90).contains(initial) ? initial + 32 : initial
                    if query.initials.contains(lower) {
                        count(String(decoding: bytes[start..<end], as: UTF8.self).lowercased())
                    }
                }
                start = end + 1
            }
            return true
        }
        if scanned != true {
            for token in tokenize(String(body)) { count(token.text.lowercased()) }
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
