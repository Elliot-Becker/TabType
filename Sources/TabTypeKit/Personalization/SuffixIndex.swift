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
    /// Ranking can use a majority phrase. Without model confirmation, stop
    /// before the first word not shared by every matching document.
    var unanimousWords = Int.max

    /// A long, unanimous scoped match can fill in when the model would show nothing.
    public func reliableFallback(maxWords: Int) -> String? {
        let limit = min(maxWords, unanimousWords)
        guard origin == .conversation || origin == .app, support >= 2, agreement == 1,
              matchedCharacters >= (origin == .conversation ? 18 : 22), limit > 0,
              !text.contains(SecretSanitizer.placeholder),
              !text.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
              let end = text.split(whereSeparator: \.isWhitespace).prefix(limit).last?.endIndex else { return nil }
        return String(text[..<end])
    }
}

/// Suffix array over the author's own writing. Answers "after these words, what did
/// I write before?" in microseconds, for any typed tail (mid-word included).
/// Matching is case-insensitive and whitespace-normalized; continuations come back
/// in the original casing.
public final class SuffixIndex: @unchecked Sendable {
    private let text: [UInt8]      // normalized, original casing; documents joined by 0x01
    private let lower: [UInt8]     // ASCII-lowercased search copy, line breaks folded to spaces
    private let suffixes: [Int32]
    private let documents: [(start: Int, updated: Date?)]
    private static let separator: UInt8 = 0x01
    private static let lineBreak: UInt8 = 0x0A
    /// Comparisons look at most this many bytes; queries are shorter.
    private static let compareLength = 64

    public var isEmpty: Bool { suffixes.isEmpty }
    public var byteCount: Int { text.count }

    public convenience init(documents: [String]) {
        self.init(entries: documents.map { ($0, nil) })
    }

    init(entries: [(text: String, updated: Date?)]) {
        var bytes: [UInt8] = []
        var starts: [(start: Int, updated: Date?)] = []
        for entry in entries {
            let normalized = Self.normalize(entry.text)
            guard normalized.count >= 4 else { continue }
            starts.append((bytes.count, entry.updated))
            bytes += normalized
            bytes.append(Self.separator)
        }
        documents = starts
        text = bytes
        lower = bytes.map(Self.searchByte)
        let lowerCopy = lower
        // Queries start at a word boundary. Index only those positions to avoid
        // matching inside another word and to keep long writing histories cheap.
        var order = lowerCopy.indices.filter { i in
            lowerCopy[i] != Self.separator && lowerCopy[i] != 0x20
                && (i == 0 || lowerCopy[i - 1] == Self.separator || lowerCopy[i - 1] == 0x20)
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

    /// A split vote on a specific prefix must not turn into a confident result
    /// from a shorter suffix, another app, or older imported writing.
    enum RankedMatch {
        case conflict
        case candidate(RetrievalHint)

        func hint(from origin: RetrievalHint.Origin) -> RetrievalHint? {
            guard case .candidate(var hint) = self else { return nil }
            hint.origin = origin
            return hint
        }
    }

    /// Ranks one sample per document, in order of recency (the caller sorts the
    /// input documents), and only extends past the first word when samples agree.
    func rankedContinuation(after typed: String, minimumMatch: Int, maxWords: Int,
                            minimumSupport: Int = 1) -> RankedMatch? {
        guard maxWords > 0 else { return nil }
        for pattern in patterns(after: typed, minimumMatch: minimumMatch) {
            var latestByDocument: [Int: (offset: Int, text: String)] = [:]
            for spelling in Self.apostropheVariants(pattern) {
                for i in matches(spelling) {
                    let start = Int(suffixes[i])
                    let end = start + spelling.count
                    let document = documentIndex(containing: start)
                    guard end > (latestByDocument[document]?.offset ?? -1),
                          let text = continuationText(from: end, maxWords: maxWords) else { continue }
                    latestByDocument[document] = (end, text)
                }
            }
            guard !latestByDocument.isEmpty else { continue }
            let matched = String(decoding: pattern, as: UTF8.self).count
            // A generic app fallback in a chat and very short matches require
            // independent majority evidence, even after a recent change.
            let required = max(minimumSupport, matched < 10 ? 2 : 1)
            let units = latestByDocument.map { document, match in
                Sample(document: document, updated: required == 1 ? documents[document].updated : nil, text: match.text)
            }
            guard let winners = Self.winningGroup(units, at: 0) else { return .conflict }
            // Short matches in chat can help with frequent phrases. A single
            // example needs more typed context before it can bias the model.
            guard winners.count >= required else { continue }
            let phrase = Self.phrase(from: winners, matched: matched, maxWords: maxWords)
            return .candidate(RetrievalHint(text: phrase.text, matchedCharacters: matched, support: winners.count,
                                            agreement: Double(winners.count) / Double(units.count),
                                            unanimousWords: phrase.unanimousWords))
        }
        return nil
    }

    // MARK: Internals

    private struct Sample {
        let document: Int
        let updated: Date?
        let text: String
        let words: [Substring]

        init(document: Int, updated: Date?, text: String) {
            self.document = document
            self.updated = updated
            self.text = text
            words = text.split(separator: " ")
        }

        func key(at index: Int) -> String? {
            guard index < words.count else { return nil }
            return (index == 0 && text.hasPrefix(" ") ? " " : "") + words[index].lowercased()
        }
    }

    private static func phrase(from winners: [Sample], matched: Int, maxWords: Int) -> (text: String, unanimousWords: Int) {
        if let only = winners.first, winners.count == 1 {
            let limit = matched >= 18 ? maxWords : min(2, maxWords)
            return ((only.text.hasPrefix(" ") ? " " : "") + only.words.prefix(limit).joined(separator: " "), 0)
        }
        var prefix = winners
        var wordCount = 1
        var unanimousWords = 1
        while wordCount < maxWords {
            guard let next = winningGroup(prefix, at: wordCount), next.count >= 2 else { break }
            prefix = next
            wordCount += 1
            if prefix.count == winners.count { unanimousWords = wordCount }
        }
        // Pick casing from the newest document that used the winning phrase.
        guard let newest = prefix.max(by: { $0.document < $1.document }) else { return ("", 0) }
        let phrase = (newest.text.hasPrefix(" ") ? " " : "") + newest.words.prefix(wordCount).joined(separator: " ")
        return (phrase, unanimousWords)
    }

    /// A new habit can break a tie or a one-vote deficit after two independently
    /// dated uses in a row. Never inflate the support or agreement reported to
    /// the decoder. One-offs, tied timestamps and undated imports keep the vote.
    private static func winningGroup(_ samples: [Sample], at index: Int) -> [Sample]? {
        let groups = Dictionary(grouping: samples, by: { $0.key(at: index) })
        let majority = groups.first { $0.key != nil && $0.value.count > samples.count / 2 }?.value
        guard samples.count >= 4,
              let newest = samples.max(by: { $0.document < $1.document }),
              let date = newest.updated, let key = newest.key(at: index),
              let recent = groups[key], recent.count == samples.count / 2,
              let lastOther = samples.lazy.filter({ $0.key(at: index) != key }).compactMap(\.updated).max()
        else { return majority }
        let repeated = recent.contains { sample in
            guard let earlier = sample.updated else { return false }
            return lastOther < earlier && earlier < date
        }
        return repeated ? recent : majority
    }

    /// macOS can convert straight apostrophes to curly ones per app. Search
    /// both spellings before backing off, preserving the author's actual bytes.
    private static func apostropheVariants(_ pattern: ArraySlice<UInt8>) -> [ArraySlice<UInt8>] {
        guard pattern.contains(0x27) || pattern.contains(0xE2) else { return [pattern] }
        let text = String(decoding: pattern, as: UTF8.self)
        var variants = [pattern]
        for spelling in [text.replacingOccurrences(of: "'", with: "’"), text.replacingOccurrences(of: "’", with: "'")]
            where spelling != text && spelling.utf8.count <= compareLength {
            variants.append(Array(spelling.utf8)[...])
        }
        return variants
    }

    private func patterns(after typed: String, minimumMatch: Int) -> [ArraySlice<UInt8>] {
        guard !suffixes.isEmpty else { return [] }
        let query = Self.normalize(typed).map(Self.searchByte)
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
        var high = documents.count
        while low < high {
            let mid = (low + high) / 2
            if documents[mid].start <= offset { low = mid + 1 } else { high = mid }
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
        while end < limit, text[end] != Self.separator, text[end] != Self.lineBreak {
            let isSpace = text[end] == 0x20
            if isSpace, inWord {
                lastWordEnd = end
                words += 1
                if words >= maxWords { break }
            }
            inWord = !isSpace
            end += 1
        }
        if end == limit, end < text.count, text[end] != 0x20, text[end] != Self.separator, text[end] != Self.lineBreak {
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
                // Match through a line break the author already typed, but never
                // flatten a following line into a single-line suggestion.
                if character.isNewline, !out.isEmpty { out[out.count - 1] = lineBreak }
                lastSpace = true
            } else if character != "\u{01}" {
                out += character.utf8
                lastSpace = false
            }
        }
        return out
    }

    private static func searchByte(_ b: UInt8) -> UInt8 {
        if b == lineBreak { return 0x20 }
        return (b >= 65 && b <= 90) ? b + 32 : b
    }
}
