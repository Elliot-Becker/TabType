import Foundation

/// Text filters shared by the OCR layout and its text-only diagnostics.
enum OCRCleaner {
    static func normalized(_ text: String) -> String {
        let canonical = text.precomposedStringWithCanonicalMapping.lowercased()
        return String(canonical.unicodeScalars.filter(CharacterSet.alphanumerics.contains))
    }

    private static let chrome: NSRegularExpression = {
        let patterns = [
            #"\d{1,2}:\d{2}(\s?[AP]M)?"#,
            #"(?:today|yesterday)( (?:at )?\d{1,2}:\d{2}(\s?[AP]M)?)?"#,
            #"(?:a few seconds|a minute|\d+\s*(?:second|minute|hour|day|week)s?) ago"#,
            #"active now|last seen .{0,30}|\d+ (?:new |unread )?messages?"#,
            #".{1,30} is typing(?:…|\.{3})|(?:seen|read|delivered) by .{1,40}"#,
            #"reply(?: reply all)? forward(?: archive)?|jump to (?:present|latest)"#,
            #"(?:type|write|send) a message(?:…|\.{3})?|start a (?:new )?(?:thread|chat)"#,
            #"open in (?:a )?new (?:window|tab)|press (?:return|enter) to send"#,
        ]
        return try! NSRegularExpression(pattern: "^(?:" + patterns.joined(separator: "|") + ")$",
                                        options: [.caseInsensitive])
    }()
    private static let unspacedScript = try! NSRegularExpression(
        pattern: #"[\p{Han}\p{Hiragana}\p{Katakana}\p{Hangul}\p{Thai}\p{Lao}\p{Khmer}\p{Myanmar}]"#)

    static func readableLine(_ line: String) -> String? {
        let text = line.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let range = NSRange(text.startIndex..., in: text)
        guard chrome.firstMatch(in: text, range: range) == nil else { return nil }
        let letters = text.filter(\.isLetter).count
        let digits = text.filter(\.isNumber).count
        let characters = text.filter { !$0.isWhitespace }.count
        guard letters >= 2, (letters + digits) * 2 >= characters else { return nil }

        let hasUnspacedScript = unspacedScript.firstMatch(in: text, range: range) != nil
        let ending = text.reversed().drop(while: { "\"'’”)]»".contains($0) }).first
        let hasPunctuation = ending.map { ".!?,;:…。！？，；：｡؟".contains($0) } == true
        let words = text.split(separator: " ")
        // Short facts like "Gate B22" and "Room 12A" are often the only
        // place a reference is shown. Keep ordinary two-word controls filtered.
        let hasReference = words.count == 2 && words[1].contains(where: \.isNumber)
            && words[1].contains(where: \.isLetter)
        return hasUnspacedScript || hasPunctuation || words.count >= 3 || hasReference ? text : nil
    }

    static func clean(_ lines: [String]) -> String {
        suppressNearDuplicates(lines.compactMap(readableLine)).joined(separator: "\n")
    }

    /// Distinct lines can have a common beginning. Remove true overlapping
    /// fragments without joining unrelated sentences that start with the same words.
    static func isFragment(_ short: String, of long: String) -> Bool {
        guard short.count >= 4 else { return false }
        if short == long { return true }
        guard short.count >= 10 else { return false }
        return long.hasPrefix(short) || long.hasSuffix(short) || (short.count * 2 >= long.count && long.contains(short))
    }

    static func suppressNearDuplicates(_ lines: [String]) -> [String] {
        let keys = lines.map(normalized)
        return lines.indices.compactMap { index in
            let repeated = keys.indices.contains { other in
                (keys[other].count > keys[index].count || (keys[other] == keys[index] && other < index))
                    && isFragment(keys[index], of: keys[other])
            }
            return repeated ? nil : lines[index]
        }
    }

    /// Preserve complete lines when the budget shrinks, including transcript speaker labels.
    static func recentLines(_ text: String, cap: Int) -> String {
        guard cap > 0 else { return "" }
        guard text.count > cap else { return text }
        var selected: [Substring] = []
        var remaining = cap
        for line in text.split(separator: "\n").reversed() {
            guard line.count <= remaining else { break }
            selected.append(line)
            remaining -= line.count + 1
        }
        if !selected.isEmpty { return selected.reversed().joined(separator: "\n") }
        let last = text.split(separator: "\n").last.map(String.init) ?? ""
        return clipped(last, cap: cap, takingTail: false)
    }

    static func clipped(_ text: String, cap: Int, takingTail: Bool) -> String {
        guard cap > 0 else { return "" }
        guard text.count > cap else { return text }
        if takingTail {
            let part = text.suffix(cap)
            guard !text[text.index(before: part.startIndex)].isWhitespace,
                  let space = part.firstIndex(where: \.isWhitespace) else { return String(part) }
            return String(part[part.index(after: space)...])
        }
        let part = text.prefix(cap)
        guard !text[part.endIndex].isWhitespace,
              let space = part.lastIndex(where: \.isWhitespace) else { return String(part) }
        return String(part[..<space])
    }
}
