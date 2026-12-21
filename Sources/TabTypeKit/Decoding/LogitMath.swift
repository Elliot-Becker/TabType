import Accelerate
import Foundation

/// Log-probability helpers over raw logits. Full-vocabulary passes use Accelerate
/// (vocabularies reach 262k entries); restricted passes touch only the given ids.
public enum LogitMath {
    /// log Σ exp(logit) over the whole vocabulary, skipping blocked tokens (nil:
    /// include everything, so end-of-text mass lowers every other probability).
    public static func logSumExp(_ logits: Logits, blocked: [Bool]?, scratch: inout [Float]) -> Float {
        let (peak, total) = scaledMass(logits, scratch: &scratch)
        var sum = total
        // Blocked tokens (control/EOG markers) are rare; subtract their mass.
        if let blocked {
            for i in logits.values.indices where blocked[i] { sum -= scratch[i] }
        }
        return peak + log(max(sum, .leastNormalMagnitude))
    }

    /// At the word cap, all endings of the same word have identical visible
    /// text. Sum them in the existing softmax buffer, including endings outside
    /// the beam. A token that continues the word contributes only to the total.
    static func beamScores(_ logits: Logits, boundaryMask: [Float]?, scratch: inout [Float])
        -> (normalizer: Float, logBoundary: Double?) {
        let (peak, total) = scaledMass(logits, scratch: &scratch)
        let norm = peak + log(max(total, .leastNormalMagnitude))
        guard let boundaryMask else { return (norm, nil) }
        var endings: Float = 0
        vDSP_dotpr(scratch, 1, boundaryMask, 1, &endings, vDSP_Length(logits.values.count))
        return (norm, log(min(1, Double(endings) / Double(total))))
    }

    private static func scaledMass(_ logits: Logits, scratch: inout [Float]) -> (peak: Float, total: Float) {
        let values = logits.values
        let n = values.count
        if scratch.count < n { scratch = [Float](repeating: 0, count: n) }
        var maxValue: Float = 0
        vDSP_maxv(values.baseAddress!, 1, &maxValue, vDSP_Length(n))
        // scratch = exp(values - max)
        var negMax = -maxValue
        scratch.withUnsafeMutableBufferPointer { out in
            vDSP_vsadd(values.baseAddress!, 1, &negMax, out.baseAddress!, 1, vDSP_Length(n))
            var count = Int32(n)
            vvexpf(out.baseAddress!, out.baseAddress!, &count)
        }
        var sum: Float = 0
        vDSP_sve(scratch, 1, &sum, vDSP_Length(n))
        return (maxValue, sum)
    }

    /// log Σ exp(logit) over just `ids`.
    public static func logSumExp(_ logits: Logits, over ids: [TokenID]) -> Float {
        guard !ids.isEmpty else { return -.infinity }
        var maxValue = -Float.infinity
        for id in ids { maxValue = max(maxValue, logits.values[Int(id)]) }
        var sum: Float = 0
        for id in ids { sum += exp(logits.values[Int(id)] - maxValue) }
        return maxValue + log(sum)
    }

    /// The `k` highest-logit tokens among `candidates` (or the whole unblocked
    /// vocabulary when nil), best first.
    public static func topK(_ logits: Logits, k: Int, candidates: [TokenID]?, blocked: [Bool],
                            matching: (TokenID) -> Bool = { _ in true }) -> [TokenID] {
        guard k > 0 else { return [] }
        var best: [(TokenID, Float)] = []
        best.reserveCapacity(k + 1)
        func consider(_ id: Int) {
            let v = logits.values[id]
            if best.count == k, let last = best.last, v <= last.1 { return }
            guard matching(TokenID(id)) else { return }
            let insertAt = best.firstIndex { v > $0.1 } ?? best.count
            best.insert((TokenID(id), v), at: insertAt)
            if best.count > k { best.removeLast() }
        }
        if let candidates {
            for id in candidates { consider(Int(id)) }
        } else {
            for id in 0..<logits.values.count where !blocked[id] { consider(id) }
        }
        return best.map(\.0)
    }
}
