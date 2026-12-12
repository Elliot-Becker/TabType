import Foundation

/// Content-only eligibility shared by app scheduling and offline evaluation.
/// This does not replace foreground-field or permission authorization.
public enum PredictionEligibility {
    public static func shouldPredict(_ input: String) -> Bool {
        // Text in earlier paragraphs should not enable suggestions on an empty
        // line or a Markdown divider. Editors can supply CRLF as one character.
        let start = input.lastIndex(where: \.isNewline).map { input.index(after: $0) } ?? input.startIndex
        let currentLine = input[start...]
        guard currentLine.contains(where: { $0.isLetter || $0.isNumber }) else { return false }
        let lineTrimmed = currentLine.trimmingCharacters(in: .whitespaces)
        let completedWord = currentLine.last?.isWhitespace == true && !lineTrimmed.isEmpty
        guard completedWord || lineTrimmed.contains(where: { $0.isWhitespace }) || lineTrimmed.count >= 3 else { return false }
        if let last = input.last, "/@".contains(last) { return false }
        if let lastWord = currentLine.split(whereSeparator: \.isWhitespace).last {
            if lastWord.contains("://") { return false }
            let lower = lastWord.lowercased()
            if lower.hasPrefix("www.") || lower.hasPrefix("https:") || lower.hasPrefix("http:") { return false }
            // Typing an email address (content-based backstop for credential
            // fields the AX label check can't identify): "x@y" mid-word. A chat
            // @mention has nothing before the "@" and stays allowed.
            if let at = lastWord.firstIndex(of: "@"), at != lastWord.startIndex,
               lastWord.index(after: at) != lastWord.endIndex {
                return false
            }
        }
        return true
    }
}
