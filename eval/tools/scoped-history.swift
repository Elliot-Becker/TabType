// Replay learned hints and the optional direct fallback without a model or private data.
// From the candidate checkout, set kit to each revision's Sources/TabTypeKit in turn.
// swiftc -O "$kit"/Personalization/*.swift "$kit"/Context/SecretSanitizer.swift \
//     eval/tools/scoped-history.swift -o /tmp/scoped-history
// /tmp/scoped-history
import Foundation

private struct Source: Decodable {
    var app: String?
    var host: String?
    var conversationID: String?
    var category: String?
    var text: String
    var legacy: Bool?
    var shared: Bool?
}

private struct Query: Decodable {
    var id: String
    var app: String
    var host: String?
    var conversationID: String?
    var category: String?
    var prefix: String
    var truth: String
    var history: [Source]?
    var allApps: Bool?

    func lookup(corpus: [Source]) -> RetrievalHint? {
        let target = WritingScope(bundleId: app, host: host, conversationID: conversationID,
                                  isConversation: category == "chat")
        // Numeric IDs are cuts of the corpus. Never retrieve the document being tested.
        let excluded = Int(id.prefix { $0 != "-" })
        let training = (history ?? corpus).enumerated().compactMap { i, source -> ScopedWritingIndex.Document? in
            guard i != excluded else { return nil }
            let scope = source.app.map { WritingScope(bundleId: $0, host: source.host,
                                                       conversationID: source.conversationID,
                                                       isConversation: source.category == "chat") } ?? target
            // Only the purpose-built histories have known chronological order.
            let updated = history == nil ? nil : Date(timeIntervalSince1970: Double(i) * 86_400)
            return .init(text: source.text, scope: scope, updated: updated, isLegacy: source.legacy ?? false,
                         allowsCrossAppReuse: source.shared ?? false)
        }
        return ScopedWritingIndex(documents: training).continuation(after: prefix, in: target,
                                                                    reuse: allApps == true ? .allApps : .currentApp)
    }
}

private struct Counts {
    var correctFirst = 0
    var wrongFirst = 0
    var fullyRight = 0
    var quiet = 0

    mutating func record(_ suggestion: String?, truth: String) {
        guard let suggestion, let word = suggestion.split(whereSeparator: \.isWhitespace).first else {
            if truth.isEmpty { quiet += 1 }
            return
        }
        // Preserve the leading space of a Tab chunk, just as EvalScorer does.
        if truth.hasPrefix(suggestion[..<word.endIndex]) { correctFirst += 1 } else { wrongFirst += 1 }
        if truth.hasPrefix(suggestion) { fullyRight += 1 }
    }
}

@main
private enum Replay {
    static func rows<T: Decodable>(_ file: String) throws -> [T] {
        try String(contentsOfFile: file, encoding: .utf8).split(separator: "\n").map {
            try JSONDecoder().decode(T.self, from: Data($0.utf8))
        }
    }

    static func main() throws {
        for name in ["scoped-writing-v1", "personal-synthetic", "scoped-history-v2"] {
            let cases: [Query] = try rows("eval/cases/\(name).jsonl")
            let corpus: [Source] = name == "scoped-history-v2" ? [] : try rows("eval/corpus/\(name).jsonl")
            var hints = Counts()
            var fallback = Counts()
            for query in cases {
                let hint = query.lookup(corpus: corpus)
                let direct = hint?.reliableFallback(maxWords: 4)
                hints.record(hint?.text, truth: query.truth)
                fallback.record(direct, truth: query.truth)
                if CommandLine.arguments.contains("--details") {
                    print(query.id, hint?.text ?? "–", direct ?? "–", separator: "\t")
                }
            }
            print(name, "cases", cases.count, "requiring silence", cases.filter { $0.truth.isEmpty }.count)
            print("  hints   ", hints)
            print("  fallback", fallback)
        }
    }
}
