import Foundation

/// Replay the same fictional user actions against 2.3.1 and the current
/// SuggestionSession. The model output is held fixed to test display decisions.
/// Run eval/tools/compare-editing.sh to compile both revisions.
@main
enum CorrectionReplay {
    enum Action { case escape, undo, noEdit, switchField }

    static func main() {
        var vetoes = 0, controls = 0, vetoCount = 0, controlCount = 0
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func check(_ action: Action, _ before: String, _ shown: String, typed: String = "",
                   proposed: String, after: String = "", elapsed: TimeInterval = 4,
                   expectVisible: Bool) {
            var session = SuggestionSession()
            session.register(shown, isNew: true)
            if action == .escape {
                #if !TABTYPE_231
                session.dismiss(before: before, after: "", now: now)
                #endif
            } else {
                let accepted = session.accept(whole: true, options: .init(), now: now)!
                #if !TABTYPE_231
                session.didInsert(accepted.insert, before: before, after: "", now: now)
                if action != .noEdit { session.noteDeletion(now: now.addingTimeInterval(1)) }
                if action == .switchField { session.resetField() }
                #endif
            }
            session.clear()
            let input = before + typed
            #if TABTYPE_231
            let result = session.evaluate(proposed, requestedInput: input, currentInput: input,
                                          now: now.addingTimeInterval(elapsed))
            #else
            let result = session.evaluate(proposed, requestedInput: input, currentInput: input,
                                          afterCursor: after, now: now.addingTimeInterval(elapsed))
            #endif
            if expectVisible {
                controlCount += 1
                if result == .present { controls += 1 }
            } else {
                vetoCount += 1
                if result != .present { vetoes += 1 }
            }
        }

        // Escape, including edits that lead back to the same word.
        check(.escape, "Can you send the ", "outline today", proposed: "outline tomorrow", expectVisible: false)
        check(.escape, "It's a beau", "tiful day", typed: "ti", proposed: "ful", expectVisible: false)
        check(.escape, "On my way", " home", typed: " ", proposed: "home now", expectVisible: false)
        check(.escape, "J’adore le ", "café.", typed: "ca", proposed: "fé", expectVisible: false)
        // Backspacing part or all of a recently accepted completion.
        check(.undo, "Let's meet ", "tomorrow", proposed: "tomorrow at noon", expectVisible: false)
        check(.undo, "Please revi", "ew it", typed: "e", proposed: "w this", expectVisible: false)
        check(.undo, "I can ", "call after lunch", typed: "call after lu", proposed: "nch", expectVisible: false)
        check(.undo, "I prefer ", "green tea", typed: "green ", proposed: "tea instead", expectVisible: false)
        // Short-lived rejection must leave other words, positions and fields alone.
        check(.escape, "Can you send the ", "outline today", proposed: "notes tomorrow", expectVisible: true)
        check(.escape, "Let's go ", "home", proposed: "homeward", expectVisible: true)
        check(.escape, "We meet ", "here", proposed: "here", after: " each morning", expectVisible: true)
        check(.escape, "We meet ", "here", proposed: "here", elapsed: 45, expectVisible: true)
        check(.undo, "Please revi", "ew this", proposed: "se it", expectVisible: true)
        check(.undo, "I prefer ", "green tea", typed: "green ", proposed: "onions", expectVisible: true)
        check(.noEdit, "We need ", "water", proposed: "water soon", expectVisible: true)
        check(.switchField, "We need ", "water", proposed: "water", elapsed: 2, expectVisible: true)
        print("Rejected repeats blocked \(vetoes)/\(vetoCount), valid controls shown \(controls)/\(controlCount)")
        #if !TABTYPE_231
        precondition(vetoes == vetoCount && controls == controlCount)
        #endif
    }
}
