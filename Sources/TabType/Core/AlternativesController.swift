import AppKit

/// A numbered list of up to four next words or synonyms. The Engine registers
/// number shortcuts only while the corresponding choices are visible.
@MainActor
final class AlternativesController {
    private let panel = CommandPreviewPanel()
    private(set) var candidates: [String] = []
    var onChange: (() -> Void)?
    private(set) var isActive = false
    private(set) var isAutomatic = false
    /// Bumped on show/hide so late async candidates can detect staleness.
    private var generation = 0

    /// Present the panel with initial candidates (deduped, capped at 4).
    func show(candidates initial: [String], caretRect: CGRect?, avoidingBubble bubble: CGRect? = nil) {
        let choices = bubble == nil ? Self.dedup(initial) : Self.automaticCandidates(initial)
        guard !choices.isEmpty, panel.showAlternatives(choices, caretRect: caretRect, avoiding: bubble)
        else { hide(); return }
        candidates = choices
        isAutomatic = bubble != nil
        isActive = true
        generation += 1
        onChange?()
    }

    static func automaticCandidates(_ initial: [String]) -> [String] {
        let choices = dedup(initial.filter { $0.contains(where: { $0.isLetter || $0.isNumber }) })
        return choices.count > 1 ? choices : []
    }

    /// Merge a late-arriving candidate (e.g. the high-temperature regeneration).
    func addCandidate(_ word: String, forGeneration gen: Int, caretRect: CGRect?) {
        guard isActive, gen == generation else { return }
        // The first real candidate replaces the "…" loading placeholder.
        candidates = Self.dedup(candidates.filter { $0 != Self.placeholder } + [word])
        guard panel.showAlternatives(candidates, caretRect: caretRect) else { hide(); return }
        onChange?()
    }

    var currentGeneration: Int { generation }

    /// The candidate for a pressed digit key (1-based), if any.
    func candidate(at index: Int) -> String? {
        guard isActive, index >= 1, index <= candidates.count,
              candidates[index - 1] != Self.placeholder else { return nil }
        return candidates[index - 1]
    }

    func hide() {
        guard isActive else { return }
        isActive = false
        isAutomatic = false
        generation += 1
        candidates = []
        panel.hide()
        onChange?()
    }

    static let placeholder = "…"

    private static func dedup(_ words: [String]) -> [String] {
        var seen = Set<String>()
        return words.compactMap { w in
            let t = w.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !t.isEmpty, seen.insert(t.lowercased()).inserted else { return nil }
            return t
        }.prefix(4).map { $0 }
    }
}
