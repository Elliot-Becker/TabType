import AppKit
import ScreenCaptureKit
import TabTypeKit
import Vision

/// Volatile, on-device context from the currently authorized writing surface.
@MainActor
final class ScreenContextProvider: ObservableObject {
    static let shared = ScreenContextProvider()

    struct Context: Sendable {
        enum Source: String, Sendable { case accessibility, ocr }

        let text: String
        let source: Source
        let revision: UInt64
    }

    private struct CachedContext {
        let origin: ContentAccessPolicy.Snapshot
        let context: Context
        let nearestFirst: [Int]?
        var observedAt: Date
    }

    private var cached: CachedContext?
    private var revision: UInt64 = 0
    private var captureTask: Task<Void, Never>?
    private var captureID: UInt64 = 0
    private var lastOrigin: ContentAccessPolicy.Snapshot?
    private var lastCaptureStarted = Date.distantPast
    private var warnedNoPermission = false
    private let minInterval: TimeInterval = 1.5
    private let maxAge: TimeInterval = 30

    var isCapturing: Bool { captureTask != nil }
    var onFreshContext: ((_ bundleId: String) -> Void)?
    var lastEditAt = Date.distantPast

    private init() {}

    func hasPermission() -> Bool { CGPreflightScreenCaptureAccess() }

    @discardableResult
    func requestPermission() -> Bool { CGRequestScreenCaptureAccess() }

    func discardHistory() {
        captureTask?.cancel()
        captureTask = nil
        captureID &+= 1
        cached = nil
        lastOrigin = nil
    }

    private func sameScope(_ a: ContentAccessPolicy.Snapshot, _ b: ContentAccessPolicy.Snapshot) -> Bool {
        a.generation == b.generation && a.windowFrame == b.windowFrame && a.matchesSurface(b)
    }

    private static func allowedSource(for origin: ContentAccessPolicy.Snapshot) -> Context.Source? {
        let policy = AppPolicyStore.policy(forBundleId: origin.bundleId, host: origin.host)
        guard policy.includesScreenContext else { return nil }
        if policy.transcriptViaAX { return .accessibility }
        return AppSettings.shared.useScreenContext ? .ocr : nil
    }

    func refreshIfStale(origin authorized: ContentAccessPolicy.Snapshot? = nil, afterSend: Bool = false) {
        guard let origin = authorized ?? ContentAccessPolicy.current(),
              let source = Self.allowedSource(for: origin) else {
            discardHistory()
            return
        }
        if source == .ocr, !hasPermission() {
            discardHistory()
            if !warnedNoPermission {
                warnedNoPermission = true
                Log.shared.info("screencontextprovider.screen_memory_screen_recording_permission_is_not_granted")
            }
            return
        }
        let now = Date()
        if !afterSend, let lastOrigin, sameScope(lastOrigin, origin) {
            guard !isCapturing, now.timeIntervalSince(lastCaptureStarted) > minInterval else { return }
            // Keep the prompt steady during a burst when this surface already has context.
            if let cached, now.timeIntervalSince(lastEditAt) <= 1,
               sameScope(cached.origin, origin), now.timeIntervalSince(cached.observedAt) < maxAge { return }
        } else {
            // A new field or a sent message starts a fresh turn. Don't let the
            // previous draft back into the prompt while its replacement loads.
            discardHistory()
        }
        guard ContentAccessPolicy.isCurrent(origin),
              AccessibilityBridge.isTextInput(origin.element) else { return }
        captureTask?.cancel()

        let policy = AppPolicyStore.policy(forBundleId: origin.bundleId, host: origin.host)
        let budget = AppPolicyStore.captureBudget(cap: policy.screenContextCap ?? AppPolicyStore.defaultContextCap,
                                                  userLimited: policy.userLimitedContext)
        let fieldFrame = source == .accessibility ? AccessibilityBridge.elementFrame(of: origin.element) : nil
        let draft = source == .ocr
            ? AccessibilityBridge.textBeforeCaret(of: origin.element, maxChars: 2000) ?? "" : ""
        lastOrigin = origin
        lastCaptureStarted = now
        captureID &+= 1
        let id = captureID

        captureTask = Task.detached(priority: .utility) { [weak self] in
            guard !Task.isCancelled, await ContentAccessPolicy.isCurrent(origin) else {
                await self?.finish(id: id, origin: origin, source: source, text: nil)
                return
            }
            let text: String?
            let nearestFirst: [Int]?
            switch source {
            case .accessibility:
                nearestFirst = nil
                text = origin.window.flatMap {
                    TranscriptExtractor.extract(windowElement: $0, excludingSubtreeOf: origin.element,
                                                columnFrame: fieldFrame, budget: budget)
                }
            case .ocr:
                let capture = await Self.captureFocusedWindow(pid: origin.pid, fieldText: draft,
                    cropMode: .caretCropped, caretRect: nil, windowFrame: origin.windowFrame,
                    origin: origin, budget: budget)
                text = capture?.text
                nearestFirst = capture?.nearestFirst
            }
            guard !Task.isCancelled else { return }
            await self?.finish(id: id, origin: origin, source: source, text: text, nearestFirst: nearestFirst)
        }
    }

    private func finish(id: UInt64, origin: ContentAccessPolicy.Snapshot, source: Context.Source, text: String?,
                        nearestFirst: [Int]? = nil) {
        guard id == captureID else { return }
        captureTask = nil
        guard ContentAccessPolicy.isCurrent(origin), Self.allowedSource(for: origin) == source else {
            discardHistory()
            return
        }

        let reading = SecretSanitizer.sanitize(text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let now = Date()
        if reading.isEmpty {
            Log.shared.debug("screencontextprovider.screen_memory_capture_produced_no_usable_text_this_round")
            // A blank reading can mean a new document in the same window. An
            // age check here used to keep old text for an entire typing burst.
            if cached != nil {
                cached = nil
                onFreshContext?(origin.bundleId)
            }
            return
        }
        if cached?.context.text == reading, cached?.context.source == source, cached?.nearestFirst == nearestFirst {
            cached?.observedAt = now
            return
        }

        revision &+= 1
        cached = CachedContext(origin: origin, context: Context(text: reading, source: source, revision: revision),
                               nearestFirst: nearestFirst, observedAt: now)
        Log.shared.debug("screencontextprovider.screen_memory")
        onFreshContext?(origin.bundleId)
    }

    /// The remembered context cut to `cap` characters. With `typed`, older lines
    /// that share words with the typed text may replace some of the newest ones.
    func context(for origin: ContentAccessPolicy.Snapshot, cap: Int, typed: String? = nil,
                 extraQuery: [String] = []) -> Context? {
        guard cap > 0, let cached, Date().timeIntervalSince(cached.observedAt) < maxAge,
              sameScope(cached.origin, origin), Self.allowedSource(for: origin) == cached.context.source,
              cached.context.source != .ocr || hasPermission(),
              ContentAccessPolicy.isCurrent(origin) else { return nil }
        let text = Self.cut(cached.context.text, cap: cap, typed: typed, extraQuery: extraQuery,
                            nearestFirst: cached.nearestFirst)
        guard !text.isEmpty else { return nil }
        return Context(text: text, source: cached.context.source, revision: cached.context.revision)
    }

    /// Keep the newest conversation turn or the closest document line, then
    /// use the text being typed to bring relevant older material into the prompt.
    nonisolated static func cut(_ text: String, cap: Int, typed: String?, extraQuery: [String] = [],
                                nearestFirst: [Int]? = nil) -> String {
        guard cap > 0 else { return "" }
        guard text.count > cap else { return text }
        guard typed != nil || nearestFirst != nil else { return OCRCleaner.recentLines(text, cap: cap) }
        return ScreenContextSelector.select(text, budget: cap, typedText: typed ?? "", extraQuery: extraQuery,
                                            nearestFirst: nearestFirst,
                                            fallback: { OCRCleaner.recentLines($0, cap: $1) })
    }

    /// Ignore unread and editing badges when comparing window titles.
    nonisolated static func stableTitle(_ title: String?) -> String? {
        guard var t = title?.trimmingCharacters(in: .whitespaces), !t.isEmpty else { return nil }
        t = t.replacingOccurrences(of: #"^(\(\d+\+?\)|\[\d+\]|[•●*])\s*"#, with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: #"\s*(\(\d+\+?\)|[•●*])$"#, with: "", options: .regularExpression)
        return t.isEmpty ? nil : t
    }

    /// One-shot diagnostic records whether the authorized OCR capture succeeded.
    func selfTest() {
        guard let origin = ContentAccessPolicy.current(), Self.allowedSource(for: origin) == .ocr,
              hasPermission() else {
            Log.shared.info("screencontextprovider.screen_self_test_no_screen_recording_permission")
            return
        }
        Task.detached(priority: .utility) {
            if await Self.captureFocusedWindow(pid: origin.pid, fieldText: "", cropMode: .caretCropped,
                caretRect: nil, windowFrame: origin.windowFrame, origin: origin) != nil {
                Log.shared.info("screencontextprovider.screen_self_test_ocr")
            } else {
                Log.shared.info("screencontextprovider.screen_self_test_no_content_window_captured")
            }
        }
    }

    nonisolated private static let systemBundleIDs: Set<String> = [
        "com.apple.dock", "com.apple.controlcenter", "com.apple.notificationcenterui",
        "com.apple.WindowManager", "com.apple.systemuiserver", "com.apple.spotlight",
        "com.apple.wallpaper", "app.tabtype.TabType",
    ]

    /// Match the screenshot to the authorized AX window by PID and bounds. A missing
    /// or ambiguous match yields no context.
    nonisolated static func captureFocusedWindow(
        pid: pid_t?, fieldText: String, cropMode: AppSettings.ScreenCropMode, caretRect: CGRect?, windowFrame _: CGRect?,
        fieldFrame: CGRect? = nil, origin: ContentAccessPolicy.Snapshot? = nil, budget: Int = 1200
    ) async -> (application: String, bundleId: String, text: String, nearestFirst: [Int])? {
        let authorization: ContentAccessPolicy.Snapshot?
        if let origin { authorization = origin }
        else { authorization = await ContentAccessPolicy.current() }
        guard budget > 0, let authorization, pid == authorization.pid, let frame = authorization.windowFrame,
              await screenshotAllowed(for: authorization) else { return nil }
        do {
            let windows = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true).windows
            guard await screenshotAllowed(for: authorization) else { return nil }
            let candidates = windows.filter { window in
                guard window.isOnScreen, window.frame.width > 120, window.frame.height > 80 else { return false }
                if let bundleId = window.owningApplication?.bundleIdentifier, systemBundleIDs.contains(bundleId) {
                    return false
                }
                return true
            }
            guard let index = ContentAccessPolicy.windowIndex(pid: authorization.pid, frame: frame,
                    windows: candidates.map { ($0.owningApplication?.processID, $0.frame) }) else { return nil }
            let window = candidates[index]

            let layoutInput = await layoutInput(for: authorization, field: fieldFrame, caret: caretRect,
                                                caretCropped: cropMode == .caretCropped)
            guard let layoutInput, !Task.isCancelled else { return nil }
            let layout = ScreenOCRLayout(window: window.frame, field: layoutInput.field, caret: layoutInput.caret,
                                         caretCropped: cropMode == .caretCropped)
            guard !layout.ocrRegion.isEmpty else { return nil }

            let filter = SCContentFilter(desktopIndependentWindow: window)
            let config = SCStreamConfiguration()
            let scale = min(max(2, CGFloat(filter.pointPixelScale)), 3600 / max(frame.width, frame.height))
            config.width = Int((window.frame.width * scale).rounded())
            config.height = Int((window.frame.height * scale).rounded())
            config.showsCursor = false
            config.ignoreShadowsSingleWindow = true
            guard await screenshotAllowed(for: authorization),
                  let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config),
                  await screenshotAllowed(for: authorization) else { return nil }

            guard let reading = ocr(image, window: window.frame, layout: layout, draft: fieldText, cap: budget,
                                    columnar: cropMode == .columnar),
                  await screenshotAllowed(for: authorization) else { return nil }
            return (window.owningApplication?.applicationName ?? "Window", authorization.bundleId,
                    reading.text, reading.nearestFirst)
        } catch {
            Log.shared.info("screencontextprovider.screen_capture_failed")
            return nil
        }
    }

    private static func screenshotAllowed(for origin: ContentAccessPolicy.Snapshot) -> Bool {
        !Task.isCancelled && allowedSource(for: origin) == .ocr && CGPreflightScreenCaptureAccess()
            && ContentAccessPolicy.isCurrent(origin)
    }

    private static func layoutInput(for origin: ContentAccessPolicy.Snapshot, field: CGRect?, caret: CGRect?,
                                    caretCropped: Bool) -> (field: CGRect?, caret: CGRect?)? {
        guard ContentAccessPolicy.isCurrent(origin) else { return nil }
        guard caretCropped else { return (field, caret) }
        return (field ?? AccessibilityBridge.elementFrame(of: origin.element),
                caret ?? AccessibilityBridge.caretRect(of: origin.element))
    }

    /// Runs on a supplied image only, so tests can exercise Vision on a rendered
    /// document without requesting access to the screen or the user's apps.
    nonisolated static func ocr(_ image: CGImage, window: CGRect, layout: ScreenOCRLayout,
                                draft: String, cap: Int, columnar: Bool) -> ScreenOCRLayout.Reading? {
        // Crop both axes before recognition. Keep the actual rounded origin
        // when mapping Vision's normalized bounds back to the writing column.
        let scaleX = CGFloat(image.width) / window.width
        let scaleY = CGFloat(image.height) / window.height
        let region = layout.ocrRegion
        let pixels = CGRect(x: (region.minX - window.minX) * scaleX, y: (region.minY - window.minY) * scaleY,
                            width: region.width * scaleX, height: region.height * scaleY).integral
            .intersection(CGRect(x: 0, y: 0, width: CGFloat(image.width), height: CGFloat(image.height)))
        guard pixels.width >= 30, pixels.height >= 30, let cropped = image.cropping(to: pixels) else { return nil }
        let imageRegion = CGRect(x: window.minX + pixels.minX / scaleX, y: window.minY + pixels.minY / scaleY,
                                 width: pixels.width / scaleX, height: pixels.height / scaleY)

        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true
        request.minimumTextHeight = Float(min(0.03, 5 / imageRegion.height))
        let handler = VNImageRequestHandler(cgImage: cropped, options: [:])
        do { try handler.perform([request]) } catch { return nil }

        let lines = (request.results ?? []).compactMap { observation -> ScreenOCRLayout.Line? in
            guard let recognized = observation.topCandidates(1).first else { return nil }
            return ScreenOCRLayout.Line(text: recognized.string,
                bounds: ScreenOCRLayout.windowBounds(visionBounds: observation.boundingBox, imageRegion: imageRegion),
                confidence: recognized.confidence)
        }
        return layout.reading(from: lines, excluding: draft, cap: cap, columnar: columnar)
    }
}
