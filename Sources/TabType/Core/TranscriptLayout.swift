import Foundation

/// Geometry and text assembly shared by the AX traversal and its replay tests.
enum TranscriptLayout {
    struct Line {
        let text: String
        let frame: CGRect
    }

    /// A chat's visible message column ends at the top of its composer. There
    /// is no safe whole-window fallback when we cannot locate that column.
    static func region(window: CGRect?, composer: CGRect?) -> CGRect? {
        guard let window, let composer, window.width > 0, window.height > 0,
              composer.width >= 80, composer.height > 0,
              window.insetBy(dx: -4, dy: -4).contains(CGPoint(x: composer.midX, y: composer.midY)),
              composer.minY > window.minY + 30 else { return nil }
        let column = CGRect(x: composer.minX - 20, y: window.minY,
                            width: composer.width + 40, height: composer.minY - window.minY)
        return window.intersection(column)
    }

    static func visible(_ frame: CGRect, in region: CGRect) -> Bool {
        frame.width > 0 && frame.height > 0 && frame.maxX > region.minX + 2 && frame.minX < region.maxX - 2
            && frame.minY >= region.minY - 2 && frame.maxY <= region.maxY + 2
    }

    private static let chrome: Set<String> = [
        "search", "find", "messages", "message", "new message", "new messages", "thread", "threads",
        "reply", "reply…", "reply...", "send", "send message", "type a message", "jump to present",
        "more actions", "add reaction", "start a thread", "add attachment", "show details",
        "open in new window", "unread messages", "no messages", "no messages yet", "no replies yet",
    ]

    static func text(_ raw: String) -> String? {
        let text = TranscriptNormalizer.normalize(raw)
        guard !text.isEmpty, !chrome.contains(text.lowercased()),
              !isUIAnnouncement(text),
              text.unicodeScalars.contains(where: {
                  CharacterSet.alphanumerics.contains($0) || $0.properties.isEmojiPresentation
              }) else { return nil }
        return text
    }

    /// Screen reader announcements can sound like prose. Restrict the filter to
    /// recognizable UI narration so messages with incident/commit IDs survive.
    static func isUIAnnouncement(_ text: String) -> Bool {
        let line = text.lowercased()
        return line.hasPrefix("draggable item ") && (line.contains("droppable area") || line.contains("was picked up"))
    }

    static func assemble(lines: [Line], budget: Int) -> String? {
        guard budget > 0 else { return nil }
        let ordered = lines.sorted { lhs, rhs in
            if lhs.frame.midY != rhs.frame.midY { return lhs.frame.midY < rhs.frame.midY }
            return lhs.frame.minX < rhs.frame.minX
        }
        var output: [Line] = []
        var seen: [String: [CGRect]] = [:]
        for line in ordered {
            guard let clean = text(line.text) else { continue }
            // Multiple AX wrappers may expose the same string at one location.
            // Keep the same reply when it appears on two distinct message rows.
            if seen[clean, default: []].contains(where: {
                abs($0.midY - line.frame.midY) <= 3 && abs($0.minX - line.frame.minX) <= 3
            }) { continue }
            seen[clean, default: []].append(line.frame)
            output.append(Line(text: clean, frame: line.frame))
        }
        guard let last = output.last, output.count > 1 || usefulAlone(last.text) else { return nil }

        var recent: [String] = []
        var remaining = budget
        for line in output.reversed() {
            if line.text.count > remaining {
                if recent.isEmpty { recent.append(String(line.text.suffix(remaining))) }
                break
            }
            recent.append(line.text)
            remaining -= line.text.count + 1
            if remaining <= 0 { break }
        }
        return recent.reversed().joined(separator: "\n")
    }

    private static func usefulAlone(_ text: String) -> Bool {
        let words = text.split(whereSeparator: \.isWhitespace)
        if words.count >= 2 || text.contains(where: { ".!?。！？…".contains($0) }) { return true }
        // Short replies and no-space scripts still carry useful context.
        return ["yes", "no", "ok", "okay", "thanks", "sure", "hello", "hi", "hey"].contains(text.lowercased())
            || text.unicodeScalars.contains { $0.properties.isEmojiPresentation }
            || text.unicodeScalars.filter { !$0.isASCII && CharacterSet.letters.contains($0) }.count >= 3
    }
}
