import Foundation

enum SuggestionDisplayStyle: String, CaseIterable, Codable {
    case automatic
    case separatePreview = "separate"

    // "Inline when possible" is now the default behavior. Preserve an explicit
    // app choice even if the user's global preference is Bubble only.
    init?(rawValue: String) {
        switch rawValue {
        case "automatic", "inline": self = .automatic
        case "separate": self = .separatePreview
        default: return nil
        }
    }

    var title: String {
        switch self {
        case .automatic: return "Automatic"
        case .separatePreview: return "Bubble only"
        }
    }

    var explanation: String {
        switch self {
        case .automatic:
            return "Shows suggestions inline. If a word follows the cursor on this line, the suggestion appears in a bubble."
        case .separatePreview:
            return "Always shows suggestions in a bubble, even at the end of a line."
        }
    }
}

/// Only the current line competes with an inline suggestion. Text on later
/// lines still prevents wrapping, but should never cause an automatic bubble.
enum CaretLine: Equatable {
    case clear, word, occupied, unknown

    init(text: String, selection: NSRange) {
        let length = text.utf16.count
        guard selection.length == 0, selection.location >= 0, selection.location <= length,
              let rest = Range(NSRange(location: selection.location, length: length - selection.location),
                               in: text) else {
            self = .unknown
            return
        }
        self.init(after: text[rest])
    }

    init(after: some StringProtocol) {
        var occupied = false
        for character in after {
            if character.isNewline { break }
            if character.isLetter || character.isNumber {
                self = .word
                return
            }
            // Rich text editors can append invisible caret stops.
            if !character.isWhitespace && !character.unicodeScalars.allSatisfy({ $0.properties.generalCategory == .format }) {
                occupied = true
            }
        }
        self = occupied ? .occupied : .clear
    }
}

/// Caret lag controls how long the engine waits, never which UI it shows.
/// A missing position can only float a suggestion already eligible for a bubble.
enum SuggestionPresentation: Equatable {
    case inline, bubble, window, mirror, hidden

    static func resolve(line: CaretLine, hasCaret: Bool, hasSelection: Bool,
                        style: SuggestionDisplayStyle, mirror: Bool = false) -> Self {
        if hasSelection { return .hidden }
        if mirror { return .mirror }
        if style == .separatePreview || line == .word { return hasCaret ? .bubble : .window }
        return line == .clear && hasCaret ? .inline : .hidden
    }

    /// Try the full phrase first. Limit extra layout passes for very long
    /// predictions and never split a word or strip the insertion's leading space.
    static func showFittingPrefix(of text: String, show: (String) -> Bool) -> Bool {
        if show(text) { return true }
        let words = text.split(maxSplits: 12, whereSeparator: \.isWhitespace)
        for word in words.dropLast().reversed() {
            if show(String(text[..<word.endIndex])) { return true }
        }
        return false
    }
}
