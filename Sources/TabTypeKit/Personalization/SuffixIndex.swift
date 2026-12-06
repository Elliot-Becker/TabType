import Foundation

/// What the author wrote after the same words before.
public struct RetrievalHint: Equatable, Sendable {
    public enum Origin: Equatable, Sendable {
        case unscoped, conversation, app, legacy
    }

    /// Continuation in the author's own casing, starting right after the typed
    /// text (may begin with a space, or finish a partial word).
    public var text: String
    /// Length of the typed tail that matched, in characters.
    public var matchedCharacters: Int
    /// How many past occurrences agree on this continuation's first word.
    public var support: Int
    /// Fraction of matching samples that agree on the first word.
    public var agreement: Double
    public var origin: Origin = .unscoped

    /// A long, unanimous scoped match can fill in when the model would show nothing.
    public func reliableFallback(maxWords: Int) -> String? {
        guard origin == .conversation || origin == .app, support >= 2, agreement == 1,
              matchedCharacters >= (origin == .conversation ? 18 : 22), maxWords > 0,
              !text.contains(SecretSanitizer.placeholder),
              !text.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
              let end = text.split(whereSeparator: \.isWhitespace).prefix(maxWords).last?.endIndex else { return nil }
        return String(text[..<end])
    }
}

/// Suffix array over the author's own writing. Answers "after these words, what did
/// I write before?" in microseconds, for any typed tail (mid-word included).
/// Matching is case-insensitive and whitespace-normalized; continuations come back
/// in the original casing.
public final class SuffixIndex: @unchecked Sendable {
    private let text: [UInt8]      // normalized, original casing; documents joined by 0x01
    private let lower: [UInt8]     // ASCII-lowercased copy, same length
    private let suffixes: [Int32]
    private let documentStarts: [Int]
    private static let separator: UInt8 = 0x01
    /// Comparisons look at most this many bytes; queries are shorter.
    private static let compareLength = 64

    public var isEmpty: Bool { suffixes.isEmpty }
    public var byteCount: Int { text.count }

    public init(documents: [String]) {
        var bytes: [UInt8] = []
        var starts: [Int] = []
        for doc in documents {
            let normalized = Self.normalize(doc)
            guard normalized.count >= 4 else { continue }
            starts.append(bytes.count)
            bytes += normalized
            bytes.append(Self.separator)
        }
        documentStarts = starts
        text = bytes
        lower = bytes.map(Self.asciiLower)
        let lowerCopy = lower
        // Queries start at a word boundary. Index only those positions to avoid
        // matching inside another word and to keep long writing histories cheap.
        var order = bytes.indices.filter { i in
            bytes[i] != Self.separator && bytes[i] != 0x20
                && (i == 0 || bytes[i - 1] == Self.separator || bytes[i - 1] == 0x20)
        }.map(Int32.init)
        lowerCopy.withUnsafeBufferPointer { buf in
            let n = buf.count
            order.sort { a, b in
                let ia = Int(a), ib = Int(b)
                let la = min(Self.compareLength, n - ia), lb = min(Self.compareLength, n - ib)
                let c = memcmp(buf.baseAddress! + ia, buf.baseAddress! + ib, min(la, lb))
                return c != 0 ? c < 0 : la < lb
            }
        }
        suffixes = order
    }

    /// The most common continuation after the longest matching tail of `typed`
    /// (tails start at a word boundary and are at least `minimumMatch` characters).
    public func continuation(after typed: String, minimumMatch: Int = 10, maxWords: Int = 4) -> RetrievalHint? {
        guard maxWords > 0 else { return nil }
        for pattern in patterns(after: typed, minimumMatch: minimumMatch) {
            var firstWords: [String: Int] = [:]
            var phrases: [String: (count: Int, text: String)] = [:]
            var total = 0
            for i in matches(pattern) {
                let end = Int(suffixes[i]) + pattern.count
                guard let cont = continuationText(from: end, maxWords: maxWords) else { continue }
                firstWords[firstWordKey(cont), default: 0] += 1
                let key = cont.lowercased()
                let entry = phrases[key] ?? (0, cont)
                phrases[key] = (entry.count + 1, min(entry.text, cont))
                total += 1
            }
            // Preserve the most common next word, then choose its most frequent
            // full continuation instead of the first suffix-array occurrence.
            // Lexical ties are stable across process hash seeds and input order.
            if let first = firstWords.max(by: {
                $0.value == $1.value ? $0.key > $1.key : $0.value < $1.value
            }), let best = phrases.filter({ firstWordKey($0.value.text) == first.key }).max(by: {
                $0.value.count == $1.value.count ? $0.key > $1.key : $0.value.count < $1.value.count
            }) {
                return RetrievalHint(text: best.value.text,
                    matchedCharacters: String(decoding: pattern, as: UTF8.self).count,
                    support: first.value, agreement: Double(first.value) / Double(total))
            }
        }
        return nil
    }

    /// Ranks one sample per document, in order of recency (the caller sorts the
    /// input documents), and only extends past the first word when samples agree.
    func rankedContinuation(after typed: String, minimumMatch: Int, maxWords: Int,
                            minimumSupport: Int = 1) -> RetrievalHint? {
        guard maxWords > 0 else { return nil }
        for pattern in patterns(after: typed, minimumMatch: minimumMatch) {
            var latestByDocument: [Int: (offset: Int, text: String)] = [:]
            for i in matches(pattern) {
                let start = Int(suffixes[i])
                let end = start + pattern.count
                let document = documentIndex(containing: start)
                guard end > (latestByDocument[document]?.offset ?? -1),
                      let text = continuationText(from: end, maxWords: maxWords) else { continue }
                latestByDocument[document] = (end, text)
            }
            let units = latestByDocument.map { document, match in
                Sample(document: document, text: match.text)
            }
            let groups = Dictionary(grouping: units, by: { firstWordKey($0.text) })
            guard let winners = Self.majority(in: groups.values, sampleCount: units.count) else { continue }
            let matched = String(decoding: pattern, as: UTF8.self).count
            // Short matches in chat can help with frequent phrases. A single
            // example needs more typed context before it can bias the model.
            guard winners.count >= max(minimumSupport, matched < 10 ? 2 : 1) else { continue }
            let phrase = Self.phrase(from: winners, matched: matched, maxWords: maxWords)
            return RetrievalHint(text: phrase, matchedCharacters: matched, support: winners.count,
                                 agreement: Double(winners.count) / Double(units.count))
        }
        return nil
    }

    // MARK: Internals

    private struct Sample {
        let document: Int
        let text: String
        let words: [Substring]

        init(document: Int, text: String) {
            self.document = document
            self.text = text
            words = text.split(separator: " ")
        }
    }

    private static func phrase(from winners: [Sample], matched: Int, maxWords: Int) -> String {
        if let only = winners.first, winners.count == 1 {
            let limit = matched >= 18 ? maxWords : min(2, maxWords)
            return (only.text.hasPrefix(" ") ? " " : "") + only.words.prefix(limit).joined(separator: " ")
        }
        var prefix = winners
        var wordCount = 1
        while wordCount < maxWords {
            let groups = Dictionary(grouping: prefix.filter { $0.words.count > wordCount },
                                    by: { $0.words[wordCount].lowercased() })
            guard let next = majority(in: groups.values, sampleCount: prefix.count), next.count >= 2 else { break }
            prefix = next
            wordCount += 1
        }
        // Pick casing from the newest document that used the winning phrase.
        guard let newest = prefix.max(by: { $0.document < $1.document }) else { return "" }
        return (newest.text.hasPrefix(" ") ? " " : "") + newest.words.prefix(wordCount).joined(separator: " ")
    }

    private static func majority(in groups: Dictionary<String, [Sample]>.Values, sampleCount: Int) -> [Sample]? {
        groups.first { $0.count > sampleCount / 2 }
    }

    private func patterns(after typed: String, minimumMatch: Int) -> [ArraySlice<UInt8>] {
        guard !suffixes.isEmpty else { return [] }
        let query = Self.normalize(typed).map(Self.asciiLower)
        let first = max(0, query.count - Self.compareLength)
        let last = query.count - max(1, minimumMatch)
        guard first <= last else { return [] }
        // Search the actual tail: prefix-truncating a longer match removes the
        // words immediately before the caret and suggests text already typed.
        return (first...last).compactMap { i in
            guard i == 0 || query[i - 1] == 0x20 else { return nil }
            let pattern = query[i...]
            guard String(decoding: pattern, as: UTF8.self).count >= minimumMatch else { return nil }
            return pattern
        }
    }

    private func documentIndex(containing offset: Int) -> Int {
        var low = 0
        var high = documentStarts.count
        while low < high {
            let mid = (low + high) / 2
            if documentStarts[mid] <= offset { low = mid + 1 } else { high = mid }
        }
        return low - 1
    }

    /// Suffix-array positions whose suffix starts with `pattern`.
    private func matches(_ pattern: ArraySlice<UInt8>) -> Range<Int> {
        func compare(_ s: Int) -> Int {   // suffix vs pattern, over the pattern's length
            let pos = Int(suffixes[s])
            for (k, b) in pattern.enumerated() {
                guard pos + k < lower.count else { return -1 }
                let a = lower[pos + k]
                if a != b { return a < b ? -1 : 1 }
            }
            return 0
        }
        var lo = 0, hi = suffixes.count
        while lo < hi { let mid = (lo + hi) / 2; if compare(mid) < 0 { lo = mid + 1 } else { hi = mid } }
        let first = lo
        hi = suffixes.count
        while lo < hi { let mid = (lo + hi) / 2; if compare(mid) <= 0 { lo = mid + 1 } else { hi = mid } }
        return first..<lo
    }

    private func continuationText(from start: Int, maxWords: Int) -> String? {
        var end = start
        var words = 0
        var inWord = false
        var lastWordEnd = start
        let limit = min(text.count, start + 192)
        while end < limit, text[end] != Self.separator {
            let isSpace = text[end] == 0x20
            if isSpace, inWord {
                lastWordEnd = end
                words += 1
                if words >= maxWords { break }
            }
            inWord = !isSpace
            end += 1
        }
        if end == limit, end < text.count, text[end] != 0x20, text[end] != Self.separator {
            end = lastWordEnd
        }
        guard end > start else { return nil }
        let continuation = String(decoding: text[start..<end], as: UTF8.self)
        // Do not offer a redaction marker or a string containing only whitespace.
        guard !continuation.contains(SecretSanitizer.placeholder),
              continuation.contains(where: { !$0.isWhitespace }) else { return nil }
        return continuation
    }

    private func firstWordKey(_ s: String) -> String {
        let trimmed = s.drop(while: { $0 == " " })
        let word = trimmed.prefix(while: { $0 != " " })
        return (s.hasPrefix(" ") ? " " : "") + word.lowercased()
    }

    static func normalize(_ s: String) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(s.utf8.count)
        var lastSpace = true
        for character in s.precomposedStringWithCanonicalMapping {
            if character.isWhitespace {
                if !lastSpace { out.append(0x20) }
                lastSpace = true
            } else if character != "\u{01}" {
                out += character.utf8
                lastSpace = false
            }
        }
        return out
    }

    static func asciiLower(_ b: UInt8) -> UInt8 { (b >= 65 && b <= 90) ? b + 32 : b }
}
