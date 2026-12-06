import AppKit
import ApplicationServices

/// AXUIElement is a thread-safe CF type without a Sendable annotation.
struct AXElementBox: @unchecked Sendable {
    let element: AXUIElement
}

enum TranscriptExtractor {
    nonisolated private static let viewportRoles: Set<String> = [
        "AXScrollArea", "AXList", "AXTable", "AXOutline", "AXWebArea",
    ]
    nonisolated private static let chromeRoles: Set<String> = [
        "AXToolbar", "AXMenuBar", "AXMenu", "AXTab", "AXSearchField", "AXTextField", "AXTextArea",
    ]

    /// Walk the visible conversation above the composer, clipped by enclosing
    /// AX scroll viewports. Traverse newer tree branches first so an old or
    /// deeply nested thread cannot use the budget before the latest message.
    nonisolated static func extract(windowElement: AXUIElement,
                                    excludingSubtreeOf excluded: AXUIElement?,
                                    columnFrame: CGRect? = nil,
                                    budget: Int) -> String? {
        guard budget > 0,
              let region = TranscriptLayout.region(window: AccessibilityBridge.elementFrame(of: windowElement),
                                                   composer: columnFrame) else { return nil }
        let deadline = ProcessInfo.processInfo.systemUptime + 0.55
        let maxVisits = 1_600
        var queue: [(element: AXUIElement, viewport: CGRect, depth: Int)] = [(windowElement, region, 0)]
        var index = 0
        var lines: [TranscriptLayout.Line] = []

        while index < queue.count, index < maxVisits,
              ProcessInfo.processInfo.systemUptime < deadline, !Task.isCancelled {
            let (element, viewport, depth) = queue[index]
            index += 1
            if let excluded, CFEqual(element, excluded) { continue }
            let role = AccessibilityBridge.role(of: element) ?? ""
            if Self.chromeRoles.contains(role) { continue }
            let frame = depth == 0 ? nil : AccessibilityBridge.elementFrame(of: element)
            if let frame, !frame.intersects(viewport) { continue }

            if role == kAXStaticTextRole as String {
                if let frame, TranscriptLayout.visible(frame, in: viewport),
                   let text = visibleText(of: element, cap: budget) {
                    lines.append(.init(text: text, frame: frame))
                }
                continue
            }

            guard depth < 40, queue.count < maxVisits * 2 else { continue }
            let clips = Self.viewportRoles.contains(role)
            let childViewport = clips ? frame.map { viewport.intersection($0) } ?? viewport : viewport
            let children = boundedChildren(of: element, preferVisible: clips)
            if children.isEmpty, role == "AXCell", let frame, TranscriptLayout.visible(frame, in: viewport),
               let text = visibleText(of: element, cap: budget) {
                lines.append(.init(text: text, frame: frame))
            }
            for child in children.reversed().prefix(maxVisits * 2 - queue.count) {
                queue.append((child, childViewport, depth + 1))
            }
        }

        return TranscriptLayout.assemble(lines: lines, budget: budget)
    }

    nonisolated private static func visibleText(of element: AXUIElement, cap: Int) -> String? {
        let value = AccessibilityBridge.stringValue(of: element)
        let text = value.flatMap { $0.isEmpty ? nil : $0 }
            ?? AccessibilityBridge.stringAttribute(kAXTitleAttribute as String, of: element)
        return text.map { String($0.suffix(cap)) }
    }

    nonisolated private static func boundedChildren(of element: AXUIElement, preferVisible: Bool) -> [AXUIElement] {
        let limit = 160
        if preferVisible, let visible = AccessibilityBridge.elementsAttribute(kAXVisibleChildrenAttribute as String, of: element),
           !visible.isEmpty {
            return Array(visible.suffix(limit))
        }
        var count = 0
        if AXUIElementGetAttributeValueCount(element, kAXChildrenAttribute as CFString, &count) == .success {
            guard count > 0 else { return [] }
            var children: CFArray?
            if AXUIElementCopyAttributeValues(element, kAXChildrenAttribute as CFString, max(0, count - limit),
                                               min(count, limit), &children) == .success,
               let elements = children as? [AXUIElement] {
                return elements
            }
        }
        return Array(AccessibilityBridge.children(of: element).suffix(limit))
    }
}
