import Foundation
import TabTypeKit

/// The suggestion engine: llama.cpp + the confidence-scored decoder. Its output is
/// the exact text to insert (the typed partial word is already healed and spacing
/// resolved).
@MainActor
final class LlamaEngine {
    let displayName = "Local model"
    let models: LlamaModelManager

    /// The most recent shown-or-gated result, for the word picker's alternatives.
    private var storedResult: TabTypeKit.CompletionResult?
    private var resultOrigin: ContentAccessPolicy.Snapshot?
    private var privacyEpoch: UInt64 = 0
    var lastResult: TabTypeKit.CompletionResult? {
        guard let resultOrigin, ContentAccessPolicy.isCurrent(resultOrigin) else { return nil }
        return storedResult
    }

    /// Recent results by exact prompt + options: re-typing, deleting back, or a
    /// repeat request for unchanged input is answered without running the model.
    private var recent = CompletionCache()

    init(models: LlamaModelManager = .shared) {
        self.models = models
    }

    var isReady: Bool { models.isLoaded }

    func cancelInFlight() { _ = models.inference.beginRequest() }

    func complete(_ request: CompletionRequest) async -> String? {
        guard let origin = ContentAccessPolicy.current() else { return nil }
        let epoch = privacyEpoch
        guard let template = models.template, var options = models.decoderOptions else { return nil }
        let style = AppPolicyStore.policy(forBundleId: origin.bundleId, host: origin.host).predictionStyle
            ?? AppSettings.shared.predictionStyle
        options.extensionThreshold = style.extensionThreshold
        let assembler = PromptAssembler(template: template, situationHeader: true)
        let input = context(for: request)
        let text = assembler.assemble(input)

        // Warm-ups only prefill the prompt into the cache.
        if request.warmUpOnly {
            try? await models.inference.warmUp(text)
            return nil
        }

        options.maxWords = max(1, request.maxWords)
        // What the author wrote after these words before, if they opted in.
        var hintSupport = 0
        var learnedHint: RetrievalHint?
        if let scope = request.writingScope, scope.bundleId == origin.bundleId,
           scope.host == origin.host, scope.conversationID == origin.conversation?.key,
           let hint = PersonalIndex.shared.hint(after: request.beforeCursor, scope: scope,
               reuse: AppSettings.shared.personalizationScope, enabled: request.learnsFromWriting) {
            options.hint = Array(hint.text.utf8)
            options.hintBonus = AppSettings.shared.personalization.bonus * hint.agreement
            if hint.agreement >= 2.0 / 3.0, hint.origin == .conversation || hint.origin == .app {
                hintSupport = hint.support
            }
            if AppSettings.shared.personalizationStrength != "gentle" {
                learnedHint = hint
            }
        }
        let cacheKey = CompletionCache.Key(modelID: models.loadedID ?? "", options: options, prompt: text)
        let start = Date()
        let result: TabTypeKit.CompletionResult
        let cached: Bool
        if let hit = recent.result(for: cacheKey) {
            _ = models.inference.beginRequest()   // still supersedes older work
            result = hit
            cached = true
        } else {
            let id = models.inference.beginRequest()
            guard let fresh = try? await models.inference.complete(text, options: options, requestID: id,
                                                                  source: (assembler, input)) else {
                return nil   // superseded by a newer keystroke, or not loaded
            }
            result = fresh
            cached = false
        }
        guard epoch == privacyEpoch, ContentAccessPolicy.isCurrent(origin) else { return nil }
        if !cached { recent.insert(result, for: cacheKey) }
        if !request.speculative {
            storedResult = result
            resultOrigin = origin
        }
        let ms = Int(Date().timeIntervalSince(start) * 1000)
        let threshold = style.threshold(base: options.showThreshold, midword: PredictionStyle.isMidword(request.beforeCursor),
            followsHint: result.followsHint, hintSupport: hintSupport,
            repeatedPhraseFactor: AppSettings.shared.personalization.repeatedPhraseBar,
            words: result.words)
        // Lookahead (speculative) results stay out of the statistics.
        let quiet = request.speculative
        if let learned = learnedHint?.preferredText(over: result, threshold: threshold,
            maxWords: options.maxWords, inConversation: origin.isConversation) {
            if !quiet { Statistics.shared.recordLatency(ms: ms) }
            return learned
        }
        guard result.confidence >= threshold else {
            if quiet { return nil }
            Log.shared.debug("prediction.decoded", count: result.promptTokens, milliseconds: ms)
            Statistics.shared.record(.belowConfidence)
            return nil
        }
        if quiet { return result.text }
        Statistics.shared.recordLatency(ms: ms)
        Log.shared.debug("prediction.decoded", count: result.promptTokens, milliseconds: ms)
        return result.text
    }

    /// Forget cached results (model or settings changed).
    func clearRecent() {
        privacyEpoch &+= 1
        storedResult = nil
        resultOrigin = nil
        recent.removeAll()
    }

    /// Words that fit in place of `word`, given the text before it — the word
    /// picker's synonyms for a selection. `base` supplies the screen/app context.
    func synonyms(for word: String, before: String, after: String, base: CompletionRequest?) async -> [String] {
        guard let template = models.template else { return [] }
        var request = base ?? CompletionRequest(beforeCursor: before, afterCursor: "", screenContext: "", maxWords: 1)
        request.beforeCursor = before
        let text = PromptAssembler(template: template, situationHeader: true).assemble(context(for: request))
        let id = models.inference.beginRequest()
        let words = (try? await models.inference.replacements(before: text, selected: word, after: after,
                                                                count: 4, requestID: id)) ?? []
        return words.map(\.text)
    }

    private func context(for request: CompletionRequest) -> PromptContext {
        var screen = request.screenContext.trimmingCharacters(in: .whitespacesAndNewlines)
        if screen.isEmpty { screen = request.documentStart.trimmingCharacters(in: .whitespacesAndNewlines) }
        screen = SecretSanitizer.sanitize(screen)
        let clipboard = SecretSanitizer.sanitize(request.clipboard)
        let instructions = request.customInstructions.trimmingCharacters(in: .whitespacesAndNewlines)
        func metadata(_ value: String) -> String? {
            value.isEmpty ? nil : SecretSanitizer.sanitize(value)
        }
        return PromptContext(
            typedText: Self.sanitizeEarlierLines(request.beforeCursor),
            appName: metadata(request.appName),
            windowTitle: metadata(request.windowTitle),
            fieldPlaceholder: metadata(request.fieldPlaceholder),
            recipient: metadata(request.recipient),
            authorName: metadata(request.authorName),
            customInstructions: instructions.isEmpty ? nil : instructions,
            screenText: screen.isEmpty ? nil : screen,
            isConversation: request.screenIsConversation,
            clipboard: clipboard.isEmpty ? nil : clipboard)
    }

    /// Scrubs secrets from earlier lines of the field but leaves the line being typed
    /// exactly as is — it's what gets continued, and token healing needs its bytes.
    static func sanitizeEarlierLines(_ text: String) -> String {
        guard let newline = text.lastIndex(of: "\n") else { return text }
        return SecretSanitizer.sanitize(String(text[...newline])) + text[text.index(after: newline)...]
    }
}
