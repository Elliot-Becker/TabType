import XCTest
@testable import TabTypeKit

/// Scripted probabilities isolate the effect of the word cap. Each possible
/// third token starts a new word, so the more probable second word should win
/// regardless of how many ways the phrase could continue.
final class CappedPhraseTests: XCTestCase {
    func testFinalWordRanksAllEndingsTogetherAcrossBeamSizes() throws {
        let endings = [" won", " agreed", " arrived", " finished", " left", " started", " grew", " changed"]
        func continuations(_ count: Int) -> [String: Float] {
            Dictionary(uniqueKeysWithValues: endings.prefix(count).map { ($0, Float(8)) })
        }
        let counts = [1, 2, 4, 8]
        let percentages = [30, 35, 40, 45, 55, 60, 65, 70]
        for size in [2, 3, 9] {
            var options = DecoderOptions()
            options.maxWords = 2
            options.beamWidth = size
            options.beamBranching = size
            var correct = 0
            for percent in percentages {
                let p = Float(percent) / 100
                for team in counts {
                    for project in counts {
                        let model = FakeModel(pieces: ["<eos>", " the", " team", " project"] + endings, rules: [
                            "Ask": [" the": 8],
                            "Ask the": [" team": log(p), " project": log(1 - p)],
                            "team": continuations(team),
                            "project": continuations(project),
                        ])
                        let result = try XCTUnwrap(CompletionDecoder.complete("Ask ", model: model, options: options))
                        if result.text == (p > 0.5 ? "the team" : "the project") { correct += 1 }
                        let selected = result.text == "the team" ? p : 1 - p
                        XCTAssertEqual(result.words.last?.probability ?? 0, Double(selected), accuracy: 0.001)
                        XCTAssertTrue(result.predictedTrailingSpace)
                        XCTAssertTrue(model.liveCandidateSequences.isEmpty)
                    }
                }
            }
            XCTAssertEqual(correct, percentages.count * counts.count * counts.count, "Beam size \(size)")
        }
    }
}
