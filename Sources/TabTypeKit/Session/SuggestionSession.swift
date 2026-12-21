import Foundation

/// The lifecycle of the ghost suggestion in one field, as a small state model with
/// a method per event. The app's `Engine` asks it what to do and performs the
/// effects (presenting, inserting, scheduling). Keeping the rules here makes them
/// testable without Accessibility or windows.
///
/// Rules it owns:
/// - type-through: typing exactly what the ghost predicts shrinks it in place;
/// - accepting by word leaves a *protected remainder* that no new prediction may
///   replace until it's used up, typed over, or cleared;
/// - a result generated for older input is never shown;
/// - a result that just repeats the text accepted a moment ago is dropped.
public struct SuggestionSession: Sendable {
    public struct Ghost: Equatable, Sendable {
        public var text: String
        /// Identity of this placement, even when a later ghost has identical text.
        public let presentationID: UInt64
        /// The un-accepted tail of a suggestion being accepted word by word.
        public var isRemainder: Bool
    }

    public struct AcceptOptions: Equatable, Sendable {
        public var includeTrailingPunctuation: Bool
        public var includeTrailingSpace: Bool
        public init(includeTrailingPunctuation: Bool = false, includeTrailingSpace: Bool = false,
                    afterCursor: String = "") {
            self.includeTrailingPunctuation = includeTrailingPunctuation
            // In the middle of a line the last space separates the accepted
            // text from an existing word. Leaving it for another Tab would join
            // the words and reserve Tab for an invisible suggestion.
            self.includeTrailingSpace = includeTrailingSpace
                || afterCursor.first?.isLetter == true || afterCursor.first?.isNumber == true
        }
    }

    /// What to do with a finished prediction.
    public enum Verdict: Equatable, Sendable {
        case present
        /// Generated for older input: drop it; `rekick` asks for a fresh prediction.
        case stale(rekick: Bool)
        /// A remainder is being accepted — don't replace it.
        case held
        /// Just regenerates what was accepted a moment ago.
        case repeatOfAccepted
        /// Tries to put back a word the writer dismissed or just deleted.
        case corrected
        case empty
    }

    public private(set) var ghost: Ghost?
    private var presentationCounter: UInt64 = 0
    private var lastAccepted: (text: String, at: Date)?

    /// One field only. No additions to saved writing, the model prompt or logs.
    /// A negative signal is useful while editing the same word, not in a later
    /// sentence that happens to contain the word.
    private struct Edit: Sendable {
        let left: String
        let right: String
        let text: String
        let at: Date

        init(before: String, after: String, text: String, at: Date) {
            left = String(before.suffix(80))
            right = String(after.prefix(80))
            self.text = String(text.prefix(160))
            self.at = at
        }

        func repeats(_ suggestion: String, before: String, after: String, now: Date) -> Bool {
            guard (0..<15).contains(now.timeIntervalSince(at)), !left.isEmpty,
                  after.prefix(80) == right,
                  let anchor = before.suffix(left.count + text.count).range(of: left, options: .backwards)
            else { return false }
            let retained = before[anchor.upperBound...]
            guard text.hasPrefix(retained), retained.count < text.count else { return false }
            // A partial backspace in "after lu|nch" and an Escape followed by
            // typing "lu" both reject "nch". Allow a different completion.
            let remaining = text.dropFirst(retained.count)
            // "in" + "to" and "in" + " to" are different edits.
            guard remaining.first?.isWhitespace == suggestion.first?.isWhitespace else { return false }
            func firstWord(_ value: Substring) -> String {
                let word = value.drop(while: \.isWhitespace).prefix { !$0.isWhitespace }
                return String(word.reversed().drop(while: { ".,!?;:…".contains($0) }).reversed()).lowercased()
            }
            let rejected = firstWord(remaining)
            return !rejected.isEmpty && rejected == firstWord(suggestion[...])
        }
    }
    private var insertion: Edit?
    private var rejected: Edit?

    public init() {}

    /// Only called for an explicit dismissal of a visible completion.
    public mutating func dismiss(before: String, after: String, now: Date = Date()) {
        if let ghost {
            rejected = Edit(before: before, after: after, text: ghost.text, at: now)
            insertion = nil
        }
        clear()
    }

    /// Record what was actually sent to the host, including insertion transforms.
    public mutating func didInsert(_ text: String, before: String, after: String, now: Date = Date()) {
        insertion = Edit(before: before, after: after, text: text, at: now)
    }

    public mutating func noteDeletion(now: Date = Date()) {
        guard let insertion else { return }
        if (0..<8).contains(now.timeIntervalSince(insertion.at)) { rejected = insertion }
        self.insertion = nil
    }

    /// Invalidate pending paints and all feedback when leaving a field. Keep
    /// the monotonic presentation counter so an old paint cannot match a new one.
    public mutating func resetField() {
        clear()
        lastAccepted = nil
        rejected = nil
        insertion = nil
    }

    public var text: String? { ghost?.text }
    public var isProtectingRemainder: Bool { ghost?.isRemainder == true }

    private mutating func nextGhost(_ text: String, isRemainder: Bool) -> Ghost {
        presentationCounter &+= 1
        return Ghost(text: text, presentationID: presentationCounter, isRemainder: isRemainder)
    }

    /// Show `text` as the ghost. A new suggestion never replaces a protected
    /// remainder (returns false); re-presenting the ghost (`isNew: false`) keeps
    /// its role.
    @discardableResult
    public mutating func register(_ text: String, isNew: Bool) -> Bool {
        if isNew {
            if isProtectingRemainder { return false }
            ghost = nextGhost(text, isRemainder: false)
        } else {
            ghost = nextGhost(text, isRemainder: ghost?.isRemainder ?? false)
        }
        return true
    }

    /// The user typed `chars`. Returns the shrunken ghost when they typed exactly its
    /// start (type-through), else clears it and returns nil.
    public mutating func typeThrough(_ chars: String) -> String? {
        if let ghost, !chars.isEmpty, ghost.text.hasPrefix(chars), ghost.text.count > chars.count {
            let rest = String(ghost.text.dropFirst(chars.count))
            if rest.contains(where: { !$0.isWhitespace }) {
                self.ghost = nextGhost(rest, isRemainder: ghost.isRemainder)
                return rest
            }
        }
        ghost = nil
        return nil
    }

    /// Accept a word (or everything). Returns the text to insert, or nil when there's
    /// no ghost. The rest stays as a protected remainder.
    public mutating func accept(whole: Bool, options: AcceptOptions, now: Date = Date()) -> (insert: String, remainder: String)? {
        guard let ghost, !ghost.text.isEmpty else { return nil }
        let (insert, remainder) = whole ? (ghost.text, "") : Self.splitFirstWord(ghost.text, options: options)
        self.ghost = remainder.isEmpty ? nil : nextGhost(remainder, isRemainder: true)
        lastAccepted = (insert, now)
        return (insert, remainder)
    }

    /// Decide what to do with a prediction made for `requestedInput` when the field
    /// now holds `currentInput`.
    public func evaluate(_ suggestion: String, requestedInput: String, currentInput: String,
                         afterCursor: String = "", onDemand: Bool = false, now: Date = Date()) -> Verdict {
        guard suggestion.contains(where: { !$0.isWhitespace }) else { return .empty }
        if requestedInput != currentInput { return .stale(rekick: !isProtectingRemainder) }
        if isProtectingRemainder { return .held }
        if onDemand { return .present }
        if rejected?.repeats(suggestion, before: currentInput, after: afterCursor, now: now) == true {
            return .corrected
        }
        if let accepted = lastAccepted, now.timeIntervalSince(accepted.at) < 3,
           suggestion.trimmingCharacters(in: .whitespaces) == accepted.text.trimmingCharacters(in: .whitespaces) {
            return .repeatOfAccepted
        }
        return .present
    }

    /// Escape, focus change, caret moved, field emptied, or any non-matching edit.
    public mutating func clear() { ghost = nil }

    // MARK: Word split

    /// First Tab-chunk of `text`: leading spaces + word (+ one space), with trailing
    /// punctuation and the space held back in the remainder unless the options keep
    /// them. "look? then" → ("look", "? then").
    public static func splitFirstWord(_ text: String, options: AcceptOptions) -> (String, String) {
        var i = text.startIndex
        while i < text.endIndex, text[i] == " " { i = text.index(after: i) }
        while i < text.endIndex, text[i] != " " { i = text.index(after: i) }
        var space = ""
        if i < text.endIndex, text[i] == " " {
            space = " "
            i = text.index(after: i)
        }
        var word = String(text[..<i])
        let rest = String(text[i...])
        if !space.isEmpty { word.removeLast() }

        var punctuation = ""
        if !options.includeTrailingPunctuation {
            while let last = word.last, last.isPunctuation || last == "?" || last == "!",
                  word.trimmingCharacters(in: .whitespaces).count > 1 {
                punctuation = String(last) + punctuation
                word.removeLast()
            }
        }
        if !punctuation.isEmpty { return (word, punctuation + space + rest) }
        if options.includeTrailingSpace { return (word + space, rest) }
        return (word, space + rest)
    }
}
