import Foundation

/// Selects context in Quartz global coordinates (top-left origin), independently of Vision.
struct ScreenOCRLayout {
    struct Line {
        let text: String
        let bounds: CGRect
        let confidence: Float
    }

    /// Retain positions as indices only. The smaller prompt budget is applied
    /// later, after typing supplies a query and the screenshot is gone.
    struct Reading: Sendable {
        let text: String
        let nearestFirst: [Int]
    }

    let region: CGRect
    let ocrRegion: CGRect
    private let field: CGRect?
    private let caret: CGRect?
    private let column: CGRect?
    private let composer: Bool
    private let targetY: CGFloat

    init(window: CGRect, field rawField: CGRect?, caret rawCaret: CGRect?, caretCropped: Bool) {
        let field: CGRect? = rawField.map { $0.intersection(window) }.flatMap {
            $0.width >= 60 && $0.height >= 10 ? $0 : nil
        }
        let caret: CGRect? = rawCaret.flatMap {
            window.contains(CGPoint(x: $0.midX, y: $0.midY)) && $0.height > 0 ? $0 : nil
        }
        self.field = field
        self.caret = caret
        self.composer = field.map { $0.height <= min(200, window.height * 0.4) } ?? false
        let anchor = caret?.midY ?? field?.minY

        if caretCropped, composer, let field, field.minY - window.minY >= 44 {
            let start = max(window.minY, field.minY - 800)
            region = CGRect(x: window.minX, y: start, width: window.width, height: field.minY - start)
            targetY = field.minY
        } else if caretCropped, let anchor {
            let start = max(window.minY, anchor - 560)
            let end = min(window.maxY, anchor + 240)
            region = CGRect(x: window.minX, y: start, width: window.width, height: end - start)
            targetY = anchor
        } else {
            region = window
            targetY = window.maxY
        }

        if caretCropped, let field {
            // Keep both sides of the writing column while avoiding contact lists and tools.
            let margin = min(28, max(10, field.width * 0.05))
            column = field.insetBy(dx: -margin, dy: 0).intersection(window)
        } else if caretCropped, let caret {
            let reach = min(600, max(200, window.width * 0.35))
            column = CGRect(x: caret.midX - reach, y: window.minY, width: reach * 2, height: window.height)
                .intersection(window)
        } else {
            column = nil
        }

        // Keep a little room for glyphs crossing the column edge. A missing
        // caret AND field must never turn a focused read into full-window OCR.
        if let column {
            let padded = CGRect(x: column.minX - 28, y: region.minY,
                                width: column.width + 56, height: region.height)
            ocrRegion = region.intersection(padded)
        } else {
            ocrRegion = caretCropped ? .null : region
        }
    }

    /// Vision returns normalized bottom-left coordinates in the actual OCR image.
    static func windowBounds(visionBounds bounds: CGRect, imageRegion: CGRect) -> CGRect {
        CGRect(x: imageRegion.minX + bounds.minX * imageRegion.width,
               y: imageRegion.maxY - bounds.maxY * imageRegion.height,
               width: bounds.width * imageRegion.width, height: bounds.height * imageRegion.height)
    }

    func context(from lines: [Line], excluding draft: String, cap: Int, columnar: Bool = false) -> String? {
        reading(from: lines, excluding: draft, cap: cap, columnar: columnar)?.text
    }

    func reading(from lines: [Line], excluding draft: String, cap: Int, columnar: Bool = false) -> Reading? {
        guard cap > 0, !ocrRegion.isEmpty else { return nil }
        let draftKey = OCRCleaner.normalized(draft)
        let candidates = lines.filter { line in
            let bounds = line.bounds
            guard line.confidence >= 0.25, bounds.height >= 4, bounds.width > 0,
                  region.contains(CGPoint(x: bounds.midX, y: bounds.midY)) else { return false }
            if let column {
                let overlap = min(column.maxX, bounds.maxX) - max(column.minX, bounds.minX)
                guard overlap >= bounds.width * 0.6 else { return false }
            }
            let intersectsField = field?.intersects(bounds) ?? false
            if composer, intersectsField { return false }
            if let caret, bounds.minY <= caret.midY && caret.midY <= bounds.maxY { return false }
            if intersectsField || field == nil, draftKey.count >= 4 {
                let key = OCRCleaner.normalized(line.text)
                if key.count >= 4, draftKey.contains(key) { return false }
            }
            return true
        }
        let ordered = readingOrder(candidates, columnar: columnar)
        // Spend the budget on lines nearest the input, then restore reading order.
        var ranked: [(index: Int, text: String, distance: CGFloat)] = []
        for (index, line) in ordered.enumerated() {
            guard let text = OCRCleaner.readableLine(line.text) else { continue }
            ranked.append((index, text, distance(to: line.bounds)))
        }
        ranked.sort { lhs, rhs in
            lhs.distance == rhs.distance ? lhs.index < rhs.index : lhs.distance < rhs.distance
        }
        guard let nearest = ranked.first else { return nil }
        if nearest.text.count > cap {
            return Reading(text: OCRCleaner.clipped(nearest.text, cap: cap, takingTail: true), nearestFirst: [0])
        }
        var selected: [(index: Int, text: String, rank: Int)] = []
        var remaining = cap
        for line in ranked {
            if line.text.count <= remaining {
                selected.append((line.index, line.text, selected.count))
                remaining -= line.text.count + 1
            }
        }
        selected.sort { $0.index < $1.index }
        let nearestFirst = selected.indices.sorted { selected[$0].rank < selected[$1].rank }
        return Reading(text: selected.map(\.text).joined(separator: "\n"), nearestFirst: nearestFirst)
    }

    private func distance(to bounds: CGRect) -> CGFloat {
        let offset = bounds.midY - targetY
        return offset <= 0 ? -offset : offset * 1.3
    }

    private func readingOrder(_ lines: [Line], columnar: Bool) -> [Line] {
        if !columnar { return orderedRows(lines) }
        let byX = lines.sorted { $0.bounds.minX < $1.bounds.minX }
        var columns: [[Line]] = []
        for line in byX {
            if let first = columns.last?.first, line.bounds.minX - first.bounds.minX <= region.width * 0.15 {
                columns[columns.count - 1].append(line)
            } else {
                columns.append([line])
            }
        }
        return columns.flatMap(orderedRows)
    }

    private func orderedRows(_ lines: [Line]) -> [Line] {
        let byY = lines.sorted {
            $0.bounds.midY == $1.bounds.midY ? $0.bounds.minX < $1.bounds.minX : $0.bounds.midY < $1.bounds.midY
        }
        var rows: [[Line]] = []
        for line in byY {
            if let first = rows.last?.first,
               line.bounds.midY - first.bounds.midY <= min(line.bounds.height, first.bounds.height) * 0.55 {
                rows[rows.count - 1].append(line)
            } else {
                rows.append([line])
            }
        }

        return rows.flatMap { row -> [Line] in
            var merged: [Line] = []
            for line in row.sorted(by: { $0.bounds.minX < $1.bounds.minX }) {
                guard let previous = merged.last else {
                    merged.append(line)
                    continue
                }
                let gap = line.bounds.minX - previous.bounds.maxX
                let overlap = -gap
                if overlap >= min(line.bounds.width, previous.bounds.width) * 0.55 {
                    // Competing boxes at the same position are OCR duplicates. The same
                    // words on different rows can be real repeated messages.
                    let a = OCRCleaner.normalized(previous.text)
                    let b = OCRCleaner.normalized(line.text)
                    if (b.count > a.count && OCRCleaner.isFragment(a, of: b))
                        || (!OCRCleaner.isFragment(b, of: a) && line.confidence > previous.confidence) {
                        merged[merged.count - 1] = line
                    }
                } else if gap >= -2 && gap <= min(24, previous.bounds.height * 1.4) {
                    merged[merged.count - 1] = Line(text: previous.text + " " + line.text,
                                                    bounds: previous.bounds.union(line.bounds),
                                                    confidence: min(previous.confidence, line.confidence))
                } else {
                    merged.append(line)
                }
            }
            return merged
        }
    }
}
