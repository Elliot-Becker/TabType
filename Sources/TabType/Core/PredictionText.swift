enum PredictionText {
    /// A refresh may leave a visible word ending alone, never a prediction
    /// about the next word or a phrase that used earlier screen context.
    static func canKeepWordEnding(_ suggestion: String, before: String, after: String,
                                  field: ContextReader.Result) -> Bool {
        guard field.hasAccessibleText, !field.hasSelection, field.input == before, field.afterCursor == after,
              before.last?.isLetter == true, suggestion.first?.isLetter == true else { return false }
        return suggestion.drop(while: { $0.isLetter }).allSatisfy { ".,!?;:…".contains($0) }
    }

    static func splitsWord(before: String, after: String) -> Bool {
        isWordCharacter(before.last) && isWordCharacter(after.first)
    }

    /// Remove an overlap only if it covers whole words or punctuation at the caret.
    static func trimSuffixOverlap(_ suggestion: String, afterCursor: String) -> String {
        let after = afterCursor.drop(while: { $0.isWhitespace && !$0.isNewline })
        guard let first = after.first, !first.isNewline, !suggestion.isEmpty else { return suggestion }
        let rightHasSpace = after.count != afterCursor.count
        let clean = String(suggestion.reversed().drop(while: { $0.isWhitespace }).reversed())
        func removingOverlap(from candidate: String) -> String? {
            let limit = min(80, candidate.count, after.count)
            for length in stride(from: limit, through: 1, by: -1) {
                let overlap = after.prefix(length)
                guard candidate.hasSuffix(overlap) else { continue }
                let rest = candidate.dropLast(length)
                guard !isWordCharacter(rest.last) || !isWordCharacter(overlap.first),
                      !isWordCharacter(overlap.last) || !isWordCharacter(after.dropFirst(length).first) else { continue }
                return rightHasSpace ? String(rest.reversed().drop(while: { $0.isWhitespace }).reversed()) : String(rest)
            }
            return nil
        }
        if let trimmed = removingOverlap(from: clean) { return trimmed }
        // A predicted sentence ending may differ from the punctuation already
        // in the document. Keep the original "on Friday?" after "on Friday.".
        if first.isLetter || first.isNumber, let last = clean.last, ".,!?;:…".contains(last) {
            let words = clean.reversed().drop(while: { ".,!?;:…".contains($0) }).reversed()
            if let trimmed = removingOverlap(from: String(words)) { return trimmed }
        }
        return rightHasSpace ? clean : suggestion
    }

    static func insertion(_ suggestion: String, before: String, after: String) -> String {
        let text = trimSuffixOverlap(suggestion, afterCursor: after)
        // At an existing space-delimited boundary, keep the new and existing words separate.
        if before.last?.isWhitespace == true, splitsWord(before: text, after: after) { return text + " " }
        return text
    }

    /// A number key chooses the same kind of insertion as the original word.
    /// Keep its leading boundary and leave any space already in the field alone.
    static func alternative(_ word: String, visible: String?, before: String, after: String,
                            trailingSpace: Bool) -> String {
        let leading = visible?.first == " " && before.last?.isWhitespace == false ? " " : ""
        var text = insertion(leading + word, before: before, after: after)
        guard text.contains(where: { !$0.isWhitespace }) else { return "" }
        if trailingSpace, after.isEmpty, text.last?.isWhitespace == false { text += " " }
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
