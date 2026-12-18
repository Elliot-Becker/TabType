import Foundation

extension RetrievalHint {
    /// A repeated phrase can fill a gap below the gate. To replace a visible
    /// prediction, require a multiword match in this exact scope and a model
    /// that is unsure at the first disagreement. Compare after any shared
    /// words so an obvious partial-word completion doesn't decide the phrase.
    public func preferredText(over model: CompletionResult, threshold: Double,
                              maxWords: Int, inConversation: Bool) -> String? {
        // Ungated evaluation runs need the original scores for replay.
        guard threshold > 0, let learned = reliableFallback(maxWords: maxWords) else { return nil }
        if model.confidence < threshold { return learned }
        guard origin == (inConversation ? .conversation : .app),
              model.words.first?.matchedContext != true else { return nil }
        let words = learned.split(whereSeparator: \.isWhitespace)
        guard words.count >= 2 else { return nil }
        for (word, prediction) in zip(words, model.words) {
            let predicted = prediction.text.trimmingCharacters(in: .whitespaces)
            if word.lowercased() != predicted.lowercased() {
                return prediction.probability < 0.5 ? learned : nil
            }
        }
        // Don't rewrite or expand a model completion that already agrees.
        return nil
    }
}
