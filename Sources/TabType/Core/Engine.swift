import AppKit
import TabTypeKit
import ApplicationServices
import Carbon.HIToolbox
import Combine

/// Central orchestrator: wires keystrokes → context → prediction → ghost-text
/// overlay → Tab-to-accept. Runs entirely on the main actor (the event tap is
/// serviced on the main run loop).
@MainActor
final class Engine: ObservableObject {
    private let settings: AppSettings
    private let router: EngineRouter
    private let monitor = KeystrokeMonitor()
    private let overlay = SuggestionOverlay()
    /// Per field (see `fitKey` in `present`): measured correction from the AX-styled
    /// baseline estimate to the real text's baseline, in points.
    private var baselineAdjust: [String: CGFloat] = [:]
    /// Per field: font family measured from the screen when AX reports only the
    /// size (Chromium), and the fields already tried.
    private var fieldFamily: [String: String] = [:]
    private var familyTried: Set<String> = []
    private let inlineCommand: InlineCommandController
    private let accessory = AccessoryButton()
    private let alternatives = AlternativesController()
    /// The last non-speculative request, kept for word-alternatives regeneration.
    private var lastReq: CompletionRequest?
    private var lastReqOrigin: ContentAccessPolicy.Snapshot?
    private var activeSurface: ContentAccessPolicy.Snapshot?
    private var observedInputOrigin: ContentAccessPolicy.Snapshot?  // one event tap callback only

    /// Fallback context buffer, used when the Accessibility API can't provide the
    /// focused field's text. Rebuilt on focus change.
    private var buffer = ""
    private var spellingUndo: (origin: ContentAccessPolicy.Snapshot, edit: SpellingUndo)? {
        didSet { refreshHotKeys() }
    }
    private var undoExpiry: DispatchWorkItem?
    private var inputRevision = 0

    /// The ghost suggestion's lifecycle (type-through, Tab remainders, stale and
    /// repeated results) — see `SuggestionSession`.
    private var session = SuggestionSession() { didSet { refreshHotKeys() } }
    private var currentSuggestion: String? { session.text }
    // The session can be ahead of the panel while the caret settles. Only
    // what's actually on screen may claim Tab or count toward the shown rate.
    private var visibleSuggestion: String? {
        guard let text = session.text, overlay.isShowing(text) else { return nil }
        return text
    }
    private var awaitingFirstPaint = false
    private struct SuggestionAnchor {
        let origin: ContentAccessPolicy.Snapshot
        var before: String
        let after: String
        var alternatives: [String]
        var requiresRepair = false
    }
    private var suggestionAnchor: SuggestionAnchor?
    /// What comes AFTER the suggestion on screen, computed in the background while
    /// it's shown: Tab through the last word and the next words appear at once,
    /// with no wait for the app to publish the insert (Cotypist's "prewarm").
    private var lookahead: Lookahead?
    private struct Lookahead {
        /// The suggestion it continues, and the field text once that's accepted.
        var after: String
        var input: String
        var request: CompletionRequest
        var id: UUID
        /// nil while computing; "" when the model had nothing confident.
        var text: String?
    }
    private var debounceWork: DispatchWorkItem?
    private var lastFocusedPID: pid_t = 0
    private var lastPredictedRequest: CompletionRequest?
    @Published private(set) var pausedUntil: Date?
    private var scheduleToken = 0
    /// AX text length captured at keydown (before the app processes the key), so we
    /// can poll until the keystroke actually lands in the field ("host publish").
    private var hostBaselineLen: Int?
    /// Text length read in the tap for the edit being handled.
    private var pendingBaselineLen: Int?
    /// When set (after accepting a suggestion), `hostPublished()` waits for the field
    /// to reach at least this length — synthesized multi-char inserts land
    /// incrementally, and predicting on a half-landed insert regenerates stale text.
    private var hostExpectedLen: Int?
    /// When the user last typed — presentation waits for a pause (see
    /// `presentWhenSettled`), because Electron caret bounds lag during bursts.
    private var lastKeystrokeAt = Date.distantPast
    /// Caret rect read just before the latest keystroke reached the app.
    private var caretAnchor: CGRect?
    /// TabType's own view of the text before the caret (Cotypist's pending
    /// edits): the last AX read of the field plus the keystrokes the app hasn't
    /// shown yet, so prediction starts at once instead of waiting for the app.
    /// Keystrokes carry their event time: one typed before a read may already be
    /// in it (an observing tap can hear about a key after the app showed it), so
    /// a read confirms queued keys by CONTENT, and a key older than the latest
    /// read is never added on top of it — nothing is counted twice.
    private struct FieldRead { var text: String; var caret: Int?; var at: UInt64 }
    private struct PendingKey { var chars: String; var deletion: Bool; var at: UInt64 }
    private var fieldRead: FieldRead?
    private var pendingKeys: [PendingKey] = []
    private var seedRead: DispatchWorkItem?
    private var expectedLimit = AppSettings.inputContextChars

    /// The text before the caret with every pending keystroke applied.
    private var expectedInput: String? {
        fieldRead.map { Self.applying(pendingKeys, to: $0.text, limit: expectedLimit) }
    }
    /// Where the caret should be (UTF-16 offset) once the app has shown every
    /// pending keystroke: placement is ready when the app's caret gets there.
    private var expectedCaret: Int? {
        guard let caret = fieldRead?.caret else { return nil }
        return pendingKeys.reduce(caret) { $0 + ($1.deletion ? -1 : $1.chars.utf16.count) }
    }

    /// Notifications from the focused field; a pending placement re-checks the
    /// caret the moment one arrives (polling stays as the backstop).
    private var fieldObserver: AXFieldObserver?
    /// Wait briefly for the first capture of the current conversation surface.
    private var contextWaitStarted: Date?
    private var contextWait: DispatchWorkItem?
    /// Caret rect the inline ghost was last painted at.
    private var lastPaintedCaret: CGRect?
    /// The element focus last moved to (see `installFocusObserver`).
    private var pendingPlacement: (() -> Void)?
    /// Screen/transcript capture scheduled for the next typing pause.
    private var pauseCapture: DispatchWorkItem?
    /// The generation running now (not lookaheads), and whether newer typing is
    /// waiting on it: a keystroke that only EXTENDS its input lets it finish and
    /// splices its result instead of cancelling ~90ms of work (Cotypist's
    /// in-flight decode deferral).
    private var inFlight: (request: CompletionRequest, id: Int)?
    private var inFlightCounter = 0
    private var deferredWhileInFlight = false
    /// One-shot flag so the disabled state is logged once, not per keystroke.
    private var loggedDisabled = false
    /// One-shot bypass of prediction gates (force-activate shortcut).
    private var forceNextPrediction = false
    /// Per-app temporary pauses (bundle id → resume time).
    private var pausedApps: [String: Date] = [:]
    /// Learning follows verified user edits, independently of whether inference ran.
    private struct WritingDraft {
        let origin: ContentAccessPolicy.Snapshot
        let scope: WritingScope
        let original: String
        // Nil from an edit until we have verified the result in the same field.
        // Don't save the old, uncorrected version if focus moves in that gap.
        var latest: String?
        var accepted = false
    }
    private var writingDraft: WritingDraft?
    private var writingRead: DispatchWorkItem?
    private var sendCheck: DispatchWorkItem?
    private var pendingSend: (origin: ContentAccessPolicy.Snapshot, text: String?)?

    private func writingScope(for origin: ContentAccessPolicy.Snapshot) -> WritingScope? {
        guard origin.host != nil || !ContentAccessPolicy.isBrowser(origin.bundleId) else { return nil }
        return WritingScope(bundleId: origin.bundleId, host: origin.host,
                            conversationID: origin.conversation?.key, isConversation: origin.isConversation)
    }

    private func learnsFromWriting(in origin: ContentAccessPolicy.Snapshot) -> Bool {
        settings.allowsLearning(bundleId: origin.bundleId, host: origin.host)
    }

    private func spellingScope(in origin: ContentAccessPolicy.Snapshot) -> WritingScope? {
        guard learnsFromWriting(in: origin), let scope = writingScope(for: origin),
              !scope.isConversation || origin.conversation?.hasStableIdentifier == true else { return nil }
        return scope
    }

    private func spellingPreferences(in origin: ContentAccessPolicy.Snapshot) -> SpellingPreferences {
        guard let scope = spellingScope(in: origin) else { return SpellingPreferences() }
        return WritingStore.shared.spellingPreferences(scope: scope, language: settings.autocorrectLanguage)
    }

    private func writingValue(in origin: ContentAccessPolicy.Snapshot) -> String? {
        guard let text = AccessibilityBridge.stringValue(of: origin.element), text.utf16.count <= 100_000 else { return nil }
        return text
    }

    private func trackWriting(in origin: ContentAccessPolicy.Snapshot) {
        if pendingSend != nil { confirmMessage(in: origin) }
        guard writingDraft == nil else { return }
        let policy = AppPolicyStore.policy(forBundleId: origin.bundleId, host: origin.host)
        guard learnsFromWriting(in: origin), !policy.terminalAgentOnly,
              let scope = writingScope(for: origin),
              (!origin.isConversation || origin.conversation != nil),
              allowedByChatPanelPolicy(policy, element: origin.element, bundleId: origin.bundleId),
              AccessibilityBridge.isTextInput(origin.element), let original = writingValue(in: origin) else { return }
        writingDraft = WritingDraft(origin: origin, scope: scope, original: original)
    }

    private func scheduleWritingRead(in origin: ContentAccessPolicy.Snapshot) {
        guard writingDraft?.origin.matchesSurface(origin) == true else { return }
        writingRead?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, ContentAccessPolicy.isCurrent(origin) else { return }
            self.refreshWritingDraft(in: origin)
        }
        writingRead = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18, execute: work)
    }

    private func refreshWritingDraft(in origin: ContentAccessPolicy.Snapshot) {
        guard writingDraft?.origin.matchesSurface(origin) == true, let text = writingValue(in: origin) else { return }
        writingDraft?.latest = text
    }

    private func noteAcceptedWriting(in origin: ContentAccessPolicy.Snapshot) {
        trackWriting(in: origin)
        writingDraft?.latest = nil
        writingDraft?.accepted = true
        scheduleWritingRead(in: origin)
    }

    private func recordFieldWriting() {
        guard let draft = writingDraft, !draft.origin.isConversation, let latest = draft.latest else { return }
        recordWriting(latest, draft: draft, as: .excerpt)
    }

    private func recordWriting(_ text: String, draft: WritingDraft, as kind: WritingStore.Kind) {
        let policy = AppPolicyStore.policy(forBundleId: draft.origin.bundleId, host: draft.origin.host)
        guard policy.isEnabled, learnsFromWriting(in: draft.origin), settings.recordWithoutAccepts || draft.accepted else { return }
        let sample = WritingSample.addedText(from: draft.original, to: text)
        WritingStore.shared.record(sample, scope: draft.scope, fieldKey: draft.origin.windowTitle, kind: kind)
    }

    /// Return and clicks can submit a chat. Record only if that same composer clears.
    private func watchForSend(in origin: ContentAccessPolicy.Snapshot) {
        guard origin.isConversation, (AccessibilityBridge.textLength(of: origin.element) ?? 0) > 0 else { return }
        var text = writingDraft?.origin.matchesSurface(origin) == true ? writingValue(in: origin) : nil
        if let before = text, before.count < expectedLimit, !pendingKeys.isEmpty,
           AccessibilityBridge.caretOffset(of: origin.element) == before.utf16.count {
            text = reconcile(axInput: before, readAt: Self.uptimeNow(), element: origin.element)
        }
        pendingSend = (origin, text)
        sendCheck?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            if ContentAccessPolicy.isCurrent(origin) { self.confirmMessage(in: origin) }
            self.pendingSend = nil
        }
        sendCheck = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
    }

    private func confirmMessage(in origin: ContentAccessPolicy.Snapshot) {
        guard let pending = pendingSend, pending.origin.matchesSurface(origin),
              let length = AccessibilityBridge.textLength(of: origin.element),
              length == 0 || (length <= 2 && writingValue(in: origin)?.allSatisfy(\.isWhitespace) == true) else { return }
        sendCheck?.cancel()
        pendingSend = nil
        if let draft = writingDraft, let sent = pending.text, draft.origin.matchesSurface(origin) {
            recordWriting(sent, draft: draft, as: .message)
        }
        writingDraft = nil
        resetConversationContext()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
            guard !PowerMonitor.shared.shouldPauseCapture, ContentAccessPolicy.isCurrent(origin) else { return }
            ScreenContextProvider.shared.refreshIfStale(origin: origin, afterSend: true)
        }
    }
    /// One-shot log flag for the chat-panels-only skip.
    private var loggedChatPanelSkip: Set<String> = []

    /// Code editors (`chatPanelsOnly`): allow only short text inputs — sidebar
    /// chat composers — never the tall main-editor surface.
    private func allowedByChatPanelPolicy(_ policy: AppPolicy, element: AXUIElement?,
                                          bundleId: String?) -> Bool {
        guard policy.chatPanelsOnly, !forceNextPrediction else { return true }
        if let element, AccessibilityBridge.isTextInput(element),
           let frame = AccessibilityBridge.elementFrame(of: element),
           frame.height <= 280 {
            return true
        }
        if let bundleId, loggedChatPanelSkip.insert(bundleId).inserted {
            Log.shared.info("engine.chat_panels_only_suppressing_in")
        }
        return false
    }

    /// Handles for the ghost-dismissal observers (app switch, mouse click).
    private var workspaceObserver: NSObjectProtocol?
    private var mouseMonitor: Any?
    /// Scrolling moves the text under a ghost: hide it, re-place once scrolling stops.
    private var scrollMonitor: Any?
    private var scrollSettle: DispatchWorkItem?
    /// `allowWrap` of the suggestion on screen, for re-placing it.
    private var shownAllowWrap = false
    private var accessoryToggleObserver: AnyCancellable?
    private var contentSettingsObserver: AnyCancellable?
    /// AX focused-element observer for the frontmost app (recreated on app switch).
    private var focusObserver: AXFocusObserver?

    /// Pasteboard freshness tracking for clipboard context (see `freshClipboardText`).
    private var clipboardChangeCount = -1
    private var clipboardFirstSeen = Date.distantPast

    @Published private(set) var isRunning = false

    init(settings: AppSettings = .shared) {
        self.settings = settings
        self.router = EngineRouter()
        self.inlineCommand = InlineCommandController(settings: settings)
        alternatives.onChange = { [weak self] in self?.refreshHotKeys() }
        overlay.onSuggestionVisibilityChange = { [weak self] in
            guard let self else { return }
            if self.alternatives.isAutomatic && !self.overlay.isShowingBubble { self.alternatives.hide() }
            if self.awaitingFirstPaint, let suggestion = self.visibleSuggestion {
                self.awaitingFirstPaint = false
                Statistics.shared.recordShown()
                self.scheduleAlternativesAfterPause(for: suggestion)
            }
            self.refreshHotKeys()
        }
        overlay.onAppearanceChange = { [weak self] in
            GhostAppearanceProbe.shared.invalidate()
            FieldFitCache.shared.invalidate()
            self?.baselineAdjust.removeAll()
            self?.fieldFamily.removeAll()
            self?.familyTried.removeAll()
        }
        ContentAccessPolicy.engineAllowsContent = { [weak self] in
            guard let self, !self.isPaused else { return false }
            return self.frontmostAppPause() == nil
        }
    }

    /// Start monitoring. Returns false if the event tap couldn't be created
    /// (usually missing Accessibility permission).
    @discardableResult
    func start() -> Bool {
        guard !isRunning else { return true }
        // A hung app must not stall typing: cap every AX call (Cotypist does too).
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.25)
        wireCallbacks()
        guard monitor.start() else { return false }
        installDismissObservers()
        installFreshContextRekick()
        // Whatever is on the pasteboard at launch predates this session — treat it
        // as stale so it never enters a prompt (only copies made from now on do).
        clipboardChangeCount = NSPasteboard.general.changeCount
        clipboardFirstSeen = .distantPast
        isRunning = true
        refreshHotKeys()
        return true
    }

    /// A chat app can reuse a single field for two threads. If the new field
    /// has no readable value, the old keystrokes cannot be its text.
    private func resetConversationContext() {
        cancelSpellingUndo()
        buffer = ""
        dropPendingEdits()
        inlineCommand.cancel()
        clearSuggestion()
        session.resetField()
        pauseCapture?.cancel()
        ScreenContextProvider.shared.discardHistory()
        lastReq = nil
        lastReqOrigin = nil
        lastPrewarmRequest = nil
        prewarmTask?.cancel()
        router.current.clearRecent()
    }

    private func cancelContextWait() {
        contextWait?.cancel()
        contextWait = nil
        contextWaitStarted = nil
    }

    /// When a screen capture lands with genuinely new content while a suggestion is
    /// visible (or a prediction is imminent), regenerate against the fresh context —
    /// otherwise a capture only ever benefits the NEXT prediction and suggestions
    /// permanently run one conversation-turn behind.
    private func installFreshContextRekick() {
        ScreenContextProvider.shared.onFreshContext = { [weak self] bundleId in
            guard let self, let origin = self.currentSurface(), origin.bundleId == bundleId else { return }
            let waiting = self.contextWait != nil
            self.cancelContextWait()
            // Keep an accepted phrase stable, but discard the continuation
            // computed against an older conversation, even for that phrase.
            self.lookahead = nil
            let requested = self.lastPredictedRequest != nil
            self.lastPredictedRequest = nil
            guard !self.session.isProtectingRemainder,
                  waiting || self.currentSuggestion != nil || requested || self.inFlight != nil else { return }
            // A screenshot can arrive just as the writer is about to press
            // Tab. Keep a visible word ending only in an unchanged document.
            // A chat, a new selection or an unreadable field always rechecks.
            if !origin.isConversation, self.lastReq?.screenRevision == nil,
               let anchor = self.suggestionAnchor, let suggestion = self.visibleSuggestion,
               AppPolicyStore.policy(forBundleId: origin.bundleId, host: origin.host).documentProfile,
               ContentAccessPolicy.isCurrent(anchor.origin) {
                let field = ContextReader.gather(origin: origin, fallbackBuffer: "", inputChars: self.expectedLimit)
                if PredictionText.canKeepWordEnding(suggestion, before: anchor.before, after: anchor.after,
                                                     field: field) { return }
            }
            self.clearSuggestion()
            Log.shared.debug("engine.fresh_screen_context_for")
            self.schedulePrediction()
        }
    }

    /// Some apps reuse one AX composer across conversations or browser routes.
    private func currentSurface() -> ContentAccessPolicy.Snapshot? {
        guard let origin = ContentAccessPolicy.current() else { discardSensitiveState(); return nil }
        if let before = activeSurface, !before.matchesSurface(origin) {
            recordFieldWriting()
            discardSensitiveState()
            activeSurface = ContentAccessPolicy.current()
            observeFocusedField()
        } else {
            activeSurface = origin
        }
        return activeSurface
    }

    /// The keystroke tap only sees keydowns, so without these the ghost text
    /// lingers forever when the user Cmd-Tabs away or clicks elsewhere.
    private func installDismissObservers() {
        WritingStore.shared.onErase = { [weak self] in self?.discardSensitiveState() }
        contentSettingsObserver = settings.objectWillChange.sink { [weak self] in
            // Published sends before the new value is installed. Revoke now;
            // subsequent work reads the new setting on the next main-loop turn.
            ContentAccessPolicy.invalidate()
            PersonalIndex.shared.invalidate()
            DispatchQueue.main.async {
                self?.discardSensitiveState()
                WritingStore.shared.setRetention(days: AppSettings.shared.historyRetentionDays)
                PersonalIndex.shared.refresh()
            }
        }
        workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil, queue: .main
        ) { note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            // System screenshot UI "activating" is not an app switch — hitting
            // ⌘⇧4 must never dismiss the ghost the user is trying to capture.
            let systemCapture: Set<String> = [
                "com.apple.screencaptureui", "com.apple.screenshot.launcher",
            ]
            if let bid = app?.bundleIdentifier, systemCapture.contains(bid) {
                Log.shared.debug("engine.app_switch_observer_ignoring")
                return
            }
            let newPid = app?.processIdentifier
            MainActor.assumeIsolated {
                ContentAccessPolicy.invalidate()
                // The accessory button is anchored to the previous app's window —
                // hide it now; the next edit in the new app re-shows it.
                self.accessory.hide()
                self.recordFieldWriting()
                // Track the new app's focused element via AX notifications so we
                // notice field changes INSTANTLY, not on the next keystroke.
                self.discardSensitiveState()
                if let newPid { self.installFocusObserver(pid: newPid) }
                self.activeSurface = ContentAccessPolicy.current()
                self.observeFocusedField()
            }
        }
        if let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier {
            installFocusObserver(pid: pid)
        }
        // Hide/show immediately when the Settings toggle changes — otherwise an
        // already-visible button lingers until the next app switch.
        accessoryToggleObserver = settings.$showAccessoryButton
            .removeDuplicates()
            .sink { [weak self] on in
                guard let self else { return }
                if on { self.updateAccessoryButton() } else { self.accessory.hide() }
            }
        scrollMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.scrollWheel]) { _ in
            MainActor.assumeIsolated {
                guard let suggestion = self.currentSuggestion else { return }
                self.overlay.hide()
                self.scrollSettle?.cancel()
                let work = DispatchWorkItem { [weak self] in
                    guard let self, self.currentSuggestion == suggestion else { return }
                    self.presentWhenSettled(suggestion: suggestion, isNewSuggestion: false,
                                            allowWrap: self.shownAllowWrap, minSettle: 0)
                }
                self.scrollSettle = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: work)
            }
        }
        // A click that moves the caret or focus makes the ghost stale — but clicks
        // that touch neither (e.g. the ⌘⇧4 screenshot crosshair) must NOT dismiss.
        // So verify the click's consequence instead of assuming it.
        mouseMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown]
        ) { _ in
            MainActor.assumeIsolated {
                guard let origin = self.currentSurface() else { return }
                self.cancelSpellingUndo()
                let hadSuggestion = self.currentSuggestion != nil
                if !origin.isConversation { self.refreshWritingDraft(in: origin) }
                self.watchForSend(in: origin)
                let unknownConversation = origin.isConversation && origin.conversation == nil
                if unknownConversation {
                    self.resetConversationContext()
                } else {
                    self.dropPendingEdits()   // a click can move the caret
                }
                // Even without a ghost, a click can move text focus (e.g. web
                // navigation) — the accessory button must follow.
                guard hadSuggestion || self.settings.showAccessoryButton || unknownConversation else { return }
                let beforeCaret = AccessibilityBridge.caretOffset(of: origin.element)
                let beforeLen = AccessibilityBridge.textLength(of: origin.element)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    guard let now = self.currentSurface(), origin.matchesSurface(now) else { return }
                    if unknownConversation && !PowerMonitor.shared.shouldPauseCapture {
                        ScreenContextProvider.shared.refreshIfStale(origin: now)
                    }
                    // A click is exactly when text focus appears/disappears with no
                    // keystroke — re-evaluate the accessory button either way.
                    self.updateAccessoryButton()
                    // Send-button click: the field emptied without a keystroke —
                    // remember what was said (same as Return-to-send).
                    if let beforeLen, beforeLen > 0, AccessibilityBridge.textLength(of: now.element) == 0 {
                        self.confirmMessage(in: now)
                        // The field emptied — any displayed ghost (including a
                        // Tab-protected remainder) belongs to the SENT message.
                        // The focus/caret checks below can't catch this in
                        // Electron apps (caret offset reads nil on both sides).
                        if self.currentSuggestion != nil {
                            self.clearSuggestion()
                        }
                    }
                    guard self.currentSuggestion != nil else { return }
                    if beforeCaret != AccessibilityBridge.caretOffset(of: now.element) {
                        self.clearSuggestion()
                    }
                }
            }
        }
    }

    /// Watch the app's focused element: on any focus change, drop stale UI and
    /// warm the context for the NEW field before the first keystroke lands there.
    private func installFocusObserver(pid: pid_t) {
        guard pid != 0 else { focusObserver = nil; return }
        focusObserver = AXFocusObserver(pid: pid) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                // Chromium re-announces focus on the SAME field (e.g. after a
                // paste insert) — that isn't a focus change, and treating it as
                // one dropped a Tab-protected remainder mid-accept.
                let now = ContentAccessPolicy.current()
                if let now, self.activeSurface?.matchesSurface(now) == true { return }
                ContentAccessPolicy.invalidate()
                self.recordFieldWriting()
                self.discardSensitiveState()
                self.activeSurface = ContentAccessPolicy.current()
                self.observeFocusedField()
                self.updateAccessoryButton()
                if let origin = self.activeSurface {
                    ScreenContextProvider.shared.refreshIfStale(origin: origin)
                    self.schedulePrewarm(origin: origin)
                }
            }
        }
    }

    // MARK: - Context prewarm

    private var prewarmTask: Task<Void, Never>?
    private var lastPrewarmRequest: CompletionRequest?

    /// Speculatively prefill the KV cache with the CURRENT app's context sections
    /// (persona + previous writing + recent messages + clipboard + screen) shortly
    /// after a focus change, so the user's first real pause pays only the
    /// Input-tail prefill instead of the whole prompt. The 1-token result is
    /// discarded; runs only when idle and skipped in Low Power Mode.
    private func schedulePrewarm(origin: ContentAccessPolicy.Snapshot) {
        guard !PowerMonitor.shared.isLowPower else { return }
        prewarmTask?.cancel()
        prewarmTask = Task { [weak self] in
            // Let the focus-change screen capture land first (throttle is 1.5s, a
            // capture kicked just above typically completes well inside 0.8s).
            try? await Task.sleep(nanoseconds: 800_000_000)
            guard let self, !Task.isCancelled, ContentAccessPolicy.isCurrent(origin) else { return }
            // Only when idle — never compete with a real prediction.
            guard self.currentSuggestion == nil, self.buffer.isEmpty else { return }
            let policy = AppPolicyStore.policy(forBundleId: origin.bundleId, host: origin.host)
            let screenCap = policy.screenContextCap ?? AppPolicyStore.defaultContextCap
            let screenEnabled = (self.settings.useScreenContext || policy.transcriptViaAX)
                && policy.includesScreenContext
            let screen = screenEnabled ? ScreenContextProvider.shared.context(for: origin, cap: screenCap) : nil
            var req = CompletionRequest(
                beforeCursor: "Hello", afterCursor: "",
                screenContext: screen?.text ?? "",
                clipboard: self.settings.useClipboardContext ? self.freshClipboardText() : "",
                speculative: true, maxWords: 1, warmUpOnly: true)
            req.screenIsConversation = screen?.source == .accessibility
            req.windowTitle = origin.windowTitle ?? ""
            req.recipient = origin.conversation?.recipient ?? ""
            self.applyWriterContext(&req, appName: NSWorkspace.shared.frontmostApplication?.localizedName,
                                    policy: policy)
            guard req != self.lastPrewarmRequest else { return }
            self.lastPrewarmRequest = req
            let start = Date()
            _ = await self.router.current.complete(req)
            Log.shared.debug("context.prewarmed", milliseconds: Int(Date().timeIntervalSince(start) * 1000))
        }
    }

    /// A manual shortcut can request choices anywhere. The pause timer may
    /// add choices only alongside the same, still-visible suggestion bubble.
    private func showWordAlternatives(automatic: Bool = false) {
        guard let origin = ContentAccessPolicy.current() else { discardSensitiveState(); return }
        // A selected word: offer words that fit in its place instead.
        let llama = router.current
        if !automatic, let element = AccessibilityBridge.focusedElement(),
           let selection = AccessibilityBridge.selection(of: element) {
            let word = selection.selected.trimmingCharacters(in: .whitespacesAndNewlines)
            if !word.isEmpty, !word.contains("\n"), word.split(separator: " ").count <= 3 {
                showSynonyms(for: word, before: selection.before, after: selection.after, llama: llama,
                             caretRect: AccessibilityBridge.caretRect(of: element))
                return
            }
        }
        alternativesReplaceSelection = false
        let caretRect = AccessibilityBridge.caretRect(of: origin.element)
        var initial: [String] = []
        if let anchor = suggestionAnchor, anchor.origin.matchesSurface(origin),
           let suggestion = visibleSuggestion, let first = suggestion.split(whereSeparator: \.isWhitespace).first {
            initial = [String(first)] + anchor.alternatives
        }
        if automatic {
            guard let bubble = overlay.bubbleFrame, caretRect != nil else { return }
            alternatives.show(candidates: initial, caretRect: caretRect, avoidingBubble: bubble)
            return
        }
        let partial = String(buffer.reversed().prefix { $0.isLetter }.reversed())
        guard !initial.isEmpty || partial.count >= 3 else { return }
        alternatives.show(candidates: initial.isEmpty ? [AlternativesController.placeholder] : initial,
                          caretRect: caretRect)
        let gen = alternatives.currentGeneration

        // Mid-word dictionary completion joins an explicitly requested list.
        if partial.count >= 3 {
            Task { [weak self] in
                guard let self, ContentAccessPolicy.isCurrent(origin) else { return }
                let word = await SpellChecker.shared.completion(for: partial, language: self.settings.autocorrectLanguage)
                guard ContentAccessPolicy.isCurrent(origin), gen == self.alternatives.currentGeneration else { return }
                if let word, word.count > partial.count {
                    self.alternatives.addCandidate(String(word.dropFirst(partial.count)),
                                                   forGeneration: gen, caretRect: caretRect)
                } else if self.alternatives.candidates == [AlternativesController.placeholder] {
                    self.alternatives.hide()
                }
            }
        }
    }

    /// The open picker lists replacements for the selection (synonym mode), not
    /// next words.
    private var alternativesReplaceSelection = false

    /// Synonym mode: words the model finds fitting in place of the selection.
    private func showSynonyms(for word: String, before: String, after: String, llama: LlamaEngine,
                              caretRect: CGRect?) {
        guard let origin = ContentAccessPolicy.current() else { return }
        let base = lastReqOrigin.map(ContentAccessPolicy.isCurrent) == true ? lastReq : nil
        Task { [weak self] in
            let words = await llama.synonyms(for: word, before: before, after: after, base: base)
            guard let self, ContentAccessPolicy.isCurrent(origin) else { return }
            guard !words.isEmpty else {
                Log.shared.debug("engine.synonyms_none_for")
                return
            }
            Log.shared.debug("engine.synonyms_for")
            self.alternativesReplaceSelection = true
            self.alternatives.show(candidates: words, caretRect: caretRect)
        }
    }

    /// Replace the selected text with a picked synonym (typing over a selection
    /// replaces it natively).
    private func replaceSelection(with word: String) {
        guard let origin = ContentAccessPolicy.current() else { discardSensitiveState(); return }
        alternatives.hide()
        alternativesReplaceSelection = false
        let insertPolicy = AppPolicyStore.policy(forBundleId: origin.bundleId, host: origin.host)
        DispatchQueue.main.async {
            guard ContentAccessPolicy.isCurrent(origin) else { self.discardSensitiveState(); return }
            self.markEdit()
            self.dropPendingEdits()   // text changed other than by typing
            self.noteAcceptedWriting(in: origin)
            TextInserter.insert(word, policy: insertPolicy)
        }
    }

    /// Insert a chosen alternative word (accept-word bookkeeping included).
    private func insertAlternative(_ word: String) {
        guard let origin = ContentAccessPolicy.current() else { discardSensitiveState(); return }
        let anchor = suggestionAnchor
        let insertPolicy = AppPolicyStore.policy(forBundleId: origin.bundleId, host: origin.host)
        guard let field = currentFieldText(in: origin, policy: insertPolicy), !field.hasSelection else {
            clearSuggestion()
            return
        }
        let visible = visibleSuggestion
        if let anchor, let visible {
            guard anchor.origin.matchesSurface(origin), field.input == anchor.before, field.afterCursor == anchor.after
            else { clearSuggestion(); return }
            if visible.split(whereSeparator: \.isWhitespace).first.map(String.init) == word {
                alternatives.hide()
                _ = acceptCurrent(whole: false)
                return
            }
            session.dismiss(before: anchor.before, after: anchor.after)
        }
        clearSuggestion()
        let toInsert = PredictionText.alternative(word, visible: visible, before: field.input,
                                                 after: field.afterCursor, trailingSpace: settings.includeTrailingSpace)
        guard !toInsert.isEmpty else { return }
        let baselineLen = AccessibilityBridge.textLength(of: origin.element)
        DispatchQueue.main.async {
            guard ContentAccessPolicy.isCurrent(origin) else { self.discardSensitiveState(); return }
            self.markEdit()
            self.dropPendingEdits()   // text changed other than by typing
            self.noteAcceptedWriting(in: origin)
            let inserted = TextInserter.transformed(toInsert, options: insertPolicy.insertion)
            self.buffer += inserted
            if let anchor, anchor.origin.matchesSurface(origin) {
                self.session.didInsert(inserted, before: anchor.before, after: anchor.after)
            }
            Statistics.shared.recordAccepted(wordCount: 1)
            TextInserter.insert(toInsert, policy: insertPolicy)
            self.hostBaselineLen = baselineLen
            self.hostExpectedLen = baselineLen.map { $0 + toInsert.utf16.count }
            self.schedulePrediction()
        }
    }

    /// Warm the model's KV prefix cache with the static prompt head (system prompt
    /// + chat template + persona) so the first real suggestion skips that prefill.
    func warmUpModel() {
        var req = CompletionRequest(beforeCursor: "Hello", afterCursor: "", screenContext: "",
                                    speculative: true, maxWords: 1, warmUpOnly: true)
        applyWriterContext(&req, appName: nil, policy: AppPolicyStore.policy(forBundleId: nil))
        Task { [weak self] in
            guard let self else { return }
            let start = Date()
            _ = await self.router.current.complete(req)
            Log.shared.info("model.warmed", milliseconds: Int(Date().timeIntervalSince(start) * 1000))
        }
    }

    /// Writer identity and instructions for the v2 prompt assembler, which frames
    /// them itself instead of using v1's pre-rendered `persona`.
    private func applyWriterContext(_ req: inout CompletionRequest, appName: String?, policy: AppPolicy) {
        req.appName = appName ?? ""
        req.authorName = settings.authorName.trimmingCharacters(in: .whitespaces)
        let style = settings.writingStyle.trimmingCharacters(in: .whitespaces)
        req.customInstructions = [style.isEmpty ? "" : "Writing style: \(style).",
                                  settings.customInstructions, policy.customInstructions]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    /// Pause suggestions for `minutes`, or indefinitely if nil, until `resume()`.
    func pause(minutes: Int?) {
        pausedUntil = minutes.map { Date().addingTimeInterval(TimeInterval($0 * 60)) } ?? .distantFuture
        discardSensitiveState()
    }

    func resume() {
        pausedUntil = nil
    }

    /// Active per-app pause for the frontmost app, if any (for the menu).
    func frontmostAppPause() -> (bundleId: String, until: Date)? {
        guard let bid = AccessibilityBridge.frontmostBundleId(),
              let until = pausedApps[bid], Date() < until else { return nil }
        return (bid, until)
    }

    /// Pause suggestions in the frontmost app for `minutes`.
    func pauseFrontmostApp(minutes: Int) {
        guard let bid = AccessibilityBridge.frontmostBundleId() else { return }
        pausedApps[bid] = Date().addingTimeInterval(TimeInterval(minutes * 60))
        discardSensitiveState()
        Log.shared.info("engine.suggestions_paused")
    }

    func resumeFrontmostAppPause() {
        if let bid = AccessibilityBridge.frontmostBundleId() { pausedApps[bid] = nil }
    }

    var isPaused: Bool {
        guard let until = pausedUntil else { return false }
        return Date() < until
    }

    func stop() {
        monitor.stop()
        clearSuggestion()
        if let workspaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(workspaceObserver)
            self.workspaceObserver = nil
        }
        if let scrollMonitor {
            NSEvent.removeMonitor(scrollMonitor)
            self.scrollMonitor = nil
        }
        if let mouseMonitor {
            NSEvent.removeMonitor(mouseMonitor)
            self.mouseMonitor = nil
        }
        accessoryToggleObserver?.cancel()
        accessoryToggleObserver = nil
        contentSettingsObserver?.cancel()
        contentSettingsObserver = nil
        discardSensitiveState()
        accessory.hide()
        HotKeyCenter.shared.setActive([])
        isRunning = false
    }

    // MARK: - Callback wiring

    private func wireCallbacks() {
        monitor.shouldObserveInput = {
            MainActor.assumeIsolated {
                self.observedInputOrigin = self.currentSurface()
                return self.observedInputOrigin != nil
            }
        }
        accessory.onClick = {
            NotificationCenter.default.post(name: .tabTypeOpenSettings, object: nil)
        }
        // The tap holds the key until it returns: read only what must be read
        // BEFORE the app sees the key, then let it through and do the rest.
        monitor.onEdit = { chars, isDeletion, keyCode, timestamp in
            MainActor.assumeIsolated {
                guard let origin = self.observedInputOrigin else { return }
                self.observedInputOrigin = nil
                if !chars.isEmpty || isDeletion || keyCode == 9 {   // V can paste text with no Unicode keystroke
                    self.trackWriting(in: origin)
                    self.writingDraft?.latest = nil
                }
                self.beforeEditDelivered(in: origin)
                self.recordKeystroke(chars: chars, isDeletion: isDeletion, at: timestamp)
                DispatchQueue.main.async {
                    guard ContentAccessPolicy.isCurrent(origin) else { return }
                    self.handleEdit(chars: chars, isDeletion: isDeletion, origin: origin)
                }
            }
        }
        monitor.handleControlKey = { keyCode, flags in
            MainActor.assumeIsolated {
                defer { self.refreshHotKeys() }
                let decision = self.handleControlKey(keyCode: keyCode, flags: flags, authorized: self.observedInputOrigin)
                switch decision {
                case .notControl: break
                default: self.observedInputOrigin = nil
                }
                return decision
            }
        }
        monitor.isHotKey = { keyCode, flags in
            MainActor.assumeIsolated { self.isHotKeyManaged(keyCode: keyCode, flags: flags) }
        }
        HotKeyCenter.shared.onPress = { binding in self.handleHotKey(binding) }
        HotKeyCenter.shared.onConflict = { [weak self] binding in
            // Say so once instead of failing silently: without its hotkey TabType
            // can't act on that key.
            // Don't change hotkey registrations inside setActive's own loop.
            DispatchQueue.main.async {
                guard let self, self.isRunning else { return }
                let window = AccessibilityBridge.focusedElement().flatMap { ContextReader.windowRect(of: $0) }
                self.clearSuggestion()
                self.overlay.showNotice(text: "\(binding.displayString) is in use. Choose another key in TabType Settings → Shortcuts.",
                                        windowRect: window)
                DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in
                    guard let self, self.currentSuggestion == nil else { return }
                    self.overlay.hide()
                }
            }
        }
    }

    // MARK: - Hotkeys

    /// Keys acted on through system hotkeys: shortcuts always; accept and dismiss
    /// while there is something to accept or dismiss; picker keys while a picker
    /// is open. Taken from the app ONLY then (Cotypist's listen-only design).
    private func desiredHotKeys() -> Set<KeyBinding> {
        var keys = Set([settings.toggleKey, settings.forceActivateKey, settings.appPauseKey,
                        settings.wordAlternativesKey].filter(\.isSet))
        if spellingUndo != nil { keys.insert(KeyBinding(keyCode: 51, modifiers: 0)) }
        let visible = visibleSuggestion != nil
        if visible || inlineCommand.isActive {
            let origin = suggestionAnchor?.origin ?? activeSurface
            let tabDisabled = AppPolicyStore.policy(forBundleId: origin?.bundleId, host: origin?.host).disableTabKey
            for key in [settings.acceptWordKey, settings.acceptAllKey] where key.isSet {
                if tabDisabled && key.keyCode == 48 { continue }
                keys.insert(key)
                // ⌥ + the key sends the plain key on (a real Tab with a ghost up).
                let option = CGEventFlags.maskAlternate.rawValue
                if visible, key.modifiers & option == 0 {
                    keys.insert(KeyBinding(keyCode: key.keyCode, modifiers: key.modifiers | option))
                }
            }
            if settings.dismissKey.isSet { keys.insert(settings.dismissKey) }
        }
        if inlineCommand.isActive {
            keys.insert(KeyBinding(keyCode: 126, modifiers: 0))   // ↑ / ↓ in the emoji picker
            keys.insert(KeyBinding(keyCode: 125, modifiers: 0))
        }
        if alternatives.isActive {
            keys.insert(KeyBinding(keyCode: 53, modifiers: 0))
            for (index, code) in [18, 19, 20, 21].enumerated() where alternatives.candidate(at: index + 1) != nil {
                keys.insert(KeyBinding(keyCode: code, modifiers: 0))
            }
        }
        return keys
    }

    private func refreshHotKeys() {
        guard isRunning else { return }
        HotKeyCenter.shared.setActive(desiredHotKeys())
    }

    /// The tap ignores these: they're acted on only through hotkeys, so a key the
    /// app also received is never acted on twice.
    private func isHotKeyManaged(keyCode: Int64, flags: CGEventFlags) -> Bool {
        // The tap is listen-only. Temporarily register plain Backspace as a
        // system hotkey, and release it as soon as another key is pressed.
        if keyCode != 51 || !flags.intersection(KeyBinding.relevantMask).isEmpty
            || !HotKeyCenter.shared.isRegistered(keyCode: keyCode, flags: flags) {
            cancelSpellingUndo()
        }
        let suggestionKeys = [settings.acceptWordKey, settings.acceptAllKey, settings.dismissKey]
        if suggestionKeys.contains(where: { $0.matches(keyCode: keyCode, flags: flags) }) {
            // An unclaimed Tab or Escape reaches the host. Cancel a pending
            // placement so it can't appear at the old location afterwards.
            if !HotKeyCenter.shared.isRegistered(keyCode: keyCode, flags: flags),
               currentSuggestion != nil || inFlight != nil || debounceWork != nil {
                clearSuggestion()
            }
            return true
        }
        let shortcuts = [settings.toggleKey, settings.forceActivateKey, settings.appPauseKey, settings.wordAlternativesKey]
        if shortcuts.contains(where: { $0.matches(keyCode: keyCode, flags: flags) }) { return true }
        return HotKeyCenter.shared.isRegistered(keyCode: keyCode, flags: flags)
    }

    /// A hotkey fired: act on it, or hand the key back to the app untouched.
    private func handleHotKey(_ binding: KeyBinding) {
        let flags = CGEventFlags(rawValue: binding.modifiers)
        if binding.keyCode == 51, binding.modifiers == 0, let pending = spellingUndo {
            cancelSpellingUndo()
            if !undoSpelling(pending.edit, in: pending.origin) {
                dropPendingEdits()
                clearSuggestion()
                buffer = ""
                HotKeyCenter.shared.suspend(binding)
                HotKeyCenter.repost(keyCode: binding.keyCode, flags: flags)
            }
            return
        }
        cancelSpellingUndo()
        let decision = handleControlKey(keyCode: Int64(binding.keyCode), flags: flags)
        switch decision {
        case .swallow:
            break
        case .passthrough, .notControl:
            HotKeyCenter.shared.suspend(binding)
            HotKeyCenter.repost(keyCode: binding.keyCode, flags: flags)
        case .passthroughStrippingOption:
            HotKeyCenter.shared.suspend(binding)
            HotKeyCenter.repost(keyCode: binding.keyCode, flags: flags.subtracting(.maskAlternate))
        }
        DispatchQueue.main.async { self.refreshHotKeys() }
    }

    /// Map a keydown against configured shortcut bindings and navigation keys.
    private func handleControlKey(keyCode: Int64, flags: CGEventFlags,
                                  authorized: ContentAccessPolicy.Snapshot? = nil) -> ControlDecision {
        // Global controls must remain usable even when content access is denied.
        if settings.toggleKey.matches(keyCode: keyCode, flags: flags) {
            settings.isEnabled.toggle()
            discardSensitiveState()
            return .swallow
        }
        if settings.appPauseKey.matches(keyCode: keyCode, flags: flags) {
            if let bid = AccessibilityBridge.frontmostBundleId() {
                if frontmostAppPause() != nil { pausedApps[bid] = nil }
                else { pausedApps[bid] = Date().addingTimeInterval(5 * 60) }
            }
            discardSensitiveState()
            return .swallow
        }
        guard let origin = authorized ?? currentSurface() else { return .passthrough }
        let policy = AppPolicyStore.policy(forBundleId: origin.bundleId, host: origin.host)
        // Word-alternatives panel intercepts digits/Escape while open.
        if alternatives.isActive {
            let digitKeys: [Int64: Int] = [18: 1, 19: 2, 20: 3, 21: 4]   // 1-4 row keys
            if let index = digitKeys[keyCode], let word = alternatives.candidate(at: index) {
                if alternativesReplaceSelection {
                    replaceSelection(with: word)
                } else {
                    insertAlternative(word)
                }
                return .swallow
            }
            alternatives.hide()
            if keyCode == 53 { return .swallow }   // Esc: just close
            // Any other key closes the panel and proceeds normally.
        }
        if settings.wordAlternativesKey.matches(keyCode: keyCode, flags: flags) {
            showWordAlternatives()
            return .swallow
        }

        // Force-activate: one-shot bypass of the prediction gates (short input,
        // mid-line policy, chat-panels-only) — Cotypist's Ctrl+`.
        if settings.forceActivateKey.matches(keyCode: keyCode, flags: flags) {
            forceNextPrediction = true
            runPrediction()
            forceNextPrediction = false
            return .swallow
        }
        // Per-app override: some apps need Tab to keep its native meaning (e.g. IDEs).
        let tabDisabled = keyCode == 48 && policy.disableTabKey
        // ⌥+accept-key sends the REAL key through (form navigation with a ghost up).
        let optionPassthrough = flags.contains(.maskAlternate)
            && !CGEventFlags(rawValue: settings.acceptWordKey.modifiers).contains(.maskAlternate)
            && !CGEventFlags(rawValue: settings.acceptAllKey.modifiers).contains(.maskAlternate)

        // Accept whole suggestion.
        if settings.acceptAllKey.matches(keyCode: keyCode, flags: flags.subtracting(optionPassthrough ? .maskAlternate : [])) {
            if optionPassthrough { clearSuggestion(); return .passthroughStrippingOption }
            if tabDisabled { return .passthrough }
            return acceptCurrent(whole: true) ? .swallow : .passthrough
        }
        // Accept a word (or an inline command). Honors the "accept whole" preference.
        if settings.acceptWordKey.matches(keyCode: keyCode, flags: flags.subtracting(optionPassthrough ? .maskAlternate : [])) {
            if optionPassthrough { clearSuggestion(); return .passthroughStrippingOption }
            if tabDisabled { return .passthrough }
            return acceptCurrent(whole: false) ? .swallow : .passthrough
        }
        // Dismiss.
        if settings.dismissKey.matches(keyCode: keyCode, flags: flags) {
            if inlineCommand.isActive || visibleSuggestion != nil {
                if inlineCommand.isActive {
                    inlineCommand.cancel()
                } else if let anchor = suggestionAnchor, anchor.origin.matchesSurface(origin) {
                    session.dismiss(before: anchor.before, after: anchor.after)
                }
                clearSuggestion()
                if settings.escapeBehavior == "pause" {
                    pausedUntil = Date().addingTimeInterval(5)   // brief pause after Esc
                }
                return .swallow
            }
            return .passthrough
        }
        // While an emoji picker is active, Up/Down cycle the highlighted candidate
        // instead of cancelling the session and moving the real caret.
        if inlineCommand.isActive, keyCode == 126 || keyCode == 125 {
            let delta = keyCode == 126 ? -1 : 1
            if inlineCommand.moveSelection(by: delta, caretRect: {
                AccessibilityBridge.focusedElement().flatMap { AccessibilityBridge.caretRect(of: $0) }
            }) {
                return .swallow
            }
        }
        // Back, forward and new-chat shortcuts can reuse the same text field
        // without a focus notification. They are navigation, not empty edits.
        if origin.isConversation, origin.conversation == nil,
           Self.isChatNavigation(keyCode: keyCode, flags: flags) {
            resetConversationContext()
            return .passthrough
        }
        // Undo is processed by the host. Read the resulting field on the
        // next edit instead of applying a guessed deletion to our local copy.
        if keyCode == kVK_ANSI_Z, flags.intersection(KeyBinding.relevantMask) == .maskCommand {
            session.noteDeletion()
            dropPendingEdits()
            clearSuggestion()
            writingDraft?.latest = nil
            scheduleWritingRead(in: origin)
            return .passthrough
        }
        // Navigation / editing keys that invalidate a shown suggestion but pass through.
        let navKeys: Set<Int64> = [36, 76, 123, 124, 125, 126, 116, 121, 115, 119] // enter, arrows, page/home/end
        if navKeys.contains(keyCode) {
            if inlineCommand.isActive { inlineCommand.cancel() }
            if origin.isConversation, keyCode == 36 || keyCode == 76, !flags.contains(.maskShift) {
                watchForSend(in: origin)
            }
            dropPendingEdits()   // the caret moves, or the message is sent
            clearSuggestion()
            return .passthrough
        }
        return .notControl
    }

    nonisolated static func isChatNavigation(keyCode: Int64, flags: CGEventFlags) -> Bool {
        if flags.contains(.maskControl), keyCode == kVK_Tab { return true }
        guard flags.contains(.maskCommand) else { return false }
        switch Int(keyCode) {
        case kVK_ANSI_LeftBracket, kVK_ANSI_RightBracket, kVK_ANSI_N, kVK_ANSI_T: return true
        case kVK_ANSI_O: return flags.contains(.maskShift)
        case kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow: return flags.contains(.maskAlternate)
        default: return false
        }
    }

    // MARK: - Editing

    /// An edit is about to reach the field (a keystroke the tap sees first, or text
    /// we insert): stamp the clock and remember the caret BEFORE it lands —
    /// presentation knows the field has caught up once the caret leaves it.
    private func markEdit() {
        lastKeystrokeAt = Date()
        caretAnchor = AccessibilityBridge.focusedElement().flatMap { AccessibilityBridge.caretRect(of: $0) }
    }

    /// In the tap, before the key reaches the app: the clock, the caret and the
    /// text length as they are BEFORE the edit.
    private func beforeEditDelivered(in origin: ContentAccessPolicy.Snapshot) {
        lastKeystrokeAt = Date()
        caretAnchor = AccessibilityBridge.caretRect(of: origin.element)
        pendingBaselineLen = AccessibilityBridge.textLength(of: origin.element)
    }

    private func handleEdit(chars: String, isDeletion: Bool, origin: ContentAccessPolicy.Snapshot) {
        defer { refreshHotKeys() }   // an inline command may have opened or closed
        scheduleWritingRead(in: origin)
        let bundleId = origin.bundleId
        let policy = AppPolicyStore.policy(forBundleId: bundleId, host: origin.host)
        // Freeze screen captures while typing (see ScreenContextProvider), and
        // capture once the typing pauses — otherwise a long message keeps the
        // context from before it started.
        ScreenContextProvider.shared.lastEditAt = lastKeystrokeAt
        pauseCapture?.cancel()
        let capture = DispatchWorkItem { [weak self] in
            guard let self, ContentAccessPolicy.isCurrent(origin) else { return }
            if (self.settings.useScreenContext || policy.transcriptViaAX) && policy.includesScreenContext
                && !PowerMonitor.shared.shouldPauseCapture {
                ScreenContextProvider.shared.refreshIfStale(origin: origin)
            }
        }
        pauseCapture = capture
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.1, execute: capture)
        // Track focus changes to reset the fallback buffer and enable enhanced
        // accessibility for Electron/Chromium apps (Slack, VS Code, browsers…).
        let pid = origin.pid
        if pid != lastFocusedPID {
            lastFocusedPID = pid
            buffer = ""
            dropPendingEdits()
            if pid != 0 { AccessibilityBridge.enableEnhancedAccessibility(pid: pid) }
            updateAccessoryButton()

            // Kick off screen-memory capture right away on focus change rather than
            // waiting for the next runPrediction() cycle — otherwise the very first
            // suggestion in a freshly-focused window has no completed capture yet.
            if (settings.useScreenContext || policy.transcriptViaAX) && policy.includesScreenContext {
                ScreenContextProvider.shared.refreshIfStale(origin: origin)
            }
        }

        // Maintain fallback buffer.
        if isDeletion {
            session.noteDeletion()
            if !buffer.isEmpty { buffer.removeLast() }
        } else {
            buffer += chars
        }

        // Inline commands (:emoji / macro) take priority over LLM suggestions.
        let commandActive = inlineCommand.handleEdit(
            chars: chars, isDeletion: isDeletion,
            caretRect: {
                AccessibilityBridge.focusedElement().flatMap { AccessibilityBridge.caretRect(of: $0) }
            })
        if commandActive {
            clearSuggestion()
            return
        }

        // Type-through: when the user types exactly what the ghost predicts, keep
        // the suggestion and shrink it in place instead of killing and regenerating
        // it — stable, instant, and zero model calls for matching keystrokes.
        if !isDeletion, let previous = currentSuggestion, let remainder = session.typeThrough(chars) {
            if remainder.first?.isLetter != true { suggestionAnchor?.requiresRepair = false }
            advanceSuggestionAnchor(by: chars)
            // Move the ghost past the typed characters right away (their width in
            // the field's font); the settled caret then confirms the position.
            if !overlay.isShowing(previous) || !overlay.advance(typed: chars, remainder: remainder) { overlay.hide() }
            presentWhenSettled(suggestion: remainder, isNewSuggestion: false, allowWrap: shownAllowWrap)
            return
        }

        // Any other edit invalidates the shown suggestion. Typing (not deleting)
        // keeps a running generation alive for splicing.
        clearSuggestion(keepGeneration: !isDeletion)

        guard policy.isEnabled,
              settings.isEnabled(forBundleId: bundleId) else {
            // Once per disable, not per keystroke — a silently-dead engine has
            // repeatedly masqueraded as "autocomplete is broken".
            if !loggedDisabled {
                loggedDisabled = true
                Log.shared.info("engine.suggestions_inactive_for")
            }
            return
        }
        loggedDisabled = false

        // On a word boundary: replace an emoticon, else autocorrect the finished word.
        // Never autocorrect a code editor's main surface (identifiers aren't typos).
        let autocorrectAllowed = allowsAutocorrect(policy, in: origin)
        if !isDeletion, let ch = chars.last, ch == " " || ch == "\n" {
            if !(settings.emoticonsEnabled && replaceEmoticon(boundary: ch)), autocorrectAllowed {
                maybeAutocorrect(in: origin)
            }
        }

        guard router.current.isReady else { return }

        // The pre-keystroke text length, read in the tap (see `beforeEditDelivered`).
        // We poll until it changes.
        hostBaselineLen = pendingBaselineLen

        schedulePrediction()
    }

    /// The Cotypist presentation rule (observed live): NEVER paint a ghost while
    /// keys are streaming — Electron caret bounds lag ~0.3-0.5s during a burst, so
    /// mid-burst placement lands on stale coordinates and overlaps typed text.
    /// Waits until the typing has paused for the app's settle delay, re-reads the
    /// caret THEN, and presents. A newer keystroke re-arms the wait; a changed
    /// suggestion aborts it.
    private func presentWhenSettled(suggestion: String, isNewSuggestion: Bool,
                                    allowWrap: Bool = false, minSettle: TimeInterval? = nil,
                                    earlyOnCaretMove: Bool = true) {
        // A remainder being Tabbed through is protected — a NEW suggestion must
        // never steal its display slot (re-presents of the remainder itself come
        // through with isNewSuggestion: false).
        // Register immediately: any keystroke during the wait clears/replaces it
        // (clearSuggestion / type-through), aborting the scheduled presentation.
        guard session.register(suggestion, isNew: isNewSuggestion) else {
            Statistics.shared.record(.heldForRemainder)
            return
        }
        if isNewSuggestion { awaitingFirstPaint = true }
        let pendingPresentation = session.ghost
        guard let origin = suggestionAnchor?.origin else { clearSuggestion(); return }
        let policy = AppPolicyStore.policy(forBundleId: origin.bundleId, host: origin.host)
        // Electron bounds lag ~0.3s after the last keystroke; 0.4s matches the
        // observed Cotypist timing, with the occupancy/ink-band guards as backstop.
        // The settle time is a DEADLINE, not a wait: the caret is ready as soon as
        // it has left where it was before the last keystroke (native apps: one
        // read; Electron, whose bounds trail the text: two matching reads).
        let deadline: TimeInterval = minSettle ?? (policy.laggyCaret ? 0.4 : 0.12)
        let keystrokeAt = lastKeystrokeAt
        var previous: CGRect?
        var placed = false
        var retries = 0
        observeFocusedField()

        func attempt() {
            guard !placed, session.ghost == pendingPresentation, keystrokeAt == lastKeystrokeAt else { return }
            let element = AccessibilityBridge.focusedElement()
            let caretRect = element.flatMap { AccessibilityBridge.caretRect(of: $0) }
            let elapsed = Date().timeIntervalSince(keystrokeAt)
            var ready = elapsed >= deadline
            // The app's caret reached where our pending keystrokes put it.
            // Re-placing a ghost already on screen: the caret's bounds must have
            // left where it was painted too (WebKit updates the caret index
            // before its bounds, and the stale rect would paint over the insert).
            let boundsMoved = isNewSuggestion || caretRect.map { rect in
                lastPaintedCaret.map { Self.caretMoved(rect, from: $0) } ?? true } == true
            if !ready, earlyOnCaretMove, let caretRect, let expected = expectedCaret, boundsMoved,
               let element, AccessibilityBridge.caretOffset(of: element) == expected {
                ready = !policy.laggyCaret || previous.map { Self.sameCaret($0, caretRect) } == true
                previous = caretRect
            } else if !ready, earlyOnCaretMove, expectedCaret == nil, let caretRect, let anchor = caretAnchor,
               Self.caretMoved(caretRect, from: anchor) {
                ready = !policy.laggyCaret || previous.map { Self.sameCaret($0, caretRect) } == true
                previous = caretRect
            }
            guard ready else {
                pendingPlacement = attempt
                DispatchQueue.main.asyncAfter(deadline: .now() + min(0.016, max(0.001, deadline - elapsed))) {
                    attempt()
                }
                return
            }
            // Retry plan: no caret from the app yet — ask again (40 / 80 / 160ms)
            // before deciding whether the suggestion can be shown.
            if caretRect == nil, retries < 3, element != nil {
                let delay = 0.04 * Double(1 << retries)
                retries += 1
                pendingPlacement = attempt
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                    // Only the deadline elapsed; the attempt must not be dropped
                    // as stale by a keystroke check it already passed.
                    attempt()
                }
                return
            }
            placed = true
            pendingPlacement = nil
            let windowRect = element.flatMap { ContextReader.windowRect(of: $0) }
            present(suggestion: suggestion, inlineCaret: caretRect, windowRect: windowRect,
                    policy: policy, isNewSuggestion: isNewSuggestion, allowWrap: allowWrap)
        }
        attempt()
    }

    /// A keystroke (or our own insert) reaching the field at `at` (uptime ns).
    private func recordKeystroke(chars: String, isDeletion: Bool, at: UInt64) {
        guard let read = fieldRead else { return }
        guard at > read.at else { return }   // the latest read may already contain it
        if !isDeletion {
            // Only plain text keeps the copy exact; anything else re-reads AX.
            guard !chars.isEmpty,
                  !chars.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) && $0 != "\n" && $0 != "\r" })
            else { dropPendingEdits(); return }
        }
        pendingKeys.append(PendingKey(chars: chars.replacingOccurrences(of: "\r", with: "\n"),
                                      deletion: isDeletion, at: at))
    }

    nonisolated static func uptimeNow() -> UInt64 { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) }

    private static func applying(_ keys: [PendingKey], to text: String, limit: Int) -> String {
        var t = text
        for k in keys {
            if k.deletion { if !t.isEmpty { t.removeLast() } } else { t += k.chars }
        }
        return t.count > limit ? String(t.suffix(limit)) : t
    }

    /// A fresh AX read of the text before the caret, taken at `readAt`: confirm
    /// the queued keystrokes it already shows and return the text with the rest.
    private func reconcile(axInput: String, readAt: UInt64, element: AXUIElement) -> String {
        let caret = AccessibilityBridge.caretOffset(of: element)
        if let read = fieldRead {
            // Keys typed before the read may or may not be in it: find how many
            // of them (in order) turn the previous read into this one.
            let candidates = pendingKeys.prefix { $0.at < readAt }
            var matched: Int? = read.text == axInput ? 0 : nil
            var text = read.text
            for (i, key) in candidates.enumerated() {
                text = Self.applying([key], to: text, limit: expectedLimit)
                if text == axInput { matched = i + 1 }
            }
            if let matched {
                pendingKeys.removeFirst(matched)
            } else {
                if !pendingKeys.isEmpty {
                    Log.shared.debug("engine.pending_edits_field_differs_from_the_local_copy_re_reading")
                }
                pendingKeys.removeAll { $0.at < readAt }
            }
        } else {
            pendingKeys.removeAll()
        }
        fieldRead = FieldRead(text: axInput, caret: caret, at: readAt)
        return expectedInput ?? axInput
    }

    /// Forget the local copy (focus/caret moved, text changed elsewhere).
    private func dropPendingEdits() {
        fieldRead = nil
        pendingKeys.removeAll()
        scheduleSeedRead()
    }

    /// Once the field has settled after a drop (focus, click, Return), read it
    /// again: the next keystroke then has a local copy to predict from at once,
    /// instead of waiting up to 0.4s for the app to show it.
    private func scheduleSeedRead() {
        seedRead?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, ContentAccessPolicy.current() != nil, self.fieldRead == nil,
                  Date().timeIntervalSince(self.lastKeystrokeAt) > 0.15,   // typing: the prediction reads it
                  let element = AccessibilityBridge.focusedElement(),
                  !AccessibilityBridge.isSecureField(element),
                  let full = AccessibilityBridge.stringValue(of: element) else { return }
            let readAt = Self.uptimeNow()
            let caret = AccessibilityBridge.caretOffset(of: element)
            let before = AccessibilityBridge.split(full, caretUTF16: caret).before
            self.fieldRead = FieldRead(text: String(before.suffix(self.expectedLimit)), caret: caret, at: readAt)
            Log.shared.debug("engine.pending_edits_read_the_field_ahead_of_typing")
        }
        seedRead = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: work)
    }

    /// Line-height cache: the caret height each field usually reports. A caret
    /// far taller or shorter than that (an inflated CSS line box for one
    /// keystroke, a half-laid-out line) keeps its centre but gets the usual
    /// height; a new height that persists three times becomes the usual one.
    private var lineHeights: [String: (height: CGFloat, strikes: Int)] = [:]

    private func normalizedLineHeight(_ caret: CGRect) -> CGRect {
        guard caret.height > 2, let element = AccessibilityBridge.focusedElement() else { return caret }
        let frame = AccessibilityBridge.elementFrame(of: element)
        let key = "\(AccessibilityBridge.frontmostBundleId() ?? "?")|\(Int(frame?.minX ?? 0)),\(Int(frame?.width ?? 0))"
        guard let usual = lineHeights[key] else {
            lineHeights[key] = (caret.height, 0)
            return caret
        }
        if caret.height <= usual.height * 1.6, caret.height >= usual.height * 0.6 {
            lineHeights[key] = (usual.height * 0.8 + caret.height * 0.2, 0)
            return caret
        }
        if usual.strikes + 1 >= 3 {
            lineHeights[key] = (caret.height, 0)   // the field really changed
            return caret
        }
        lineHeights[key] = (usual.height, usual.strikes + 1)
        Log.shared.debug("engine.placement_caret_height")
        return CGRect(x: caret.minX, y: caret.midY - usual.height / 2, width: caret.width, height: usual.height)
    }

    // MARK: - Labs: pickers after a pause

    private var labsTimer: DispatchWorkItem?

    /// An idle inline suggestion must stay inline, even with Labs enabled.
    private func scheduleAlternativesAfterPause(for suggestion: String) {
        guard settings.alternativesAfterDelay, overlay.isShowingBubble,
              let anchor = suggestionAnchor, let ghost = session.ghost else { return }
        labsTimer?.cancel()
        let typedAt = lastKeystrokeAt
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.settings.alternativesAfterDelay, self.overlay.isShowingBubble,
                  self.visibleSuggestion == suggestion, self.session.ghost == ghost,
                  self.lastKeystrokeAt == typedAt, !self.alternatives.isActive,
                  ContentAccessPolicy.isCurrent(anchor.origin) else { return }
            let policy = AppPolicyStore.policy(forBundleId: anchor.origin.bundleId, host: anchor.origin.host)
            guard let field = self.currentFieldText(in: anchor.origin, policy: policy),
                  !field.hasSelection, field.input == anchor.before, field.afterCursor == anchor.after,
                  SuggestionPresentation.resolve(line: CaretLine(after: field.afterCursor), hasCaret: true,
                    hasSelection: false, style: policy.suggestionDisplayStyle ?? self.settings.suggestionDisplayStyle,
                    mirror: policy.textMirror) == .bubble else { return }
            self.showWordAlternatives(automatic: true)
        }
        labsTimer = work
        DispatchQueue.main.asyncAfter(deadline: .now() + settings.labsDelay, execute: work)
    }

    /// "Suggest synonyms for a selected word after a pause": the field reported a
    /// selection change; offer synonyms if one word stays selected.
    private func selectionChanged() {
        guard let origin = ContentAccessPolicy.current() else { discardSensitiveState(); return }
        guard settings.synonymsAfterDelay, let element = AccessibilityBridge.focusedElement(),
              let selection = AccessibilityBridge.selection(of: element) else { return }
        let word = selection.selected.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (2...40).contains(word.count), !word.contains(" "), !word.contains("\n") else { return }
        labsTimer?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, ContentAccessPolicy.isCurrent(origin), !self.alternatives.isActive,
                  let el = AccessibilityBridge.focusedElement(),
                  AccessibilityBridge.selection(of: el)?.selected.trimmingCharacters(in: .whitespacesAndNewlines) == word
            else { return }
            self.showWordAlternatives()
        }
        labsTimer = work
        DispatchQueue.main.asyncAfter(deadline: .now() + settings.labsDelay, execute: work)
    }

    /// Watch the focused field's own notifications (re-created when focus moves).
    private func observeFocusedField() {
        guard let access = ContentAccessPolicy.current() else { fieldObserver = nil; return }
        let element = access.element
        if let current = fieldObserver, CFEqual(current.element, element) { return }
        var pid: pid_t = 0
        AXUIElementGetPid(element, &pid)
        fieldObserver = AXFieldObserver(pid: pid, element: element) { [weak self] notification in
            MainActor.assumeIsolated {
                guard let self else { return }
                if notification == kAXValueChangedNotification as String,
                   self.pendingSend != nil || (!access.isConversation && self.writingDraft != nil),
                   let now = ContentAccessPolicy.current(), access.matchesSurface(now) {
                    self.confirmMessage(in: now)
                    if !now.isConversation { self.refreshWritingDraft(in: now) }
                }
                self.pendingPlacement?()
                self.selectionChanged()
            }
        }
    }

    /// The caret has left `anchor` (a typed or deleted character moved it).
    nonisolated static func caretMoved(_ caret: CGRect, from anchor: CGRect) -> Bool {
        abs(caret.maxX - anchor.maxX) >= 0.5 || abs(caret.minY - anchor.minY) >= 0.5
    }

    nonisolated static func sameCaret(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.maxX - b.maxX) < 0.5 && abs(a.minY - b.minY) < 0.5 && abs(a.height - b.height) < 0.5
    }

    /// Wait for the keystroke to appear in the AX tree (host-publish), then predict.
    /// Polls on the main run loop without blocking; a token cancels stale schedules.
    private func schedulePrediction() {
        debounceWork?.cancel()
        scheduleToken += 1
        let token = scheduleToken
        let start = Date()

        func poll(_ delay: Double) {
            let work = DispatchWorkItem { [weak self] in
                guard let self, token == self.scheduleToken else { return }
                let elapsed = Date().timeIntervalSince(start)
                // With a local copy of the field, there's nothing to wait for.
                if self.expectedInput != nil || self.hostPublished() || elapsed > 0.4 {
                    self.runPrediction()
                } else {
                    poll(0.025)
                }
            }
            debounceWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        }

        // Every app predicts as soon as the keystroke lands in the field: a newer
        // keystroke cancels the generation in flight (the engine's request gate),
        // so mid-burst requests never queue up behind each other, and the
        // stale-result guard drops anything the field has moved past.
        poll(0.02)
    }

    /// If the token just before the boundary is a known emoticon (":-)"), replace it
    /// with the emoji. Returns true if a replacement was made.
    private func replaceEmoticon(boundary: Character) -> Bool {
        guard let origin = ContentAccessPolicy.current() else { return false }
        guard buffer.count >= 2 else { return false }
        let withoutBoundary = String(buffer.dropLast())
        guard let token = withoutBoundary.split(whereSeparator: { $0 == " " || $0 == "\n" }).last,
              let emoji = Emoticons.emoji(for: String(token)) else { return false }
        let deleteCount = token.count + 1   // token + boundary
        buffer = String(buffer.dropLast(deleteCount)) + emoji + String(boundary)
        DispatchQueue.main.async {
            guard ContentAccessPolicy.isCurrent(origin) else { self.discardSensitiveState(); return }
            self.dropPendingEdits()   // text changed other than by typing
            TextInserter.backspace(count: deleteCount)
            TextInserter.insert(emoji + String(boundary), strategy: .keystroke)
        }
        return true
    }

    private func allowsAutocorrect(_ policy: AppPolicy, in origin: ContentAccessPolicy.Snapshot) -> Bool {
        !policy.terminalAgentOnly && (policy.autocorrectOverride ?? settings.autocorrectEnabled)
            && allowedByChatPanelPolicy(policy, element: origin.element, bundleId: origin.bundleId)
    }

    private func cancelSpellingUndo() {
        inputRevision &+= 1
        undoExpiry?.cancel()
        undoExpiry = nil
        if spellingUndo != nil { spellingUndo = nil }
    }

    private func armSpellingUndo(_ change: SpellingChange, trailing: String, left: String, after: String,
                                 caret: Int, in origin: ContentAccessPolicy.Snapshot) {
        cancelSpellingUndo()
        let edit = SpellingUndo(change: change, trailing: trailing, left: String(left.suffix(80)),
                                after: after, caret: caret, created: Date())
        spellingUndo = (origin, edit)
        let expiry = DispatchWorkItem { [weak self] in self?.cancelSpellingUndo() }
        undoExpiry = expiry
        DispatchQueue.main.asyncAfter(deadline: .now() + SpellingUndo.lifetime, execute: expiry)
    }

    // Read actual host text, without replaying pending keystrokes. An unknown
    // selection or a changed surface must never authorize destructive edits.
    private func matchesSpelling(_ edit: SpellingUndo, in origin: ContentAccessPolicy.Snapshot,
                                 restored: Bool) -> Bool {
        guard ContentAccessPolicy.isCurrent(origin) else { return false }
        let field = ContextReader.gather(origin: origin, fallbackBuffer: "",
                                         inputChars: edit.left.count + max(edit.inserted.count, edit.replacement.count))
        return field.hasAccessibleText && !field.hasSelection
            && edit.matches(before: field.input, after: field.afterCursor,
                            selection: AccessibilityBridge.selectedTextRange(of: origin.element),
                            now: Date(), restored: restored)
            && ContentAccessPolicy.isCurrent(origin)
    }

    private func undoSpelling(_ edit: SpellingUndo, in origin: ContentAccessPolicy.Snapshot) -> Bool {
        guard matchesSpelling(edit, in: origin, restored: false) else { return false }
        let policy = AppPolicyStore.policy(forBundleId: origin.bundleId, host: origin.host)
        let bySelection = edit.inserted.count > 48 || edit.inserted.contains(where: \.isNewline)
            || edit.inserted.unicodeScalars.count != edit.inserted.count
        if bySelection {
            // Avoid a long stream of deletes, especially across paragraphs.
            var range = CFRange(location: edit.caret - edit.inserted.utf16.count, length: edit.inserted.utf16.count)
            guard let value = AXValueCreate(.cfRange, &range),
                  AXUIElementSetAttributeValue(origin.element, kAXSelectedTextRangeAttribute as CFString, value) == .success
            else { return false }
            guard ContentAccessPolicy.isCurrent(origin),
                  AccessibilityBridge.selectedTextRange(of: origin.element) == NSRange(location: range.location, length: range.length)
            else { return true }
        }
        clearSuggestion()
        session.noteDeletion()
        dropPendingEdits()
        markEdit()
        writingDraft?.latest = nil
        buffer = buffer.hasSuffix(edit.inserted) ? String(buffer.dropLast(edit.inserted.count)) + edit.replacement : ""
        if !bySelection { TextInserter.backspace(count: edit.inserted.count) }
        // The tail is already transformed for the host. Keep a typed space
        // exactly as it was, including in editors configured to use NBSP.
        if edit.trailing == " " || edit.trailing == "\n" {
            TextInserter.insert(edit.replacement, strategy: .keystroke)
        } else {
            TextInserter.insert(edit.replacement, policy: policy)
        }
        scheduleWritingRead(in: origin)

        // Count only explicit, confirmed reversals. A stale shortcut or an
        // editor rejecting synthetic input is not evidence of a preference.
        guard settings.recordWithoutAccepts || writingDraft?.accepted == true,
              let scope = spellingScope(in: origin) else { return true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            guard let self, self.matchesSpelling(edit, in: origin, restored: true),
                  self.spellingScope(in: origin) == scope else { return }
            let context = edit.left + edit.replacement
            guard SecretSanitizer.sanitize(context) == context else { return }
            WritingStore.shared.rejectCorrection(edit.change, scope: scope, language: self.settings.autocorrectLanguage)
        }
        return true
    }

    private func maybeAutocorrect(in origin: ContentAccessPolicy.Snapshot) {
        guard buffer.count >= 4, let last = buffer.last else { return }
        let word = String(buffer.dropLast().reversed().prefix(while: { !$0.isWhitespace }).reversed())
        guard (3...32).contains(word.count), word.allSatisfy(\.isLetter),
              !spellingPreferences(in: origin).protects(word) else { return }
        let boundary = String(last)
        let expected = word + boundary
        let revision = inputRevision
        SpellChecker.shared.correct(word, language: settings.autocorrectLanguage) { [weak self] corrected in
            guard let self, let corrected, self.inputRevision == revision,
                  ContentAccessPolicy.isCurrent(origin), self.buffer.hasSuffix(expected) else { return }
            let field = ContextReader.gather(origin: origin, fallbackBuffer: "", inputChars: 128)
            guard field.hasAccessibleText, !field.hasSelection, field.input.hasSuffix(expected),
                  let selection = AccessibilityBridge.selectedTextRange(of: origin.element), selection.length == 0,
                  ContentAccessPolicy.isCurrent(origin) else { return }
            let replacement = corrected + boundary
            self.clearSuggestion()
            self.buffer = String(self.buffer.dropLast(expected.count)) + replacement
            self.dropPendingEdits()
            self.markEdit()
            TextInserter.backspace(count: expected.count)
            TextInserter.insert(replacement, strategy: .keystroke)
            self.armSpellingUndo(SpellingChange(original: word, corrected: corrected), trailing: boundary,
                                 left: String(field.input.dropLast(expected.count)), after: field.afterCursor,
                                 caret: selection.location - expected.utf16.count + replacement.utf16.count, in: origin)
            self.scheduleWritingRead(in: origin)
            if self.router.current.isReady { self.schedulePrediction() }
            Log.shared.debug("engine.autocorrect")
        }
    }

    /// Trims the suggestion's tail when it duplicates the text already after the
    /// caret ("…later today?" suggested while "?" already follows → drop the "?").
    /// Longest overlap wins, capped to keep the scan cheap.
    nonisolated static func trimSuffixOverlap(_ suggestion: String, afterCursor: String) -> String {
        PredictionText.trimSuffixOverlap(suggestion, afterCursor: afterCursor)
    }

    /// Gate junk predictions: need at least a couple of meaningful characters and a
    /// sensible boundary (don't fire mid-URL or right after a bare `/@`).
    nonisolated static func shouldPredict(_ input: String) -> Bool {
        PredictionEligibility.shouldPredict(input)
    }

    /// True once the field's AX text reflects the latest keystroke (or AX text isn't
    /// available, in which case the keystroke buffer is the source of truth).
    private func hostPublished() -> Bool {
        guard let baseline = hostBaselineLen,
              let element = AccessibilityBridge.focusedElement(),
              let len = AccessibilityBridge.textLength(of: element) else {
            return true
        }
        // After a Tab-accept, synthesized multi-char inserts land incrementally —
        // wait for the whole insert, not just the first character.
        if let expected = hostExpectedLen { return len >= expected }
        return len != baseline
    }

    private func runPrediction() {
        guard let origin = currentSurface() else { return }
        let front = NSWorkspace.shared.frontmostApplication
        let frontApp = front?.processIdentifier == origin.pid ? front?.localizedName : nil
        let bundleId = origin.bundleId
        let policy = AppPolicyStore.policy(forBundleId: bundleId, host: origin.host)
        guard policy.isEnabled else { return }

        // The user is Tabbing through a suggestion word-by-word — the remainder
        // on screen must not be recomputed out from under them. But if the field
        // has emptied under the hold (message sent without a keystroke), the
        // remainder belongs to the sent text — drop it and continue normally.
        if session.isProtectingRemainder {
            let fieldText = AccessibilityBridge.stringValue(of: origin.element) ?? ""
            if fieldText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                clearSuggestion()
            } else {
                Statistics.shared.record(.heldForRemainder)
                return
            }
        }

        // Paused after Escape.
        if let until = pausedUntil, Date() < until { return }
        // On battery, "only on demand": suggestions just from the force-activate shortcut.
        if PowerMonitor.shared.onBattery, settings.batteryOnDemandOnly, !forceNextPrediction { return }

        let screenContextEnabled = (settings.useScreenContext || policy.transcriptViaAX)
            && policy.includesScreenContext
        if screenContextEnabled && !PowerMonitor.shared.shouldPauseCapture {
            ScreenContextProvider.shared.refreshIfStale(origin: origin)
        }
        expectedLimit = policy.inputContextChars ?? AppSettings.inputContextChars
        let readAt = Engine.uptimeNow()
        var ctx = ContextReader.gather(
            origin: origin,
            fallbackBuffer: buffer,
            inputChars: expectedLimit,
            wantsDocumentHead: policy.documentProfile)
        guard ContentAccessPolicy.isCurrent(origin) else { return }
        if ctx.hasAccessibleText {
            ctx.input = reconcile(axInput: ctx.input, readAt: readAt, element: origin.element)
            ctx.hasInput = !ctx.input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        guard !ctx.hasSelection else { clearSuggestion(); return }
        // Terminals: only an AI agent's prompt gets suggestions, and only its
        // input is continued (Cotypist hides completions otherwise).
        if policy.terminalAgentOnly {
            guard let typed = TerminalPrompt.input(before: ctx.input) else {
                if currentSuggestion != nil { clearSuggestion() }
                Log.shared.debug("engine.predict_skipped_no_agent_prompt_detected_in_the_terminal")
                return
            }
            ctx.input = typed
            ctx.afterCursor = ""
            ctx.hasInput = !typed.isEmpty
        }

        // Google Docs renders to canvas — AX text is unavailable until the user
        // enables its accessibility mode. Tell them ONCE how to fix it.
        if !settings.didShowGoogleDocsHint,
           let host = origin.host, WebsiteRule.matches(host: host, rule: "docs.google.com"), !ctx.hasAccessibleText {
            settings.didShowGoogleDocsHint = true
            overlay.showNotice(text: "In Google Docs, turn on View → Show accessibility (⌘⌥Z) to get suggestions.",
                               windowRect: ctx.focused.flatMap { ContextReader.windowRect(of: $0) })
            DispatchQueue.main.asyncAfter(deadline: .now() + 7) { [weak self] in
                guard let self, self.currentSuggestion == nil else { return }
                self.overlay.hide()
            }
            return
        }

        guard ctx.hasInput, forceNextPrediction || Engine.shouldPredict(ctx.input) else {
            // An empty field with a ghost still painted means the text left the
            // field without a keystroke (send click, programmatic clear) — the
            // suggestion belongs to text that no longer exists.
            if !ctx.hasInput, currentSuggestion != nil { clearSuggestion() }
            return
        }


        // Require an actual focused element — like Cotypist, never suggest when
        // nothing is focused/selected (even if the keystroke buffer has text, e.g.
        // from typing over a non-text control or between fields).
        guard ctx.focused != nil else {
            Log.shared.debug("engine.predict_skipped_no_focused_element")
            return
        }

        // Small fields (search boxes, single-word inputs) get no suggestions,
        // Cotypist's thresholds: ≥ 6400 pt² and at least 32pt tall or 300pt wide.
        if !policy.ignoreSizeThresholds, let f = ctx.focused, let frame = AccessibilityBridge.elementFrame(of: f),
           !Engine.fieldIsLargeEnough(frame) {
            Log.shared.debug("engine.predict_skipped_field_too_small")
            return
        }

        // Code editors: only sidebar chat inputs, never the main editor.
        guard allowedByChatPanelPolicy(policy, element: ctx.focused, bundleId: bundleId) else { return }

        if !forceNextPrediction, !policy.allowsMidLine, CaretLine(after: ctx.afterCursor) != .clear { return }
        if PredictionText.splitsWord(before: ctx.input, after: ctx.afterCursor) { return }

        // Read the cache once, after the input gates. The final query can
        // select a relevant older fact or the text closest to the caret.
        let screenCap = policy.screenContextCap ?? AppPolicyStore.defaultContextCap
        let screen = screenContextEnabled ? ScreenContextProvider.shared.context(
            for: origin, cap: screenCap, typed: ctx.input,
            extraQuery: [origin.conversation?.recipient, ctx.windowTitle, ctx.placeholder]
                .compactMap { $0 }.filter { !$0.isEmpty }) : nil
        let screenContext = screen?.text ?? ""
        if screenContextEnabled, screen == nil, policy.forceScreenContext, !forceNextPrediction,
           ScreenContextProvider.shared.isCapturing {
            if contextWaitStarted == nil { contextWaitStarted = Date() }
            if let started = contextWaitStarted, Date().timeIntervalSince(started) < 0.3 {
                if contextWait == nil {
                    let work = DispatchWorkItem { [weak self] in
                        guard let self else { return }
                        self.contextWait = nil
                        guard ContentAccessPolicy.isCurrent(origin) else { return }
                        self.schedulePrediction()
                    }
                    contextWait = work
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
                }
                Log.shared.debug("engine.predict_waiting_for_the_first_conversation_capture")
                return
            }
        }
        if screen != nil || forceNextPrediction { cancelContextWait() }

        let engine = router.current
        let clipboard = settings.useClipboardContext ? freshClipboardText() : ""
        var req = CompletionRequest(
            beforeCursor: ctx.input,
            afterCursor: ctx.afterCursor,
            screenContext: screenContext,
            clipboard: clipboard,
            documentStart: ctx.documentStart,
            screenIsConversation: screen?.source == .accessibility,
            screenRevision: screen?.revision,
            maxWords: settings.maxWords(for: policy, onBattery: PowerMonitor.shared.onBattery))
        applyWriterContext(&req, appName: frontApp, policy: policy)
        req.windowTitle = ctx.windowTitle
        req.fieldPlaceholder = ctx.placeholder
        req.recipient = origin.conversation?.recipient ?? ""
        req.learnsFromWriting = learnsFromWriting(in: origin)
        req.writingScope = writingScope(for: origin)
        if !forceNextPrediction, req == lastPredictedRequest { return }
        // Allow type-through reuse only when everything except the typed prefix matches.
        let onDemand = forceNextPrediction
        if !onDemand, let running = inFlight, req.extends(running.request) {
            deferredWhileInFlight = true
            return
        }
        lastPredictedRequest = req
        lastReq = req   // word-alternatives regeneration basis
        lastReqOrigin = origin
        Log.shared.debug("engine.predict_app")
        let startedAt = DispatchTime.now()
        inFlightCounter += 1
        let id = inFlightCounter
        inFlight = (req, id)

        Task { [weak self] in
            guard let self, self.inFlight?.id == id else { return }
            defer {
                if self.inFlight?.id == id {
                    self.inFlight = nil
                    if self.deferredWhileInFlight {
                        self.deferredWhileInFlight = false
                        if self.currentSuggestion == nil { self.schedulePrediction() }
                    }
                }
            }
            // A misspelled prefix alone doesn't tell us whether the completed
            // word can be repaired. Check the actual suffix before presentation.
            let preferences = self.spellingPreferences(in: origin)
            var needsRepair = false
            if self.settings.skipOnTypo, let (token, isPartial) = Engine.typoCheckToken(ctx.input),
               isPartial, !preferences.protects(token),
               Engine.partialMayBeTypo(token, context: ctx.input, screenContext: screenContext),
               await SpellChecker.shared.isLikelyTypo(
                   word: token, isPartial: isPartial, language: self.settings.autocorrectLanguage) {
                guard self.inFlight?.id == id, ContentAccessPolicy.isCurrent(origin) else { return }
                guard ctx.hasAccessibleText, self.allowsAutocorrect(policy, in: origin) else {
                    Statistics.shared.record(.gatedTypo)
                    return
                }
                needsRepair = true
            }
            guard self.inFlight?.id == id, ContentAccessPolicy.isCurrent(origin) else { return }
            Statistics.shared.record(.requested)
            let raw = await engine.complete(req)
            guard self.inFlight?.id == id, ContentAccessPolicy.isCurrent(origin) else { return }
            let suggestion = preferences.suggestion(before: ctx.input, raw: raw)
            self.handlePredictionResult(raw: suggestion, req: req, origin: origin, policy: policy,
                                        onDemand: onDemand, startedAt: startedAt, needsRepair: needsRepair)
        }
    }

    /// A half-typed word worth checking against the dictionary: long enough to
    /// judge, not capitalised (names), and not the start of any word already in
    /// the context (names and jargon the dictionary doesn't know).
    nonisolated static func partialMayBeTypo(_ partial: String, context: String, screenContext: String = "") -> Bool {
        PredictionText.partialMayBeTypo(partial, input: context, screen: screenContext)
    }

    /// Cotypist's minimum field size for suggestions.
    /// A hidden-input editor's caret-sized textarea doesn't say how big the
    /// editor is, so it passes.
    nonisolated static func fieldIsLargeEnough(_ frame: CGRect) -> Bool {
        if frame.width < 4 || frame.height < 4 { return true }
        return frame.width * frame.height >= 6400 && (frame.height >= 32 || frame.width >= 300)
    }

    /// What's left of `suggestion` (made for `requested`) once the field holds
    /// `current` — when the user typed exactly its start. nil when they typed
    /// something else, deleted, or used it up.
    nonisolated static func splice(_ suggestion: String, requested: String, current: String) -> String? {
        guard current != requested, current.hasPrefix(requested) else { return nil }
        let typed = current.dropFirst(requested.count)
        guard suggestion.hasPrefix(typed), suggestion.count > typed.count else { return nil }
        return String(suggestion.dropFirst(typed.count))
    }

    /// The token the typo gate should inspect: the trailing letter-run when the caret
    /// is mid-word (`isPartial`), or the last completed word right after a boundary.
    /// Returns nil when there's nothing meaningful to check (punctuation, digits…).
    nonisolated static func typoCheckToken(_ input: String) -> (String, Bool)? {
        guard let last = input.last else { return nil }
        if last.isLetter {
            let partial = String(input.reversed().prefix { $0.isLetter }.reversed())
            return partial.isEmpty ? nil : (partial, true)
        }
        guard last == " " || last == "\n" else { return nil }
        let trimmed = String(input.dropLast())
        guard let word = trimmed.split(whereSeparator: { $0 == " " || $0 == "\n" }).last else { return nil }
        let cleaned = String(word).trimmingCharacters(in: .punctuationCharacters)
        return cleaned.isEmpty ? nil : (cleaned, false)
    }

    /// Post-processing for a finished suggestion (already exact insertion text):
    /// after-cursor duplicate trim, staleness/remainder/repeat checks via the
    /// session, then presentation.
    private func handlePredictionResult(raw: String?, req: CompletionRequest, origin: ContentAccessPolicy.Snapshot,
                                        policy: AppPolicy, onDemand: Bool, startedAt: DispatchTime, needsRepair: Bool) {
        let elapsedMs = (DispatchTime.now().uptimeNanoseconds - startedAt.uptimeNanoseconds) / 1_000_000
        if settings.verboseLog {
            Log.shared.debug("engine.predict_raw_model_output_pre_post_processing")
        }
        // nil: superseded by newer input, below the confidence bar, or nothing likely.
        guard let raw, !raw.isEmpty else {
            Log.shared.debug("prediction.no_suggestion", milliseconds: Int(clamping: elapsedMs))
            return
        }
        var suggestion = PredictionText.insertion(raw, before: req.beforeCursor, after: req.afterCursor)
        guard !suggestion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            Log.shared.debug("prediction.rejected_overlap", milliseconds: Int(clamping: elapsedMs))
            Statistics.shared.record(.rejectedSuffixOverlap)
            return
        }

        // The field may have changed while the model was generating (more typing,
        // deletions, Cmd+A wipe) — a result for stale input must never be shown.
        // Same guard the late-coalesced path has always had.
        guard let fresh = currentFieldText(in: origin, policy: policy) else { return }
        guard !fresh.hasSelection, fresh.afterCursor == req.afterCursor else {
            lastPredictedRequest = nil
            if !fresh.hasSelection { schedulePrediction() }
            return
        }
        // Splice: the user typed ahead, and what they typed is the start of this
        // suggestion — show the rest of it for the text as it is now.
        var requestedInput = req.beforeCursor
        if let tail = Engine.splice(suggestion, requested: requestedInput, current: fresh.input) {
            suggestion = tail
            requestedInput = fresh.input
        }
        var requiresRepair = false
        if needsRepair, requestedInput == fresh.input {
            let preferences = spellingPreferences(in: origin)
            let word = SpellChecker.joinedWord(before: requestedInput, insert: suggestion)
            requiresRepair = !preferences.protects(word)
            guard !requiresRepair ||
                  (fresh.hasAccessibleText && pendingKeys.isEmpty && fieldRead?.caret != nil &&
                   SpellChecker.shared.acceptanceEdit(before: requestedInput, insert: suggestion, after: fresh.afterCursor,
                                                       language: settings.autocorrectLanguage) != nil) else {
                Statistics.shared.record(.gatedTypo)
                return
            }
        }
        switch session.evaluate(suggestion, requestedInput: requestedInput, currentInput: fresh.input,
                                afterCursor: fresh.afterCursor, onDemand: onDemand) {
        case .present:
            break
        case .stale(let rekick):
            Log.shared.debug("prediction.discarded_stale", milliseconds: Int(clamping: elapsedMs))
            Statistics.shared.record(.discardedStale)
            // Re-kick for the CURRENT input — without this, a burst whose requests
            // were all stale ends with the model idle and no suggestion ever shown.
            // (Not while a remainder is being Tabbed through: the "changed" input
            // is the accepted word itself.)
            if rekick { schedulePrediction() }
            return
        case .held:
            Statistics.shared.record(.heldForRemainder)
            return
        case .repeatOfAccepted:
            Statistics.shared.record(.rejectedRepeatAccepted)
            return
        case .corrected:
            Statistics.shared.record(.rejectedCorrection)
            return
        case .empty:
            return
        }

        Log.shared.debug("engine.predict")
        // Wrapped (multi-line) ghost is only safe when nothing follows the caret —
        // otherwise the wrapped lines paint over the user's own text below.
        let allowWrap = req.afterCursor.isEmpty
        // Placement resolves inside the settle gate: presentation waits for a
        // typing pause and reads the caret THEN (mid-burst reads are stale).
        // Keep first-word choices tied to this prediction until typing or acceptance.
        let choices = requestedInput == req.beforeCursor ? router.current.lastResult?.alternatives.map(\.text) ?? [] : []
        suggestionAnchor = SuggestionAnchor(origin: origin, before: requestedInput, after: req.afterCursor,
                                            alternatives: choices, requiresRepair: requiresRepair)
        presentWhenSettled(suggestion: suggestion, isNewSuggestion: true, allowWrap: allowWrap)
        startLookahead(after: suggestion, input: requestedInput, request: req, origin: origin)
    }

    /// Compute the continuation of `input + suggestion` while `suggestion` is shown.
    private func startLookahead(after suggestion: String, input: String, request: CompletionRequest,
                                origin: ContentAccessPolicy.Snapshot) {
        guard request.afterCursor.isEmpty else { return }
        var ahead = request
        ahead.beforeCursor = String((input + suggestion).suffix(expectedLimit))
        ahead.speculative = true
        let entry = Lookahead(after: suggestion, input: ahead.beforeCursor, request: ahead, id: UUID(), text: nil)
        lookahead = entry
        let engine = router.current
        Task { [weak self] in
            guard let self, self.lookahead?.id == entry.id, self.inFlight == nil,
                  ContentAccessPolicy.isCurrent(origin) else { return }
            let text = await engine.complete(ahead)
            guard self.lookahead?.id == entry.id, ContentAccessPolicy.isCurrent(origin) else { return }
            let preferences = self.spellingPreferences(in: origin)
            self.lookahead?.text = preferences.suggestion(before: ahead.beforeCursor, raw: text) ?? ""
        }
    }

    private func currentFieldText(in origin: ContentAccessPolicy.Snapshot, policy: AppPolicy) -> ContextReader.Result? {
        let readAt = Engine.uptimeNow()
        var field = ContextReader.gather(origin: origin, fallbackBuffer: buffer, inputChars: expectedLimit)
        guard ContentAccessPolicy.isCurrent(origin) else { return nil }
        if field.hasAccessibleText {
            field.input = reconcile(axInput: field.input, readAt: readAt, element: origin.element)
        }
        if policy.terminalAgentOnly {
            field.input = TerminalPrompt.input(before: field.input) ?? ""
            field.afterCursor = ""
        }
        return field
    }

    private func advanceSuggestionAnchor(by text: String) {
        if let before = suggestionAnchor?.before {
            suggestionAnchor?.before = String((before + text).suffix(expectedLimit))
            suggestionAnchor?.alternatives = []
        }
    }

    /// The text ahead decides whether a bubble is appropriate. A slow caret
    /// or a failed inline layout must never change the requested presentation.
    private func present(suggestion: String, inlineCaret: CGRect?, windowRect: CGRect?,
                         policy: AppPolicy? = nil, isNewSuggestion: Bool = true,
                         allowWrap: Bool = false) {
        guard let origin = ContentAccessPolicy.current(), let anchor = suggestionAnchor,
              anchor.origin.generation == origin.generation, anchor.origin.matchesSurface(origin) else {
            clearSuggestion()
            return
        }
        // Re-present paths don't carry a policy — resolve the frontmost app's so
        // per-app presentation rules (bubble vs inline) always apply.
        let policy = policy ?? AppPolicyStore.policy(forBundleId: origin.bundleId, host: origin.host)
        // A remainder being Tabbed through owns the display slot (see
        // presentWhenSettled — this is the direct-call backstop).
        if isNewSuggestion, session.text == suggestion {
            // Already registered by presentWhenSettled.
        } else {
            guard session.register(suggestion, isNew: isNewSuggestion) else { return }
        }
        shownAllowWrap = allowWrap
        guard let presentation = session.ghost else { return }
        let editAt = lastKeystrokeAt
        let displayStyle = policy.suggestionDisplayStyle ?? settings.suggestionDisplayStyle
        let shortcut = settings.acceptHint(tabDisabled: policy.disableTabKey)
        let appearanceRevision = overlay.appearanceRevision
        let canPaint: () -> Bool = { [weak self] in
            guard let self else { return false }
            guard self.session.ghost == presentation, self.lastKeystrokeAt == editAt,
                  (policy.suggestionDisplayStyle ?? self.settings.suggestionDisplayStyle) == displayStyle,
                  self.overlay.appearanceRevision == appearanceRevision else {
                Statistics.shared.record(.discardedStalePaint)
                return false
            }
            return ContentAccessPolicy.isCurrent(origin)
        }
        let selection = AccessibilityBridge.selectedTextRange(of: origin.element)
        let hasSelection = (selection?.length ?? 0) > 0
        let line = AccessibilityBridge.caretLine(of: origin.element, selection: selection)
        let mode = SuggestionPresentation.resolve(line: line, hasCaret: inlineCaret != nil,
                                                  hasSelection: hasSelection, style: displayStyle,
                                                  mirror: policy.textMirror)
        guard mode != .hidden else {
            Statistics.shared.record(hasSelection ? .suppressedSelection : .inlineUnavailable)
            clearSuggestion()
            return
        }
        // Text mirror (per-app opt-in): preview the line + suggestion in a
        // floating mirror instead of placing ghost text in the field.
        if mode == .mirror {
            let element = AccessibilityBridge.focusedElement()
            let anchor = element.flatMap { AccessibilityBridge.elementFrame(of: $0) }
                ?? inlineCaret.map { CGRect(x: $0.minX - 200, y: $0.minY, width: 400, height: $0.height) }
                ?? windowRect.map { CGRect(x: $0.minX + 40, y: $0.maxY - 120, width: $0.width - 80, height: 40) }
            let before = expectedInput
                ?? element.flatMap { AccessibilityBridge.textBeforeCaret(of: $0, maxChars: 120) } ?? ""
            let line = String(before.split(separator: "\n", omittingEmptySubsequences: false).last ?? "")
            guard let anchor else { clearSuggestion(); return }
            overlay.showMirror(typedTail: line, suggestion: suggestion, fieldRect: anchor,
                               opacity: settings.ghostOpacity, shortcut: shortcut)
            if !overlay.isShowing(suggestion) { clearSuggestion() }
            return
        }
        if mode == .bubble || mode == .window {
            lastPaintedCaret = nil
            if let caret = inlineCaret {
                overlay.showBubble(text: suggestion, above: caret, shortcut: shortcut)
            } else {
                overlay.showHUD(text: suggestion, windowRect: windowRect, shortcut: shortcut)
            }
            guard overlay.isShowing(suggestion) else { clearSuggestion(); return }
            if isNewSuggestion { Statistics.shared.record(.separatePreview) }
            return
        }
        if var caretRect = inlineCaret {
            caretRect = normalizedLineHeight(caretRect)
            // The field's own font and text colour, as the app reports them over AX
            // (AXFont / AXForegroundColor); a caret-height guess only when it doesn't.
            let element = AccessibilityBridge.focusedElement()
            let caret = element.flatMap { AccessibilityBridge.caretOffset(of: $0) } ?? 0
            let style = element.flatMap { AccessibilityBridge.textStyle(of: $0, caret: caret) }
            let elementFrame = element.flatMap { AccessibilityBridge.elementFrame(of: $0) }
            // One placement record per field: app + input box + line height (the
            // window title changes per browser tab and would force refits).
            let fitKey = [AccessibilityBridge.frontmostBundleId() ?? "?",
                          "\(Int(caretRect.height.rounded()))",
                          "\(Int(elementFrame?.minX ?? 0)),\(Int(elementFrame?.minY ?? 0)),\(Int(elementFrame?.width ?? 0))"].joined(separator: "|")
            var base = style?.font ?? NSFont.systemFont(ofSize: max(11, caretRect.height * policy.fontSizeRatio))
            // Size-only reports (Chromium): the family measured for this field.
            if let style, !style.familyKnown, let family = fieldFamily[fitKey],
               let matched = NSFontManager.shared.font(withFamily: family, traits: [], weight: 5,
                                                       size: style.font.pointSize) {
                base = matched
            }
            let font = policy.fontFactor == 1 ? base
                : NSFont(descriptor: base.fontDescriptor, size: base.pointSize * policy.fontFactor) ?? base
            let anchored = caretRect.offsetBy(dx: 0, dy: policy.verticalOffset)
            Log.shared.debug("engine.placement_app")
            let fieldColor = policy.greySuggestion ? nil : style?.color
            // Wrapped (multi-line) ghost only with positive evidence the caret is at
            // the end of the text — otherwise wrapped lines would cover the user's.
            let caretAtEnd = element.map(AccessibilityBridge.caretConfirmedAtEnd) == true
            let fieldRect = (allowWrap && caretAtEnd) ? elementFrame : nil
            let leftX = fieldRect == nil ? nil
                : element.flatMap { AccessibilityBridge.visualLineStartX(of: $0, caret: caret)
                    ?? AccessibilityBridge.paragraphLeftX(of: $0, caret: caret) }
            // Clamp the ghost to the text INPUT BOX's right edge, not just the
            // window's — composers are narrower than their windows.
            let boxRight: CGFloat? = {
                var limit = windowRect.map { $0.maxX - 8 }
                if let f = elementFrame, f.width >= 60, f.width <= 2400,
                   f.insetBy(dx: -8, dy: -8).contains(CGPoint(x: anchored.midX, y: anchored.midY)) {
                    limit = min(limit ?? f.maxX - 6, f.maxX - 6)
                }
                return limit
            }()

            /// The fitted font, with the app's size adjustment applied.
            func fittedFont(_ fit: FieldFitCache.Fit) -> NSFont {
                guard policy.fontFactor != 1 else { return fit.font }
                return NSFont(descriptor: fit.font.fontDescriptor, size: fit.font.pointSize * policy.fontFactor)
                    ?? fit.font
            }

            // Paint at a specific caret rect, font and baseline (nil: derived from
            // the caret box) — the occupancy retry must render where it verified.
            let paint: (CGRect, NSFont, CGFloat?) -> Void = { [weak self] rect, useFont, baseline in
                guard let self, canPaint() else { return }
                // A capture/font fit may finish after the host has moved its
                // caret. Recheck the live insertion point at the final draw.
                let current = AccessibilityBridge.selectedTextRange(of: origin.element)
                guard current == selection,
                      AccessibilityBridge.caretLine(of: origin.element, selection: current) == .clear,
                      let freshCaret = AccessibilityBridge.caretRect(of: origin.element),
                      Self.sameCaret(self.normalizedLineHeight(freshCaret)
                        .offsetBy(dx: 0, dy: policy.verticalOffset), rect) else {
                    Statistics.shared.record(.discardedStalePaint)
                    self.clearSuggestion()
                    return
                }
                let probe = GhostAppearanceProbe.shared
                let sample = style?.color == nil ? probe.current(origin: origin, revision: appearanceRevision) : nil
                let shown = SuggestionPresentation.showFittingPrefix(of: suggestion) { prefix in
                    self.overlay.showInline(
                        text: prefix, at: rect, font: useFont, opacity: self.settings.ghostOpacity,
                        color: fieldColor ?? (policy.greySuggestion ? nil : sample?.textColor),
                        background: sample?.backgroundColor, maxRightX: boxRight, fieldRect: fieldRect,
                        leftX: leftX, baseline: baseline, shortcut: shortcut) {
                            // Synchronize what Tab can accept before the visibility
                            // callback registers shortcuts or starts a timer.
                            if prefix != suggestion {
                                self.lookahead = nil
                                self.session.register(prefix, isNew: false)
                            }
                        }
                }
                guard shown else {
                    Statistics.shared.record(.inlineUnavailable)
                    self.clearSuggestion()
                    return
                }
                if style?.color == nil, sample == nil, self.settings.useScreenshotAppearance {
                    Task { [weak self] in
                        guard canPaint(), let sample = await probe.refresh(
                            caretRect: freshCaret, origin: origin, revision: appearanceRevision),
                              let self, canPaint(), self.settings.useScreenshotAppearance else { return }
                        self.overlay.updateInlineColors(
                            color: fieldColor ?? (policy.greySuggestion ? nil : sample.textColor),
                            background: sample.backgroundColor, revision: appearanceRevision)
                    }
                }
                self.lastPaintedCaret = rect
                Log.shared.debug("placement.painted", milliseconds: Int(Date().timeIntervalSince(self.lastKeystrokeAt) * 1000))
            }
            /// AX-styled baseline: the caret-box estimate plus this field's measured
            /// correction, once known.
            let styledBaseline: (CGRect) -> CGFloat = { [weak self] rect in
                SuggestionOverlay.defaultBaseline(caret: rect, font: font)
                    + (self?.baselineAdjust[fitKey] ?? 0)
            }

            guard isNewSuggestion else {
                // Re-paint (type-through, Tab remainder): same font and baseline as
                // the field's first paint, so nothing flips between words.
                if style != nil {
                    paint(anchored, font, styledBaseline(anchored))
                } else if let fit = FieldFitCache.shared.cached(key: fitKey) {
                    paint(anchored, fittedFont(fit), anchored.minY + fit.baselineOffset)
                } else {
                    paint(anchored, font, nil)
                }
                return
            }

            // Final occupancy check: AX caret geometry sometimes lies (stale
            // selection index, wrong y on wrapped lines in Electron) — before
            // painting inline, look at the actual PIXELS where the ghost would go.
            // Occupied → retry once at a freshly-read caret, then leave the line clear.
            // Unknown → trust AX.
            // Skipped when AX vouches for the caret: nothing follows it in the text,
            // the app reports its text style, and the caret has moved off where it
            // was before the keystroke (so it isn't stale) — then there's nothing
            // the strip could reveal, and the screenshot would only cost time.
            let trustedCaret = caretAtEnd && style != nil
                && (caretAnchor.map { Self.caretMoved(caretRect, from: $0) } ?? false)
            if !trustedCaret { overlay.hide() }   // our own ghost must not trip the check
            Task { [weak self] in
                guard let self, canPaint() else { return }
                // Stop the strip well short of the input box's right edge — trailing
                // controls (send buttons, icons) live there and read as "occupied".
                func stripRight(of rect: CGRect) -> CGRect? {
                    var width: CGFloat = 120
                    if let boxRight { width = min(width, boxRight - 40 - (rect.maxX + 2)) }
                    guard width >= 24 else { return nil }   // too cramped to judge — trust AX
                    return CGRect(x: rect.maxX + 2, y: rect.minY + 2,
                                  width: width, height: max(rect.height - 4, 6))
                }
                @MainActor func checkOccupied(_ rect: CGRect) async -> Bool? {
                    guard self.settings.useScreenshotAppearance, let strip = stripRight(of: rect) else { return nil }
                    return await GhostAppearanceProbe.hasTextPixels(in: strip, origin: origin)
                }
                var target = anchored
                var occupied = trustedCaret ? false : await checkOccupied(target)
                guard canPaint() else { return }   // stale
                if occupied == true {
                    try? await Task.sleep(nanoseconds: 250_000_000)
                    guard canPaint() else { return }
                    // Re-read the caret — the bounds may have settled by now — and
                    // both CHECK and PAINT at that fresh position.
                    target = (AccessibilityBridge.focusedElement()
                        .flatMap { AccessibilityBridge.caretRect(of: $0) } ?? anchored)
                        .offsetBy(dx: 0, dy: policy.verticalOffset)
                    occupied = await checkOccupied(target)
                    guard canPaint() else { return }
                    if occupied == true {
                        // Occupied pixels alone are not evidence of a word.
                        Statistics.shared.record(.occupiedFallback)
                        self.clearSuggestion()
                        return
                    }
                }

                // The left strip of real text, for measuring the baseline.
                let leftStrip = GhostAppearanceProbe.inkStrip(caret: target, window: origin.windowFrame)

                // Best: the app told us its font and colour. Paint now; measure this
                // field's baseline once from the real glyphs and correct if needed.
                if let style {
                    paint(target, font, styledBaseline(target))
                    guard self.settings.useScreenshotAppearance else { return }
                    // Size-only report: measure the family once (size fixed), which
                    // also gives the exact baseline.
                    if !style.familyKnown, self.fieldFamily[fitKey] == nil,
                       self.familyTried.insert(fitKey).inserted {
                        let lineText = element.flatMap { AccessibilityBridge.textBeforeCaret(of: $0, maxChars: 120) } ?? ""
                        if let fit = await FieldFitCache.shared.fit(
                            caret: target, fieldFrame: elementFrame, key: fitKey + "|family", lineText: lineText,
                            verbose: self.settings.verboseLog, origin: origin, knownSize: style.font.pointSize),
                           fit.familyMatched, let family = fit.font.familyName {
                            guard canPaint() else { return }
                            self.fieldFamily[fitKey] = family
                            let matched = NSFontManager.shared.font(withFamily: family, traits: [], weight: 5,
                                                                    size: font.pointSize) ?? font
                            let baseline = target.minY + fit.baselineOffset
                            self.baselineAdjust[fitKey] = baseline
                                - SuggestionOverlay.defaultBaseline(caret: target, font: matched)
                            Log.shared.debug("engine.placement_field_family")
                            paint(target, matched, baseline)
                            return
                        }
                    }
                    guard self.baselineAdjust[fitKey] == nil, let leftStrip,
                          let band = await GhostAppearanceProbe.inkBand(in: leftStrip, origin: origin),
                          canPaint() else { return }
                    let bandHeight = band.bottom - band.top
                    guard bandHeight >= 6, bandHeight <= target.height + 2 else { return }
                    let estimate = SuggestionOverlay.defaultBaseline(caret: target, font: font)
                    let delta = band.baseline - estimate
                    guard abs(delta) <= target.height / 2 else { return }   // a different line
                    self.baselineAdjust[fitKey] = delta
                    Log.shared.debug("engine.placement_measured_baseline_correction")
                    if abs(delta) >= 1 { paint(target, font, estimate + delta) }
                    return
                }

                // No style over AX: the field's measured font, size and baseline.
                if self.settings.useScreenshotAppearance {
                    let lineText = element.flatMap { AccessibilityBridge.textBeforeCaret(of: $0, maxChars: 120) } ?? ""
                    if let fit = await FieldFitCache.shared.fit(caret: target, fieldFrame: elementFrame, key: fitKey,
                                                                lineText: lineText, verbose: self.settings.verboseLog,
                                                                origin: origin) {
                        guard canPaint() else { return }
                        paint(target, fittedFont(fit), target.minY + fit.baselineOffset)
                        return
                    }
                }

                // Last resort: size and baseline from the real text's ink band.
                var useFont = font
                var probedBaseline: CGFloat?
                if self.settings.useScreenshotAppearance, let leftStrip,
                   let band = await GhostAppearanceProbe.inkBand(in: leftStrip, origin: origin) {
                    guard canPaint() else { return }
                    let bandHeight = band.bottom - band.top
                    // Taller than the caret's line box: the strip caught more than
                    // one line (or an icon) — distrust it.
                    if bandHeight >= 6, bandHeight <= target.height + 2 {
                        // Baseline-to-ascent span ≈ 0.78 × point size for typical text.
                        let ascentSpan = band.baseline - band.top
                        if ascentSpan >= 5 {
                            let size = min(max(ascentSpan * 1.28, 9), target.height * 0.95)
                            useFont = NSFont(descriptor: font.fontDescriptor, size: size) ?? font
                        }
                        probedBaseline = band.baseline
                        Log.shared.debug("engine.placement_baseline")
                    }
                }

                paint(target, useFont, probedBaseline)
            }
        } else {
            clearSuggestion()
        }
    }

    // MARK: - Accept / dismiss

    /// Accept the current inline command or LLM suggestion. Returns true if something
    /// was accepted (so the key is swallowed). `whole` = accept the entire suggestion.
    private func acceptCurrent(whole: Bool) -> Bool {
        guard let origin = currentSurface() else { return false }
        // Inline command (emoji/macro) takes priority over LLM suggestions.
        if inlineCommand.isActive {
            if let (deleteCount, insert, typed) = inlineCommand.accept() {
                buffer = String(buffer.dropLast(deleteCount)) + insert
                DispatchQueue.main.async {
                    guard ContentAccessPolicy.isCurrent(origin),
                          let field = AccessibilityBridge.focusedElement(),
                          AccessibilityBridge.hasCollapsedCaret(of: field),
                          AccessibilityBridge.textBeforeCaret(of: field, maxChars: 60)?.hasSuffix(typed) == true
                    else { self.discardSensitiveState(); return }
                    self.dropPendingEdits()   // text changed other than by typing
                    TextInserter.backspace(count: deleteCount)
                    TextInserter.insert(insert, strategy: .keystroke)
                }
                return true
            }
            inlineCommand.cancel()
            return false
        }

        guard let anchor = suggestionAnchor, anchor.origin.generation == origin.generation,
              anchor.origin.matchesSurface(origin), visibleSuggestion != nil else { return false }
        let insertPolicy = AppPolicyStore.policy(forBundleId: origin.bundleId, host: origin.host)
        guard let field = currentFieldText(in: origin, policy: insertPolicy) else { return false }
        guard !field.hasSelection, field.input == anchor.before, field.afterCursor == anchor.after else {
            clearSuggestion()
            return false
        }
        let options = SuggestionSession.AcceptOptions(
            includeTrailingPunctuation: settings.includeTrailingPunctuation,
            includeTrailingSpace: settings.includeTrailingSpace,
            afterCursor: field.afterCursor)
        let accepted = session.text ?? ""
        guard let (toInsert, remainder) = session.accept(whole: whole, options: options) else {
            Log.shared.debug("engine.accept_nothing_to_accept")
            return false
        }
        Log.shared.debug("engine.accept")
        // Plan one edit against confirmed host text. Never erase a fallback
        // buffer or a prediction of what pending keys will eventually produce.
        let correction: SpellChecker.AcceptanceEdit?
        let originalCaret = fieldRead?.caret
        if field.hasAccessibleText, originalCaret != nil, pendingKeys.isEmpty,
           allowsAutocorrect(insertPolicy, in: origin),
           !spellingPreferences(in: origin).protects(SpellChecker.joinedWord(before: anchor.before, insert: toInsert)) {
            correction = SpellChecker.shared.acceptanceEdit(
                before: anchor.before, insert: toInsert, after: anchor.after,
                language: settings.autocorrectLanguage)
        } else {
            correction = nil
        }
        // A correction-dependent suggestion must never silently turn back into
        // a misspelling if the host stops reporting the caret or the index is evicted.
        if anchor.requiresRepair && correction == nil {
            clearSuggestion()
            return false
        }
        suggestionAnchor?.requiresRepair = false
        let removed = correction?.removed ?? ""
        let payload = correction?.insertion ?? toInsert
        let inserted = TextInserter.transformed(payload, options: insertPolicy.insertion)
        let retained = String(anchor.before.dropLast(removed.count))
        if correction != nil {
            suggestionAnchor?.before = retained
            lookahead = nil  // computed from the misspelled word
        }
        advanceSuggestionAnchor(by: inserted)

        // Accepting the last word: the lookahead (when ready) is what comes next.
        var next: String?
        var continuationRequest: CompletionRequest?
        if remainder.isEmpty, let ahead = lookahead, ahead.after.hasSuffix(accepted),
           ahead.input == suggestionAnchor?.before,
           let text = ahead.text,
           session.evaluate(text, requestedInput: ahead.input, currentInput: ahead.input) == .present {
            next = text
            continuationRequest = ahead.request
            session.register(text, isNew: true)
            awaitingFirstPaint = true
            Log.shared.debug("engine.predict")
        }
        let shownNext = next ?? remainder
        // Slide the rest of the ghost (or the next words) to where the inserted text
        // will end — no gap while the app catches up; the settled caret confirms it.
        if correction != nil || shownNext.isEmpty || !overlay.advance(typed: inserted, remainder: shownNext) {
            overlay.hide()
        }
        if remainder.isEmpty { lookahead = nil }
        if let next, let request = continuationRequest {
            startLookahead(after: next, input: request.beforeCursor, request: request, origin: origin)
        }
        if session.isProtectingRemainder {
            // Tear down the prediction machinery armed by earlier real keystrokes,
            // or it fires on the just-inserted word and replaces the remainder:
            // the host-publish poll (scheduleToken), the debounce, and any
            // in-flight generation whose stale result would re-kick — but not a
            // lookahead still computing what follows this suggestion.
            debounceWork?.cancel()
            scheduleToken += 1
            if lookahead == nil || lookahead?.text != nil { router.cancelInFlight() }
        }
        // Snapshot the pre-insertion field length so the speculative re-prediction
        // below can wait until the WHOLE insert has landed in the AX tree —
        // predicting on pre-insertion text regenerates the suggestion just accepted.
        let baselineLen = AccessibilityBridge.textLength(of: origin.element)

        // Insert on the next tick so we return from the tap callback first.
        DispatchQueue.main.async {
            guard ContentAccessPolicy.isCurrent(origin) else { return }
            guard let actual = self.currentFieldText(in: origin, policy: insertPolicy) else { return }
            guard !actual.hasSelection else { self.clearSuggestion(); return }
            if actual.hasAccessibleText {
                guard actual.input == anchor.before, actual.afterCursor == anchor.after else {
                    self.clearSuggestion()
                    return
                }
            }
            if correction != nil {
                guard actual.hasAccessibleText, self.pendingKeys.isEmpty,
                      self.fieldRead?.caret == originalCaret,
                      AccessibilityBridge.hasCollapsedCaret(of: origin.element) else {
                    self.clearSuggestion()
                    return
                }
            }
            // Synthesized keystrokes are invisible to the tap (injected marker), so
            // stamp the keystroke clock manually — the settle gate must treat the
            // insertion like typing, or the remainder ghost paints at the
            // pre-insert caret and overlaps the inserted text.
            self.markEdit()
            self.noteAcceptedWriting(in: origin)
            if !removed.isEmpty {
                self.buffer = self.buffer.hasSuffix(removed) ? String(self.buffer.dropLast(removed.count)) : ""
                for _ in removed {
                    self.recordKeystroke(chars: "", isDeletion: true, at: Engine.uptimeNow())
                }
                TextInserter.backspace(count: removed.count)
            }
            self.buffer += inserted
            self.recordKeystroke(chars: inserted, isDeletion: false, at: Engine.uptimeNow())
            TextInserter.insert(payload, policy: insertPolicy)
            if let correction, let originalCaret {
                let left = String(anchor.before.reversed().drop(while: \.isLetter).reversed())
                let trailing = String(inserted.drop(while: \.isLetter))
                self.armSpellingUndo(correction.change, trailing: trailing, left: left, after: anchor.after,
                                     caret: originalCaret - removed.utf16.count + inserted.utf16.count, in: origin)
            }
            self.session.didInsert(inserted, before: retained, after: anchor.after)
            let wordCount = inserted.split(whereSeparator: \.isWhitespace).count
            Statistics.shared.recordAccepted(wordCount: max(wordCount, inserted.isEmpty ? 0 : 1))
            if let next {
                // Re-anchor at the settled caret — unless more Tabs already moved on.
                guard self.currentSuggestion == next else { return }
                self.presentWhenSettled(suggestion: next, isNewSuggestion: false,
                                        allowWrap: self.shownAllowWrap,
                                    earlyOnCaretMove: self.expectedCaret != nil)
                return
            }
            if remainder.isEmpty {
                // Suggestion exhausted with no lookahead ready — fetch the next
                // continuation as soon as the insert lands.
                guard self.currentSuggestion == nil else { return }
                self.hostBaselineLen = baselineLen
                self.hostExpectedLen = baselineLen.map { $0 - removed.utf16.count + inserted.utf16.count }
                self.schedulePrediction()
                return
            }
            // The synthesized keystrokes are processed by the target app slightly
            // after we post them — the settle gate re-reads the caret only after
            // things quiet down, so the remaining ghost lands at the new position.
            // A multi-character insert lands key by key: wait the full settle
            // instead of trusting the first caret move.
            // A quicker second Tab already took this remainder further: re-anchoring
            // it here would resurrect the older, longer text.
            guard self.currentSuggestion == remainder else { return }
            self.presentWhenSettled(suggestion: remainder, isNewSuggestion: false,
                                    allowWrap: self.shownAllowWrap,
                                    earlyOnCaretMove: self.expectedCaret != nil)
        }
        return true
    }

    /// Clipboard is context only for a short while after copying — stale contents
    /// (copied minutes/hours ago) are noise, not signal. Also skips non-prose
    /// content (logs, timestamps, hex dumps) via a letter-ratio gate.
    private func freshClipboardText() -> String {
        guard ContentAccessPolicy.current() != nil else { return "" }
        let pb = NSPasteboard.general
        if pb.changeCount != clipboardChangeCount {
            clipboardChangeCount = pb.changeCount
            clipboardFirstSeen = Date()
        }
        guard Date().timeIntervalSince(clipboardFirstSeen) < 120 else { return "" }
        let text = String((pb.string(forType: .string) ?? "").prefix(300))
        guard !text.isEmpty else { return "" }
        let letters = text.unicodeScalars.filter { CharacterSet.letters.contains($0) }.count
        guard Double(letters) / Double(text.count) >= 0.6 else { return "" }
        return text
    }

    private func updateAccessoryButton() {
        let bundleId = AccessibilityBridge.frontmostBundleId()
        let policy = AppPolicyStore.policy(forBundleId: bundleId)
        guard settings.showAccessoryButton,
              let element = AccessibilityBridge.focusedElement(),
              AccessibilityBridge.isTextInput(element),   // not a button/link/web area
              allowedByChatPanelPolicy(policy, element: element, bundleId: bundleId),
              let windowRect = ContextReader.windowRect(of: element) else {
            accessory.hide(); return
        }
        accessory.show(near: windowRect)
    }

    /// Forget context without triggering another AX seed read or storing a draft.
    private func discardSensitiveState() {
        cancelSpellingUndo()
        ContentAccessPolicy.invalidate()
        seedRead?.cancel()
        labsTimer?.cancel()
        fieldObserver = nil
        pauseCapture?.cancel()
        prewarmTask?.cancel()
        lastPrewarmRequest = nil
        fieldRead = nil
        pendingKeys.removeAll()
        buffer = ""
        activeSurface = nil
        observedInputOrigin = nil
        writingDraft = nil
        writingRead?.cancel()
        sendCheck?.cancel()
        pendingSend = nil
        lastReq = nil
        lastReqOrigin = nil
        inlineCommand.cancel()
        router.current.clearRecent()
        ScreenContextProvider.shared.discardHistory()
        clearSuggestion()
        session.resetField()
    }

    /// `keepGeneration`: typing ahead — let a running generation finish so its
    /// result can be spliced (see `inFlight`).
    private func clearSuggestion(keepGeneration: Bool = false, caller: String = #function, line: Int = #line) {
        if currentSuggestion != nil { Log.shared.debug("engine.suggestion_cleared") }
        debounceWork?.cancel()
        scheduleToken += 1   // invalidate any in-flight host-publish poll
        if !keepGeneration {
            // Dismissal ends the intent to predict. In particular, a context
            // refresh must not revive a dismissed ghost, and a backspace
            // after typing through a word may revisit the very same request.
            lastPredictedRequest = nil
            cancelContextWait()
            router.cancelInFlight()
            inFlight = nil
            deferredWhileInFlight = false
        }
        lookahead = nil
        pendingPlacement = nil
        suggestionAnchor = nil
        awaitingFirstPaint = false
        session.clear()
        hostExpectedLen = nil
        alternatives.hide()
        overlay.hide()
    }
}
