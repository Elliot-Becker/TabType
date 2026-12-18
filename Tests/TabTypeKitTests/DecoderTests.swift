import XCTest
@testable import TabTypeKit

final class HealSplitTests: XCTestCase {
    func testBoundaryHealsTheSpace() {
        XCTAssertEqual(HealSplit.split("I'll take a look "), HealSplit(prompt: "I'll take a look", heal: [0x20]))
    }

    func testMidwordHealsSpacePlusPartial() {
        XCTAssertEqual(HealSplit.split("please doub"), HealSplit(prompt: "please", heal: Array(" doub".utf8)))
    }

    func testWordAtStartOfTextHasNoSpace() {
        XCTAssertEqual(HealSplit.split("Doub"), HealSplit(prompt: "", heal: Array("Doub".utf8)))
    }

    func testWordAfterNewlineKeepsNewlineInPrompt() {
        XCTAssertEqual(HealSplit.split("Hi,\nThan"), HealSplit(prompt: "Hi,\n", heal: Array("Than".utf8)))
    }

    func testNewlineEndingHasNothingToHeal() {
        XCTAssertEqual(HealSplit.split("Hi,\n"), HealSplit(prompt: "Hi,\n", heal: []))
    }

    func testPunctuationIsPartOfThePartial() {
        XCTAssertEqual(HealSplit.split("see e.g"), HealSplit(prompt: "see", heal: Array(" e.g".utf8)))
    }

    func testOverlongRunsAreNotHealed() {
        let url = "go to https://example.com/some/very/long/path"
        XCTAssertEqual(HealSplit.split(url), HealSplit(prompt: url, heal: []))
    }
}

final class VocabIndexTests: XCTestCase {
    func testBoundaryMassExcludesContinuationsAndBlockedControls() {
        let vocab = VocabIndex(
            pieces: [" next", "\n", "<eos>", "ing", " control", ""].map { Array($0.utf8) },
            blocked: [false, false, true, false, true, true],
            endOfGeneration: [false, false, true, false, false, false])
        // The large common offset exercises the scaled softmax. A reused
        // buffer can be longer than the logits for the current request.
        let values = [Float](repeating: 800, count: vocab.count)
        var scratch = [Float](repeating: 100, count: 10)
        values.withUnsafeBufferPointer { buffer in
            let scores = LogitMath.beamScores(Logits(buffer), boundaryMask: vocab.wordBoundaryMask, scratch: &scratch)
            XCTAssertEqual(exp(scores.logBoundary ?? 0), 0.5, accuracy: 0.0001)
            XCTAssertEqual(scores.normalizer, 800 + log(Float(vocab.count)), accuracy: 0.0001)
        }
    }

    func testConsistentTokensCoverBothDirections() {
        let vocab = VocabIndex(
            pieces: [" t", " th", " the", " there", " a", "the", "<eos>"].map { Array($0.utf8) },
            blocked: [false, false, false, false, false, false, true],
            endOfGeneration: [false, false, false, false, false, false, true])
        let ids = Set(vocab.tokens(consistentWith: Array(" the".utf8)[...]))
        // Inside the requirement (" t", " th") or extending it (" the", " there");
        // never a token with a different start or a blocked one.
        XCTAssertEqual(ids, [0, 1, 2, 3])
    }
}

final class CompletionDecoderTests: XCTestCase {
    private let pieces = ["<eos>", " ", " t", " th", " the", " ther", " there", "re",
                          " cat", " dog", " sat", " on", ".", "\n", "Hi", " you"]

    private func model(_ rules: [String: [String: Float]]) -> FakeModel {
        FakeModel(pieces: pieces, rules: rules)
    }

    func testBoundaryCompletesNextWordWithoutLeadingSpace() throws {
        let m = model(["Hi": [" there": 4, " the": 1]])
        let r = try XCTUnwrap(CompletionDecoder.complete("Hi ", model: m))
        XCTAssertEqual(r.text, "there")
        XCTAssertGreaterThan(r.confidence, 0.9)
    }

    func testMidwordCompletesTheTypedWord() throws {
        // Typed "Hi the": the decoder must regenerate " the" and may extend it.
        let m = model(["Hi": [" there": 4, " ther": 2, " the": 1]])
        let r = try XCTUnwrap(CompletionDecoder.complete("Hi the", model: m))
        XCTAssertEqual(r.text, "re")
    }

    func testCommonShortTokenCannotCrowdOutTheTypedWord() throws {
        let m = FakeModel(pieces: ["<eos>", " to", " ", " tomorrow", "modify", " work", "tomo"], rules: [
            "plan": [" to": 10, " ": 8, " tomorrow": 4],
            "plan to": [" work": 12, "modify": 0],
            "plan ": [" work": 14, "tomo": 0],
        ])
        let result = try XCTUnwrap(CompletionDecoder.complete("The plan tomo", model: m))
        XCTAssertEqual(result.text, "rrow")
        XCTAssertGreaterThan(result.confidence, 0.99)
        XCTAssertLessThanOrEqual(result.confidence, 1)
        XCTAssertTrue(m.liveCandidateSequences.isEmpty)
    }

    func testUnsearchedTokensStillCountAgainstPrefixConfidence() throws {
        let m = FakeModel(pieces: ["<eos>", " to", " tomato", " tomorrow", "modify", " work"], rules: [
            "plan": [" to": 10, " tomato": 4, " tomorrow": 4],
            "plan to": [" work": 14, "modify": 0],
        ])
        var options = DecoderOptions()
        options.candidates = 2
        let result = try XCTUnwrap(CompletionDecoder.complete("The plan tom", model: m, options: options))
        XCTAssertEqual(result.text, "ato")
        XCTAssertEqual(result.confidence, 0.5, accuracy: 0.001)
    }

    func testStrongMultiTokenWordStillWinsAndHintDoesNotDuplicateItsMass() throws {
        let m = FakeModel(pieces: ["<eos>", " pre", " preference", "fix", "lude"], rules: [
            "a": [" pre": 5, " preference": 4],
            "a pre": ["fix": 7, "lude": 5],
        ])
        var options = DecoderOptions()
        options.hint = Array("ix".utf8)
        let result = try XCTUnwrap(CompletionDecoder.complete("a pref", model: m, options: options))
        XCTAssertEqual(result.text, "ix")
        let prefixWeight = exp(1.0) / (1 + exp(-2.0))
        XCTAssertEqual(result.confidence, prefixWeight / (1 + prefixWeight), accuracy: 0.001)
        XCTAssertTrue(result.followsHint)
    }

    func testReplayingTheTypedPrefixDoesNotExhaustTheWordBudget() throws {
        // A byte-heavy tokenizer can take many steps to repeat a known prefix.
        // Only the final "y" needs to be predicted.
        let pieces = [" d", "e", "f", "i", "n", "i", "t", "e", "l", "y"]
        var rules: [String: [String: Float]] = [:]
        var text = "Yes,"
        for piece in pieces {
            rules[text] = [piece: 8]
            text += piece
        }
        let m = FakeModel(pieces: ["<eos>"] + Array(Set(pieces)).sorted(), rules: rules)
        var options = DecoderOptions()
        options.maxTokensPerWord = 1
        let result = try XCTUnwrap(CompletionDecoder.complete("Yes, definitel", model: m, options: options))
        XCTAssertEqual(result.text, "y")
        XCTAssertEqual(result.generatedTokens, pieces.count)
        XCTAssertTrue(m.liveCandidateSequences.isEmpty)
    }

    func testFirstWordWithoutABeginningTokenCanStillBeCompleted() throws {
        let m = FakeModel(pieces: ["<eos>", "prof", "essional"], rules: ["prof": ["essional": 8]])
        let result = try XCTUnwrap(CompletionDecoder.complete("prof", model: m))
        XCTAssertEqual(result.text, "essional")
    }

    func testOrdinaryContextNeedsOneTokenizationAndKeepsAllInputs() throws {
        let m = model(["Hi": [" there": 8]])
        m.contextLength = 4096
        let assembler = PromptAssembler(template: .base)
        let input = PromptContext(typedText: "Hi ", screenText: "Meet at noon", clipboard: "Room 2")
        let text = assembler.assemble(input)
        let result = try CompletionDecoder.complete(text, model: m, source: (assembler, input))
        XCTAssertEqual(result?.text, "there")
        XCTAssertEqual(m.tokenizations, 1)
        XCTAssertEqual(m.evaluatedPrompt, String(text.dropLast()))
    }

    func testLongMultilingualContextFitsSearchAndPreservesTemplateAndTypedWord() throws {
        let m = FakeModel(pieces: ["<eos>", " prefer"], rules: ["I": [" prefer": 8]])
        m.contextLength = 1024
        let assembler = PromptAssembler(template: .chatMLNoThink)
        let input = PromptContext(typedText: String(repeating: "🌎 ", count: 300) + "I pref",
                                  screenText: String(repeating: "你好 ", count: 450) + "Last message",
                                  clipboard: "Old clipboard text")
        let text = assembler.assemble(input)
        XCTAssertGreaterThan(text.utf8.count, m.contextLength)
        let result = try XCTUnwrap(CompletionDecoder.complete(text, model: m, source: (assembler, input)))
        XCTAssertEqual(result.text, "er")
        XCTAssertLessThanOrEqual(result.promptTokens + 4 * (5 + 8) + 9 * 3 * 8, m.contextLength)
        XCTAssertTrue(m.evaluatedPrompt.hasPrefix(ModelTemplate.chatMLNoThink.userPrefix))
        XCTAssertTrue(m.evaluatedPrompt.contains(ModelTemplate.chatMLNoThink.assistantPrefix))
        XCTAssertTrue(m.evaluatedPrompt.contains("Last message"))
        XCTAssertFalse(m.evaluatedPrompt.contains("Old clipboard text"))
        XCTAssertTrue(m.evaluatedPrompt.hasSuffix("🌎 I"))
        XCTAssertFalse(m.evaluatedPrompt.contains("�"))
    }

    func testOverBudgetBaseTranscriptKeepsTheLatestTurnAndActualSpeaker() throws {
        let m = model(["Hi": [" there": 8]])
        m.contextLength = 1024
        let assembler = PromptAssembler(template: .base)
        let messages = String(repeating: "Ren: Some earlier context\n", count: 55) + "Ren: Are you there?"
        let input = PromptContext(typedText: "Hi ", authorName: "Sam Chen", screenText: messages, isConversation: true)
        let result = try CompletionDecoder.complete(assembler.assemble(input), model: m, source: (assembler, input))
        XCTAssertEqual(result?.text, "there")
        XCTAssertTrue(m.evaluatedPrompt.hasSuffix("Ren: Are you there?\nSam: Hi"))
        XCTAssertLessThan(m.evaluatedPrompt.utf8.count, m.contextLength)
    }

    func testSupersededOversizedInputStopsBeforeEvaluatingAnyPrompt() {
        let m = model(["Hi": [" there": 8]])
        m.contextLength = 1024
        let assembler = PromptAssembler(template: .base)
        let input = PromptContext(typedText: "Hi ", screenText: String(repeating: "🌎", count: 1000))
        XCTAssertThrowsError(try CompletionDecoder.complete(assembler.assemble(input), model: m,
            source: (assembler, input), isCancelled: { m.tokenizations > 0 })) {
            XCTAssertTrue($0 is CancellationError)
        }
        XCTAssertEqual(m.evaluatedPrompt, "")
        XCTAssertTrue(m.liveCandidateSequences.isEmpty)
    }

    func testDifferentTokenizationsOfOneWordMerge() throws {
        // " there" directly, or " the" + "re": same visible word, probabilities add.
        let m = model(["Hi": [" there": 2, " the": 2], "the": ["re": 10]])
        let r = try XCTUnwrap(CompletionDecoder.complete("Hi ", model: m))
        XCTAssertEqual(r.text, "there")
        XCTAssertGreaterThan(r.confidence, 0.95)
        XCTAssertTrue(r.alternatives.isEmpty)
    }

    func testExtendsWhileNextWordsAreLikely() throws {
        let rules: [String: [String: Float]] = [
            "on": [" the": 5], "the": [" cat": 3, " dog": 2],
            "cat": [" sat": 4, ".": 1], "sat": [" on": 5],
        ]
        var options = DecoderOptions()
        options.extensionThreshold = 0.3
        options.maxWords = 4
        let r = try XCTUnwrap(CompletionDecoder.complete("on ", model: model(rules), options: options))
        XCTAssertEqual(r.text, "the cat sat on")
        XCTAssertEqual(r.words.map(\.text), ["the", " cat", " sat", " on"])

        options.extensionThreshold = 0.8   // " cat" is only ~0.73 likely
        let short = try XCTUnwrap(CompletionDecoder.complete("on ", model: model(rules), options: options))
        XCTAssertEqual(short.text, "the")
        XCTAssertTrue(short.predictedTrailingSpace)
    }

    func testClippedPhraseKeepsSpaceBeforeTheHiddenWord() throws {
        let m = FakeModel(pieces: ["<eos>", " look", " there", " here"], rules: [
            "Hi": [" look": 8], "look": [" there": 4, " here": 3],
        ])
        var options = DecoderOptions()
        options.extensionThreshold = 0.8
        let result = try XCTUnwrap(CompletionDecoder.complete("Hi ", model: m, options: options))
        XCTAssertEqual(result.text, "look")
        XCTAssertTrue(result.predictedTrailingSpace)
    }

    func testNeverOpensWithALineBreak() throws {
        let m = model(["Hey\n": ["\n": 5, "Hi": 2]])
        let r = try XCTUnwrap(CompletionDecoder.complete("Hey\n", model: m))
        XCTAssertEqual(r.text, "Hi")
    }

    func testLineBreakTokensCannotCrowdOutAValidFirstWord() throws {
        let m = FakeModel(pieces: ["<eos>", "\n", "\r\n", "\n\n", " \n", "Hello"],
                          rules: ["Hey\n": ["\n": 5, "\r\n": 5, "\n\n": 5, " \n": 5, "Hello": 4]])
        let r = try XCTUnwrap(CompletionDecoder.complete("Hey\n", model: m))
        XCTAssertEqual(r.text, "Hello")
        XCTAssertLessThan(r.confidence, 0.1, "excluded line breaks still count against confidence")
    }

    func testMalformedUTF8CannotWin() throws {
        let m = FakeModel(pieces: ["<eos>", "<broken>", " café"],
                          rules: ["Hi": ["<broken>": 5, " café": 4]],
                          rawPieces: ["<broken>": [0x20, 0xC3]])
        let r = try XCTUnwrap(CompletionDecoder.complete("Hi ", model: m))
        XCTAssertEqual(r.text, "café")
    }

    func testMultibyteWordCanSpanTokens() throws {
        let m = FakeModel(pieces: ["<eos>", "<lead>", "<tail>"],
                          rules: ["Hi": ["<lead>": 5], "Hi �": ["<tail>": 5]],
                          rawPieces: ["<lead>": [0x20, 0xC3], "<tail>": [0xA9] + Array("lan".utf8)])
        let r = try XCTUnwrap(CompletionDecoder.complete("Hi ", model: m))
        XCTAssertEqual(r.text, "élan")
    }

    func testAbandonsFirstWordThatRunsPastTokenLimit() throws {
        let m = FakeModel(pieces: ["<eos>", " abc", "123", "456", "789", " okay"], rules: [
            "Hi": [" abc": 7, " okay": 3], "abc": ["123": 8], "123": ["456": 8], "456": ["789": 8],
        ])
        var options = DecoderOptions()
        options.maxTokensPerWord = 1
        options.minFirstTokenProbability = 0.01
        let r = try XCTUnwrap(CompletionDecoder.complete("Hi ", model: m, options: options))
        XCTAssertEqual(r.text, "okay")
    }

    func testStopsAtLineBreakAndEndOfText() throws {
        let m = model(["Hi": [" there": 5], "there": ["\n": 5]])
        var options = DecoderOptions()
        options.extensionThreshold = 0
        let r = try XCTUnwrap(CompletionDecoder.complete("Hi ", model: m, options: options))
        XCTAssertEqual(r.text, "there")
        XCTAssertFalse(r.predictedTrailingSpace)
    }

    func testAlternativesAreTheRunnerUpWords() throws {
        let m = model(["the": [" cat": 3, " dog": 2.5]])
        var options = DecoderOptions()
        options.extensionThreshold = 2   // first word only
        let r = try XCTUnwrap(CompletionDecoder.complete("Hi the ", model: m, options: options))
        XCTAssertEqual(r.text, "cat")
        XCTAssertEqual(r.alternatives.first?.text, "dog")
    }

    func testCandidateSequencesAreReleased() throws {
        let m = model(["Hi": [" there": 4, " the": 3, " ther": 2]])
        _ = try CompletionDecoder.complete("Hi ", model: m)
        XCTAssertEqual(m.liveCandidateSequences, [])
    }

    func testCancellationAbortsBetweenSteps() {
        let m = model(["Hi": [" there": 4]])
        XCTAssertThrowsError(try CompletionDecoder.complete("Hi ", model: m, isCancelled: { true })) {
            XCTAssertTrue($0 is CancellationError)
        }
        XCTAssertEqual(m.liveCandidateSequences, [])
    }

    func testNothingLikelyMeansNoSuggestion() throws {
        // Only end-of-text is plausible after the prompt.
        let m = model([:])
        XCTAssertNil(try CompletionDecoder.complete("Done.\n", model: m))
    }
}

final class RetrievalHintTests: XCTestCase {
    private let pieces = ["<eos>", " cat", " dog", " d", "og", " sat", " on", " the"]

    func testHintWinsCloseCallsWithHonestConfidence() throws {
        let m = FakeModel(pieces: pieces, rules: ["the": [" cat": 3, " dog": 2.5], "dog": [" sat": 5], "cat": [" sat": 5]])
        var options = DecoderOptions()
        options.extensionThreshold = 2
        let plain = try XCTUnwrap(CompletionDecoder.complete("Hi the ", model: m, options: options))
        XCTAssertEqual(plain.text, "cat")
        XCTAssertFalse(plain.followsHint)

        options.hint = Array("dog sat".utf8)
        let hinted = try XCTUnwrap(CompletionDecoder.complete("Hi the ", model: m, options: options))
        XCTAssertEqual(hinted.text, "dog")
        XCTAssertTrue(hinted.followsHint)
        XCTAssertLessThan(hinted.confidence, 0.5, "reported confidence is the model's own, not boosted")
    }

    func testImplausibleHintIsIgnored() throws {
        let m = FakeModel(pieces: pieces, rules: ["the": [" cat": 6]])
        var options = DecoderOptions()
        options.hint = Array("dog".utf8)
        let r = try XCTUnwrap(CompletionDecoder.complete("Hi the ", model: m, options: options))
        XCTAssertEqual(r.text, "cat")
        XCTAssertFalse(r.followsHint)
    }

    func testHintIsFollowedAcrossTokens() throws {
        // " dog" isn't one token here: the hint path goes " d" + "og".
        let m = FakeModel(pieces: ["<eos>", " cat", " d", "og", " sat"],
                          rules: ["the": [" cat": 2.6, " d": 2.5], " d": ["og": 4], "og": [" sat": 5], "cat": [" sat": 5]])
        var options = DecoderOptions()
        options.extensionThreshold = 2
        options.hint = Array("dog".utf8)
        let r = try XCTUnwrap(CompletionDecoder.complete("Hi the ", model: m, options: options))
        XCTAssertEqual(r.text, "dog")
        XCTAssertTrue(r.followsHint)
        XCTAssertEqual(m.liveCandidateSequences, [])
    }

    func testHintDoesNotReplaceTheNormalPathWithTheSameOpeningToken() throws {
        let m = FakeModel(pieces: ["<eos>", " d", "esign", "og"],
                          rules: ["the": [" d": 8], "the d": ["esign": 6, "og": 1]])
        var options = DecoderOptions()
        options.hint = Array("dog".utf8)
        let r = try XCTUnwrap(CompletionDecoder.complete("Hi the ", model: m, options: options))
        XCTAssertEqual(r.text, "design")
        XCTAssertFalse(r.followsHint)
    }

    func testHintCanDivergeOnTheTokenThatFinishesReplayingThePrefix() throws {
        let m = FakeModel(pieces: ["<eos>", " pre", "fix", "fer"], rules: [
            "I": [" pre": 8], "I pre": ["fix": 4, "fer": 3.6],
        ])
        var options = DecoderOptions()
        XCTAssertEqual(try CompletionDecoder.complete("I pref", model: m)?.text, "ix")
        options.hint = Array("er".utf8)
        let result = try XCTUnwrap(CompletionDecoder.complete("I pref", model: m, options: options))
        XCTAssertEqual(result.text, "er")
        XCTAssertTrue(result.followsHint)
        XCTAssertEqual(result.confidence, 0.4013, accuracy: 0.001)
        XCTAssertEqual(result.alternatives.first?.text, "ix")
    }

    func testHistoryRespectsTheDifferenceBetweenFinishingAndStartingAWord() throws {
        let m = FakeModel(pieces: ["<eos>", " in", " into", " to"], rules: [
            "We walked": [" in": 4, " into": 3.8], "We walked in": [" to": 8],
        ])
        var options = DecoderOptions()
        options.hint = Array("to".utf8)
        let result = try XCTUnwrap(CompletionDecoder.complete("We walked in", model: m, options: options))
        XCTAssertEqual(result.text, "to")
        XCTAssertEqual(result.alternatives.first?.text, " to")
        XCTAssertTrue(result.followsHint)
    }

    func testIdenticalHintAndNormalPathsDoNotDoubleConfidence() throws {
        let m = FakeModel(pieces: ["<eos>", " d", "og", " cat"],
                          rules: ["the": [" d": 4, " cat": 4], "the d": ["og": 8]])
        var options = DecoderOptions()
        options.hint = Array("dog".utf8)
        let r = try XCTUnwrap(CompletionDecoder.complete("Hi the ", model: m, options: options))
        XCTAssertEqual(r.text, "dog")
        XCTAssertEqual(r.confidence, 0.5, accuracy: 0.01)
        XCTAssertTrue(r.followsHint)
    }

    func testHintDoesNotBoostADifferentWordThatSharesItsSpelling() throws {
        let m = FakeModel(pieces: ["<eos>", " catch", " clean"],
                          rules: ["we": [" catch": 3, " clean": 3.2]])
        var options = DecoderOptions()
        options.hint = Array("cat".utf8)
        let r = try XCTUnwrap(CompletionDecoder.complete("we ", model: m, options: options))
        XCTAssertEqual(r.text, "clean")
        XCTAssertFalse(r.followsHint)
    }

    func testForcingABoundaryChargesForTheModelUnlikelyStop() throws {
        let m = FakeModel(pieces: ["<eos>", " go", "ing", " home"],
                          rules: ["the": [" go": 6], "the go": ["ing": 6, " home": 1]])
        var options = DecoderOptions()
        options.hint = Array("go home".utf8)
        let r = try XCTUnwrap(CompletionDecoder.complete("the ", model: m, options: options))
        XCTAssertEqual(r.text, "going")
        XCTAssertFalse(r.followsHint)
    }

    func testPhraseHintFavorsTheMatchingSecondWord() throws {
        let m = FakeModel(pieces: ["<eos>", " cat", " sat", " ran"],
                          rules: ["the": [" cat": 6], "the cat": [" sat": 3, " ran": 3.3]])
        var options = DecoderOptions()
        options.maxWords = 2
        let plain = try XCTUnwrap(CompletionDecoder.complete("the ", model: m, options: options))
        XCTAssertEqual(plain.text, "cat ran")

        options.hint = Array("cat sat".utf8)
        let personalized = try XCTUnwrap(CompletionDecoder.complete("the ", model: m, options: options))
        XCTAssertEqual(personalized.text, "cat sat")
        XCTAssertEqual(personalized.confidence, plain.confidence, accuracy: 0.0001)
    }
}

final class WordsThatFitTests: XCTestCase {
    func testOffersOtherFittingWordsWithoutTheSelectedOne() throws {
        let m = FakeModel(pieces: ["<eos>", " cat", " dog", " sat", " on"],
                          rules: ["the": [" cat": 3, " dog": 2.5, " sat": 1], "cat": [" sat": 5], "dog": [" sat": 5]])
        let words = try CompletionDecoder.wordsThatFit(after: "Hi the ", excluding: "cat", model: m)
        XCTAssertEqual(words.first?.text, "dog")
        XCTAssertFalse(words.contains { $0.text.lowercased() == "cat" })
        XCTAssertEqual(m.liveCandidateSequences, [])
    }
}

final class GenerationGateTests: XCTestCase {
    func testNewerRequestInvalidatesOlder() {
        let gate = GenerationGate()
        let first = gate.next()
        XCTAssertTrue(gate.isCurrent(first))
        let second = gate.next()
        XCTAssertFalse(gate.isCurrent(first))
        XCTAssertTrue(gate.isCurrent(second))
    }

}

final class BeamSearchTests: XCTestCase {
    func testFinalWordRanksAllEndingsTogetherAcrossBeamSizes() throws {
        // "team" has 60% of the probability, but there are many ways to
        // continue it. "project" has 40% and one predictable next token.
        let endings = [" won", " agreed", " arrived", " finished", " left", " started"]
        let model = FakeModel(pieces: ["<eos>", " the", " team", " project"] + endings, rules: [
            "Ask": [" the": 8],
            "Ask the": [" team": 3, " project": 2.6],
            "team": Dictionary(uniqueKeysWithValues: endings.map { ($0, Float(8)) }),
            "project": [" started": 8],
        ])
        for size in [2, 3, 6] {
            var options = DecoderOptions()
            options.maxWords = 2
            options.beamWidth = size
            options.beamBranching = size
            let result = try XCTUnwrap(CompletionDecoder.complete("Ask ", model: model, options: options))
            XCTAssertEqual(result.text, "the team", "Beam size \(size)")
            XCTAssertEqual(result.words.last?.probability ?? 0, 0.5987, accuracy: 0.001)
            XCTAssertTrue(result.predictedTrailingSpace)
            XCTAssertTrue(model.liveCandidateSequences.isEmpty)
        }
    }

    func testFinalWordCanEndAtANewlineOrEndOfGeneration() throws {
        for strongest in ["\n", "<eos>"] {
            let model = FakeModel(pieces: ["<eos>", " the", " team", " project", " won", "\n"], rules: [
                "Ask": [" the": 8],
                "Ask the": [" team": 3, " project": 2.6],
                "team": [strongest: 8, " won": 7.9],
            ])
            var options = DecoderOptions()
            options.maxWords = 2
            let result = try XCTUnwrap(CompletionDecoder.complete("Ask ", model: model, options: options))
            XCTAssertEqual(result.text, "the team")
            XCTAssertFalse(result.predictedTrailingSpace)
        }
    }

    func testFinalWordStillNeedsARealBoundary() throws {
        // Each complete word under "team" is less probable than "project".
        // The fragment must not get credit for tokens that extend it.
        let model = FakeModel(pieces: ["<eos>", " the", " team", " project", "work", "mate", " won"], rules: [
            "Ask": [" the": 8],
            "Ask the": [" team": 3, " project": 2.6],
            "team": ["work": 5, "mate": 5, " won": 0],
        ])
        var options = DecoderOptions()
        options.maxWords = 2
        let result = try XCTUnwrap(CompletionDecoder.complete("Ask ", model: model, options: options))
        XCTAssertEqual(result.text, "the project")
    }

    func testTokenLimitKeepsOnlyFinishedWords() throws {
        let m = FakeModel(pieces: ["<eos>", " valid", " cap", "123"],
                          rules: ["Hi": [" valid": 8], "valid": [" cap": 8], "cap": ["123": 8]])
        var options = DecoderOptions()
        options.maxTokensPerWord = 1
        let r = try XCTUnwrap(CompletionDecoder.complete("Hi ", model: m, options: options))
        XCTAssertEqual(r.text, "valid")
    }

    func testWhitespaceTokensDoNotCountAsWords() throws {
        let m = FakeModel(pieces: ["<eos>", " talk", " ", " next"],
                          rules: ["Hi": [" talk": 8], "talk": [" ": 8], "talk ": [" next": 8]])
        var options = DecoderOptions()
        options.maxWords = 2
        let r = try XCTUnwrap(CompletionDecoder.complete("Hi ", model: m, options: options))
        XCTAssertEqual(r.words.map(\.text), ["talk", "  next"])
    }

    /// Searching from every first word, the beam ranks whole phrases: "look into"
    /// (≈0.45 × 1) beats "take a" (≈0.55 × 1/3) though "take" alone is likelier.
    func testBeamPrefersTheMoreProbablePhrase() throws {
        let m = FakeModel(pieces: ["<eos>", " take", " look", " a", " the", " it", " into"], rules: [
            "I will": [" take": 3.0, " look": 2.8],
            "will take": [" a": 1, " the": 1, " it": 1],
            "will look": [" into": 8],
            "look into": [" it": 8],
        ])
        var options = DecoderOptions()
        options.maxWords = 2
        options.extensionThreshold = 0
        options.beamFromBestFirstWord = false
        let r = try XCTUnwrap(CompletionDecoder.complete("I will", model: m, options: options))
        XCTAssertEqual(r.text, " look into")
        XCTAssertEqual(r.confidence, 0.45, accuracy: 0.03)
        XCTAssertEqual(r.alternatives.first?.text, " take")
        XCTAssertTrue(m.liveCandidateSequences.isEmpty, "beam sequences must be released")
    }
}
