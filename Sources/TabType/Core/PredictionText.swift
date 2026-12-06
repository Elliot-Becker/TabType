enum PredictionText {
    static func splitsWord(before: String, after: String) -> Bool {
        isWordCharacter(before.last) && isWordCharacter(after.first)
    }

    /// Remove an overlap only if it covers whole words or punctuation at the caret.
    static func trimSuffixOverlap(_ suggestion: String, afterCursor: String) -> String {
        let after = afterCursor.drop(while: { $0.isWhitespace && !$0.isNewline })
        guard let first = after.first, !first.isNewline, !suggestion.isEmpty else { return suggestion }
        let rightHasSpace = after.count != afterCursor.count
        let clean = String(suggestion.reversed().drop(while: { $0.isWhitespace }).reversed())
        let limit = min(80, clean.count, after.count)
        if limit > 0 {
            for length in stride(from: limit, through: 1, by: -1) {
                let overlap = after.prefix(length)
                guard clean.hasSuffix(overlap) else { continue }
                let rest = clean.dropLast(length)
                guard !isWordCharacter(rest.last) || !isWordCharacter(overlap.first),
                      !isWordCharacter(overlap.last) || !isWordCharacter(after.dropFirst(length).first) else { continue }
                return rightHasSpace ? String(rest.reversed().drop(while: { $0.isWhitespace }).reversed()) : String(rest)
            }
        }
        return rightHasSpace ? clean : suggestion
    }

    static func insertion(_ suggestion: String, before: String, after: String) -> String {
        let text = trimSuffixOverlap(suggestion, afterCursor: after)
        // At an existing space-delimited boundary, keep the new and existing words separate.
        if before.last?.isWhitespace == true, splitsWord(before: text, after: after) { return text + " " }
        return text
    }

    static func partialMayBeTypo(_ partial: String, input: String, screen: String) -> Bool {
        guard partial.count >= 4, partial.first?.isLowercase == true else { return false }
        let lower = partial.lowercased()
        let earlier = String(input.dropLast(partial.count)).lowercased() + "\n" + screen.lowercased()
        return !earlier.split(whereSeparator: { !$0.isLetter }).contains { $0.hasPrefix(lower) }
    }

    private static func isWordCharacter(_ character: Character?) -> Bool {
        guard let character else { return false }
        return character.isLetter || character.isNumber || character == "'" || character == "’" || character == "-"
    }
}
