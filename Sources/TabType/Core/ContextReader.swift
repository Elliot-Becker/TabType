import AppKit
import ApplicationServices

/// Reads the text context for a prediction: the current input (text before the caret
/// in the focused field, or the keystroke buffer as a fallback) and the text after
/// the caret. Prompt assembly happens after the authorized reads.
enum ContextReader {

    struct Result {
        /// Dedup key: has the effective model input (screen context + typed input)
        /// changed since the last prediction? Never sent to the model itself.
        var dedupKey: String
        /// Just the text before the caret (the thing to continue).
        var input: String
        /// Text immediately after the caret, if the AX element exposes it (true
        /// fill-in-the-middle context — may be empty if the caret is at the end, or if
        /// AX text isn't available).
        var afterCursor: String
        /// The focused text element, if found (for caret positioning).
        var focused: AXUIElement?
        /// The focused window, if found (for HUD fallback positioning).
        var window: AXUIElement?
        /// Whether any typed input was present (avoid predicting on empty).
        var hasInput: Bool
        /// A field value or bounded AX text slice was read, including a known
        /// empty composer. The fallback keystroke buffer is not proof of either.
        var hasAccessibleText: Bool = false
        /// An active selection can be replaced by typing, so do not suggest
        /// against it as if the user were continuing a collapsed caret.
        var hasSelection: Bool = false
        /// The document's opening lines when the caret window didn't reach the
        /// start (long-form apps) — empty otherwise.
        var documentStart: String = ""
        /// The focused window's title ("#design — Acme — Slack", a document name…).
        var windowTitle: String = ""
        /// The field's placeholder ("Message Priya", "Reply…"), when it has one.
        var placeholder: String = ""
    }

    /// - fallbackBuffer: keystroke buffer used when AX text isn't available.
    /// - screenContext: remembered on-screen text (may be empty).
    /// - inputChars: cap on how much of the current input (before the caret) to send.
    /// - afterChars: cap on how much text after the caret to send, for fill-in-the-middle.
    /// - wantsDocumentHead: long-form apps — also grab the document's first lines
    ///   when the caret window is a mid-document slice (topic anchoring).
    @MainActor
    static func gather(origin: ContentAccessPolicy.Snapshot,
                       fallbackBuffer: String,
                       screenContext: String,
                       inputChars: Int,
                       afterChars: Int = 300,
                       wantsDocumentHead: Bool = false) -> Result {
        guard ContentAccessPolicy.isCurrent(origin) else { return empty() }
        let focused = origin.element
        let window = origin.window
        let inputChars = max(0, inputChars)
        let afterChars = max(0, afterChars)
        let selection = AccessibilityBridge.selectedTextRange(of: focused)
        let parts = readText(of: focused, selection: selection, inputChars: inputChars, afterChars: afterChars,
                             wantsDocumentHead: wantsDocumentHead)
        let input = parts?.before ?? String(fallbackBuffer.suffix(inputChars))
        let afterCursor = parts?.after ?? ""
        let documentStart = parts?.head ?? ""
        let windowTitle = origin.windowTitle ?? ""
        let placeholder = AccessibilityBridge.stringAttribute(kAXPlaceholderValueAttribute as String, of: focused) ?? ""

        // Changes on either side of the caret and changes to the situation can
        // change the prediction even when the text before the caret is unchanged.
        var key = Hasher()
        key.combine(input)
        key.combine(afterCursor)
        key.combine(documentStart)
        key.combine(windowTitle)
        key.combine(placeholder)
        key.combine(screenContext)

        guard ContentAccessPolicy.isCurrent(origin) else { return empty() }
        return Result(dedupKey: String(key.finalize()), input: input, afterCursor: afterCursor,
                      focused: focused, window: window,
                      hasInput: !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      hasAccessibleText: parts != nil, hasSelection: (selection?.length ?? 0) > 0,
                      documentStart: documentStart, windowTitle: windowTitle, placeholder: placeholder)
    }

    private static func empty() -> Result {
        Result(dedupKey: "", input: "", afterCursor: "", focused: nil, window: nil, hasInput: false)
    }

    private typealias TextParts = (before: String, after: String, head: String)

    private static func readText(of element: AXUIElement, selection: NSRange?, inputChars: Int,
                                 afterChars: Int, wantsDocumentHead: Bool) -> TextParts? {
        let reportedCount = wantsDocumentHead ? AccessibilityBridge.characterCount(of: element) : nil
        let largeDocument = (reportedCount ?? 0) > max(inputChars, afterChars, 4_000)
        if largeDocument, let ranged = rangedText(of: element, selection: selection, count: reportedCount,
                                                 inputChars: inputChars, afterChars: afterChars,
                                                 wantsDocumentHead: wantsDocumentHead) {
            return ranged
        }

        if let value = AccessibilityBridge.stringValue(of: element) {
            if value.isEmpty {
                // Some rich editors export an empty AXValue next to a populated
                // ranged text interface. Prefer real ranges over a blank projection.
                let count = reportedCount ?? AccessibilityBridge.characterCount(of: element)
                if (count ?? 0) == 0, (selection?.location ?? 0) == 0,
                   (selection?.length ?? 0) == 0, AccessibilityBridge.isTextInput(element) {
                    return ("", "", "")
                }
                return rangedText(of: element, selection: selection, count: count,
                                  inputChars: inputChars, afterChars: afterChars, wantsDocumentHead: wantsDocumentHead)
            }
            if selection.map({ NSMaxRange($0) <= value.utf16.count }) ?? true {
                let split = AccessibilityBridge.split(value, caretUTF16: selection?.location)
                let right = if let selection, selection.length > 0 {
                    AccessibilityBridge.split(value, caretUTF16: NSMaxRange(selection)).after
                } else { split.after }
                let before = String(split.before.suffix(inputChars))
                let head = wantsDocumentHead && split.before.count - before.count >= 300 ? String(value.prefix(300)) : ""
                return (before, String(right.prefix(afterChars)), head)
            }
        }

        return rangedText(of: element, selection: selection,
                          count: reportedCount ?? AccessibilityBridge.characterCount(of: element),
                          inputChars: inputChars, afterChars: afterChars, wantsDocumentHead: wantsDocumentHead)
    }

    private static func rangedText(of element: AXUIElement, selection: NSRange?, count: Int?,
                                   inputChars: Int, afterChars: Int, wantsDocumentHead: Bool) -> TextParts? {
        guard let selection, selection.length == 0, let count, selection.location <= count else { return nil }
        if count == 0 {
            return AccessibilityBridge.isTextInput(element) ? ("", "", "") : nil
        }
        // Reserve extra UTF-16 units for composed characters at the two edges.
        // The final caps below are in Characters, just as for a full value.
        let leftBudget = min(inputChars, 32_000) * 2 + 16
        let rightBudget = min(afterChars, 32_000) * 2 + 16
        let start = max(0, selection.location - leftBudget)
        let end = selection.location + min(count - selection.location, rightBudget)
        guard let nearby = AccessibilityBridge.string(in: NSRange(location: start, length: end - start), of: element)
        else { return nil }
        let parts = AccessibilityBridge.split(nearby, caretUTF16: selection.location - start)
        let head = wantsDocumentHead && start >= 300
            ? AccessibilityBridge.string(in: NSRange(location: 0, length: 300), of: element) ?? "" : ""
        return (String(parts.before.suffix(inputChars)), String(parts.after.prefix(afterChars)), head)
    }

    /// Resolve a recipient only from the exact, authorized field and window.
    @MainActor
    static func conversationIdentity(bundleId: String, pageURL: URL?, focused: AXUIElement,
                                     windowTitle: String?, windowElement: AXUIElement? = nil,
                                     appName: String? = nil) -> ConversationIdentity? {
        guard ConversationIdentity.supports(bundleId: bundleId, pageURL: pageURL) else { return nil }
        let attributes = [kAXRoleAttribute, kAXSubroleAttribute, kAXPlaceholderValueAttribute,
                          kAXTitleAttribute, kAXDescriptionAttribute].map { $0 as String }
        let metadata = AccessibilityBridge.stringAttributes(attributes, of: focused)
        let role = metadata[0]
        // A reliable page route identifies the *open* conversation. Verify that
        // the focused field is a composer before attaching writing to that route.
        guard role != "AXSearchField", role != "AXComboBox", metadata[1] != "AXSearchField",
              AccessibilityBridge.isTextInput(focused, role: role) else { return nil }
        let labels = metadata.dropFirst(2).compactMap { $0 }
        guard !ConversationIdentity.isNavigationField(labels) else { return nil }
        let selection: MessagesMetadata? = if bundleId == "com.apple.MobileSMS",
                                              !ConversationIdentity.isNewMessagesWindow(windowTitle),
                                              let window = windowElement ?? windowOf(focused) {
            selectedMessagesMetadata(window: window, focused: focused)
        } else { nil }
        guard selection?.ambiguous != true else { return nil }
        return ConversationIdentity.resolve(bundleId: bundleId, pageURL: pageURL, composerLabels: labels,
                                            windowTitle: windowTitle, appName: appName,
                                            selectedMessagesTitle: selection?.title,
                                            selectedMessagesIdentifier: selection?.id)
    }

    // Cache only the structural sidebar elements. Read their selection anew
    // for each identity check so reusing the composer cannot reuse a recipient.
    @MainActor private static var messagesSidebars: (window: AXUIElement, lists: [AXUIElement], checked: TimeInterval)?

    private typealias MessagesMetadata = (title: String?, id: String?, ambiguous: Bool)

    @MainActor
    private static func selectedMessagesMetadata(window: AXUIElement, focused: AXUIElement) -> MessagesMetadata? {
        let now = ProcessInfo.processInfo.systemUptime
        let lists: [AXUIElement]
        if let saved = messagesSidebars, CFEqual(saved.window, window), now - saved.checked < 3 {
            lists = saved.lists
        } else {
            lists = findMessagesSidebars(window: window, focused: focused)
            messagesSidebars = (window, lists, now)
        }
        var rows: [AXUIElement] = []
        for list in lists {
            let selected = AccessibilityBridge.elementsAttribute(kAXSelectedRowsAttribute as String, of: list)
                ?? AccessibilityBridge.elementsAttribute(kAXSelectedChildrenAttribute as String, of: list) ?? []
            if selected.count > 1 { return (nil, nil, true) }
            if let row = selected.first, !rows.contains(where: { CFEqual($0, row) }) { rows.append(row) }
        }
        if rows.count > 1 { return (nil, nil, true) }
        guard let row = rows.first else { return nil }
        let title = AccessibilityBridge.stringAttribute(kAXTitleAttribute as String, of: row)
            ?? AccessibilityBridge.elementAttribute(kAXTitleUIElementAttribute as String, of: row)
                .flatMap(AccessibilityBridge.stringValue)
        let name = ConversationIdentity.selectedMessagesTitle(title: title, description: nil)
            ?? ConversationIdentity.selectedMessagesTitle(title: nil,
                description: AccessibilityBridge.stringAttribute(kAXDescriptionAttribute as String, of: row))
        return (name, AccessibilityBridge.stringAttribute(kAXIdentifierAttribute as String, of: row), false)
    }

    private static func findMessagesSidebars(window: AXUIElement, focused: AXUIElement) -> [AXUIElement] {
        guard let fieldFrame = AccessibilityBridge.elementFrame(of: focused),
              let windowFrame = AccessibilityBridge.elementFrame(of: window),
              fieldFrame.width >= 100, windowFrame.contains(CGPoint(x: fieldFrame.midX, y: fieldFrame.midY)),
              fieldFrame.minX > windowFrame.minX + 100 else { return [] }
        let listRoles: Set<String> = ["AXList", "AXTable", "AXOutline"]
        let containerRoles: Set<String> = ["AXGroup", "AXSplitGroup", "AXScrollArea", "AXUnknown"]
        let deadline = ProcessInfo.processInfo.systemUptime + 0.055
        var queue = AccessibilityBridge.children(of: window).prefix(24).map { ($0, 1) }
        var found: [AXUIElement] = []
        var index = 0
        while index < queue.count, ProcessInfo.processInfo.systemUptime < deadline {
            let (element, depth) = queue[index]
            index += 1
            guard let role = AccessibilityBridge.role(of: element) else { continue }
            let rect = AccessibilityBridge.elementFrame(of: element)
            if let rect, rect.minX >= fieldFrame.minX { continue }
            if listRoles.contains(role), let rect, rect.height >= 80, rect.width >= 100,
               rect.maxX <= fieldFrame.minX + 16 {
                found.append(element)
                continue
            }
            if depth < 5, containerRoles.contains(role), queue.count < 24 {
                queue += AccessibilityBridge.children(of: element).prefix(24 - queue.count).map { ($0, depth + 1) }
            }
        }
        return found
    }

    /// Frame of the window enclosing `element`, if resolvable.
    static func windowRect(of element: AXUIElement) -> CGRect? {
        windowOf(element).flatMap { AccessibilityBridge.elementFrame(of: $0) }
    }

    /// Walk up to the enclosing window element.
    static func windowOf(_ element: AXUIElement) -> AXUIElement? {
        if let window = AccessibilityBridge.elementAttribute(kAXWindowAttribute as String, of: element) { return window }
        var current = element
        for _ in 0..<40 {
            guard let parent = AccessibilityBridge.elementAttribute(kAXParentAttribute as String, of: current),
                  !CFEqual(current, parent) else { return nil }
            if AccessibilityBridge.role(of: parent) == kAXWindowRole as String { return parent }
            current = parent
        }
        return nil
    }
}
