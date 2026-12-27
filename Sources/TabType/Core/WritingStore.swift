import Combine
import CryptoKit
import Foundation
import TabTypeKit

/// The author's own writing, kept (opt-in) so suggestions can reuse their
/// phrasing. Encrypted with a device-local Keychain key; scrubbed of recognizable
/// secrets before storage. Unreadable existing data is never overwritten.
@MainActor
final class WritingStore: ObservableObject {
    static let shared = WritingStore()

    struct Document: Codable, Equatable {
        /// Messages get a unique key; a field's text is keyed by app + window so
        /// later versions of the same draft replace earlier ones.
        var key: String
        var bundleId: String
        var text: String
        var updated: Date
        /// The deletion generation in which this writing was created. A peer
        /// cannot relabel an older offline draft merely by adopting a watermark.
        var epoch: Date? = nil
        var host: String? = nil
        var fieldID: String? = nil
        var appEpoch: Date? = nil
        var siteEpoch: Date? = nil
        /// New writing carries verified provenance. Conversation IDs are stored
        /// as digests so names and participant IDs aren't written as metadata.
        var scope: WritingScope? = nil
    }

    struct Deletions: Codable, Equatable {
        var ids: [String: Date] = [:]
        var apps: [String: Date] = [:]
        var sites: [String: Date] = [:]
    }
    struct Scope: Identifiable {
        let bundleId: String
        let host: String?
        let count: Int
        var id: String { bundleId + "|" + (host ?? "") }
    }

    enum Kind { case message, field, excerpt }

    @Published private(set) var documentCount = 0
    @Published private(set) var characterCount = 0
    @Published private(set) var storageIssue: String?
    /// Replacements and removals invalidate the previous index immediately.
    var onChange: ((_ invalidatesIndex: Bool) -> Void)?
    /// Sync between Macs wants to hear about new writing.
    var onSyncNeeded: (() -> Void)?
    var onErase: (() -> Void)?
    private(set) var erasedBefore: Date?
    private(set) var deletions = Deletions()

    private struct State: Codable {
        var documents: [Document]
        var erasedBefore: Date?
        var deletions: Deletions? = nil
        /// Older builds only read `documents` and can reuse those across people.
        var scopedDocuments: [Document]? = nil
        // Device-local only. Never feed spelling pairs into synced writing or the shared index.
        var spelling: SpellingMemory? = nil
    }

    private var documents: [Document] = []
    private var spelling = SpellingMemory()
    private var cutoff: Date {
        retentionDays > 0 ? now().addingTimeInterval(-Double(retentionDays) * 86400) : .distantPast
    }

    func spellingPreferences(scope: WritingScope, language: String) -> SpellingPreferences {
        guard storageIssue == nil, key != nil else { return SpellingPreferences() }
        return spelling.preferences(scope: Self.storedScope(scope), language: language, since: cutoff)
    }

    func rejectCorrection(_ change: SpellingChange, scope: WritingScope, language: String) {
        guard storageIssue == nil, key != nil,
              scope.host == nil || scope.host.flatMap(WebsiteRule.host(from:)) != nil else { return }
        let since = cutoff
        spelling.entries.removeAll { $0.updated < since }
        spelling.reject(change, scope: Self.storedScope(scope), language: language, now: now())
        do {
            try writeState()
            refreshCounts()
        } catch {
            storageIssue = "Could not save spelling preferences. Learning is paused."
            onErase?()
            onChange?(true)
        }
    }

    private let maxCharacters = 1_000_000
    private let directory: URL
    private let keyVault: WritingKeyVault
    private var key: SymmetricKey?
    private let now: () -> Date
    private var retentionDays = 0
    private var retentionTimer: Timer?
    private var fileURL: URL { directory.appendingPathComponent("writing.enc") }
    private var keyURL: URL { directory.appendingPathComponent("history.key") }
    private var legacyHistoryURL: URL { directory.appendingPathComponent("typing-history.enc") }

    convenience init() {
        self.init(directory: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("TabType", isDirectory: true), keyVault: KeychainWritingKeyVault())
        if storageIssue == nil { importLegacyHistory() }
        setRetention(days: AppSettings.shared.historyRetentionDays)
        retentionTimer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.enforceRetention() }
        }
    }

    init(directory: URL, keyVault: WritingKeyVault, now: @escaping () -> Date = Date.init) {
        self.directory = directory
        self.keyVault = keyVault
        self.now = now
        load()
    }

    var texts: [String] { allDocuments.map(\.text) }

    func record(_ text: String, bundleId: String, fieldKey: String?, kind: Kind, host: String? = nil) {
        record(text, scope: WritingScope(bundleId: bundleId, host: host), fieldKey: fieldKey, kind: kind)
    }

    func record(_ text: String, scope: WritingScope, fieldKey: String?, kind: Kind) {
        guard !scope.isConversation || scope.conversationID?.isEmpty == false,
              scope.host == nil || scope.host.flatMap(WebsiteRule.host(from:)) != nil else { return }
        record(text, bundleId: scope.bundleId, storedScope: Self.storedScope(scope), fieldKey: fieldKey, kind: kind)
    }

    private func record(_ text: String, bundleId: String, storedScope: WritingScope?, fieldKey: String?, kind: Kind) {
        guard storageIssue == nil, key != nil else { return }
        let clean = SecretSanitizer.sanitize(text).trimmingCharacters(in: .whitespacesAndNewlines)
        guard clean.count >= (kind == .message ? 8 : 20) else { return }

        let host = storedScope?.host
        let date = now()
        let appEpoch = deletions.apps[bundleId]
        let siteEpoch = self.siteEpoch(bundleId: bundleId, host: host)
        var invalidatesIndex = false
        func document(key: String, fieldID: String? = nil) -> Document {
            Document(key: key, bundleId: bundleId, text: clean, updated: date, epoch: erasedBefore,
                     host: host, fieldID: fieldID, appEpoch: appEpoch, siteEpoch: siteEpoch, scope: storedScope)
        }
        switch kind {
        case .message:
            let previous = documents.last { $0.bundleId == bundleId && $0.scope == storedScope }
            // Collapse a duplicate observation of one send. Later messages can
            // contribute independent evidence even when they use the same words.
            if let previous, previous.text == clean, abs(date.timeIntervalSince(previous.updated)) < 2 { return }
            let prefix = storedScope == nil ? "msg" : "scoped-msg"
            documents.append(document(key: "\(prefix):\(UUID().uuidString)"))
        case .field:
            let identity = Self.fieldIdentity(bundleId: bundleId, scope: storedScope, fieldKey: fieldKey)
            if let i = documents.firstIndex(where: { ($0.fieldID ?? $0.key) == identity }) {
                guard documents[i].text != clean || documents[i].scope != storedScope else { return }
                documents[i] = document(key: documents[i].key, fieldID: identity)
                invalidatesIndex = true
            } else {
                documents.append(document(key: "scoped-field:\(UUID().uuidString)", fieldID: identity))
            }
        case .excerpt:
            let field = Self.fieldIdentity(bundleId: bundleId, scope: storedScope, fieldKey: fieldKey)
            let identity = "scoped-excerpt:\(Self.digest("\(field.utf8.count):\(field)\(clean)"))"
            guard !documents.contains(where: { ($0.fieldID ?? $0.key) == identity }) else { return }
            // A fresh observation after deletion must have a fresh key. A peer
            // cannot revive an old excerpt by changing only its timestamp.
            documents.append(document(key: "scoped-excerpt:\(UUID().uuidString)", fieldID: identity))
        }
        let removed = trim()
        if removed { onErase?() }
        persist(invalidatesIndex: removed || invalidatesIndex)
    }

    nonisolated static func storedScope(_ scope: WritingScope) -> WritingScope {
        WritingScope(bundleId: scope.bundleId, host: scope.host.flatMap(WebsiteRule.host(from:)),
                     conversationID: scope.conversationID.map(digest), isConversation: scope.isConversation)
    }

    private static func fieldIdentity(bundleId: String, scope: WritingScope?, fieldKey: String?) -> String {
        let host = scope?.host.map { "|site:\($0)" } ?? ""
        guard let conversation = scope?.conversationID else { return "field:\(bundleId)|\(fieldKey ?? "")\(host)" }
        let parts = [bundleId, scope?.host ?? "", conversation, fieldKey ?? ""]
        let identity = parts.map { "\($0.utf8.count):\($0)" }.joined()
        return "scoped-field:\(digest(identity))"
    }

    private nonisolated static func digest(_ text: String) -> String {
        Data(SHA256.hash(data: Data(text.utf8))).base64EncodedString()
    }

    /// Everything stored (for sync between Macs).
    var allDocuments: [Document] { storageIssue == nil ? documents : [] }

    /// Merge writing from another Mac: union by key, the newer version wins.
    func merge(_ incoming: [Document], erasedBefore remoteErase: Date? = nil, deletions remote: Deletions? = nil) {
        guard storageIssue == nil, key != nil else { return }
        var changed = false
        var invalidatesIndex = false
        if let remoteErase, remoteErase > (erasedBefore ?? .distantPast) {
            erasedBefore = remoteErase
            deletions = Deletions()
            spelling = SpellingMemory()
            documents.removeAll { $0.epoch != remoteErase }
            onErase?()
            changed = true
            invalidatesIndex = true
        }
        // Older clients/peers must first adopt the deletion before sharing writing.
        // Otherwise their next sync could reintroduce a retained pre-erasure copy.
        let acceptsWriting = erasedBefore == nil || (remoteErase ?? .distantPast) >= erasedBefore!
        if acceptsWriting, let remote {
            let previous = deletions
            deletions.ids.merge(remote.ids, uniquingKeysWith: max)
            deletions.apps.merge(remote.apps, uniquingKeysWith: max)
            deletions.sites.merge(remote.sites, uniquingKeysWith: max)
            if previous != deletions {
                changed = true
                invalidatesIndex = true
                removeSpellingErased(since: previous)
                documents.removeAll { !survives($0) }
                onErase?()
            }
        }
        for doc in incoming.compactMap(Self.validatedDocument) where acceptsWriting && survives(doc) {
            if let i = documents.firstIndex(where: { $0.key == doc.key }) {
                let previous = documents[i]
                if doc.updated > previous.updated, doc.bundleId == previous.bundleId, doc.host == previous.host,
                   previous.scope == nil || doc.scope == previous.scope {
                    documents[i] = doc
                    changed = true
                    invalidatesIndex = true
                }
            } else {
                documents.append(doc)
                changed = true
            }
        }
        guard changed else { return }
        let removed = trim()
        if removed { onErase?() }
        persist(invalidatesIndex: removed || invalidatesIndex)
    }

    private nonisolated static func validatedDocument(_ document: Document) -> Document? {
        guard let scope = document.scope else { return document.key.hasPrefix("scoped-") ? nil : document }
        let host = scope.host.flatMap(WebsiteRule.host(from:))
        guard scope.bundleId == document.bundleId, scope.host == host,
              document.host == nil || document.host == host,
              !scope.isConversation || scope.conversationID?.isEmpty == false else { return nil }
        var validated = document
        // The first scoped schema carried the website inside the scope alone.
        // Restore its top-level provenance before checking site deletion epochs.
        validated.host = host
        validated.scope = WritingScope(bundleId: scope.bundleId, host: host, conversationID: scope.conversationID,
                                       isConversation: scope.isConversation)
        return validated
    }

    func eraseAll() throws {
        guard storageIssue == nil, key != nil else { throw WritingStorageError.keyUnavailable }
        let previous = documents, previousEpoch = erasedBefore
        let oldSpelling = spelling
        spelling = SpellingMemory()
        let previousDeletions = deletions
        documents.removeAll()
        erasedBefore = nextEpoch(after: erasedBefore)
        deletions = Deletions()
        do { try writeState() }
        catch {
            spelling = oldSpelling
            documents = previous; erasedBefore = previousEpoch; deletions = previousDeletions
            throw error
        }
        refreshCounts()
        onErase?()
        onChange?(true)
        // Keep an encrypted deletion record, including when sync is currently off.
        onSyncNeeded?()
        for name in ["typing-history.enc", "import-writing.jsonl"] {
            let legacy = directory.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: legacy.path) { try FileManager.default.removeItem(at: legacy) }
        }
    }

    // MARK: Storage

    private var savedScopes: [WritingScope] {
        guard storageIssue == nil else { return [] }
        return documents.map { WritingScope(bundleId: $0.bundleId, host: $0.host) } + spelling.entries.map(\.scope)
    }

    var scopes: [Scope] {
        Dictionary(grouping: savedScopes, by: { $0.bundleId + "|" + ($0.host ?? "") }).values.compactMap {
            guard let first = $0.first else { return nil }
            return Scope(bundleId: first.bundleId, host: first.host, count: $0.count)
        }.sorted { $0.id < $1.id }
    }
    var appScopes: [Scope] {
        Dictionary(grouping: savedScopes, by: \.bundleId).map {
            Scope(bundleId: $0.key, host: nil, count: $0.value.count)
        }.sorted { $0.id < $1.id }
    }

    private func nextEpoch(after old: Date?) -> Date { max(now(), (old ?? .distantPast).addingTimeInterval(0.001)) }

    private func siteEpoch(bundleId: String, host: String?) -> Date? {
        deletions.sites.compactMap { rule, date -> Date? in
            let prefix = bundleId + "|"
            guard rule.hasPrefix(prefix) else { return nil }
            guard let host else { return date } // unlabelled legacy browser writing
            return WebsiteRule.matches(host: host, rule: String(rule.dropFirst(prefix.count))) ? date : nil
        }.max()
    }

    private func survives(_ doc: Document) -> Bool {
        doc.epoch == erasedBefore && deletions.ids[doc.key] == nil
            && doc.appEpoch == deletions.apps[doc.bundleId]
            && doc.siteEpoch == siteEpoch(bundleId: doc.bundleId, host: doc.host)
    }

    private func removeSpellingErased(since previous: Deletions) {
        let apps = deletions.apps.filter { previous.apps[$0.key] != $0.value }
        let sites = deletions.sites.filter { previous.sites[$0.key] != $0.value }
        spelling.entries.removeAll { entry in
            let scope = entry.scope
            if apps[scope.bundleId] != nil { return true }
            let prefix = scope.bundleId + "|"
            return sites.keys.contains { rule in
                guard rule.hasPrefix(prefix) else { return false }
                guard let host = scope.host else { return true }
                return WebsiteRule.matches(host: host, rule: String(rule.dropFirst(prefix.count)))
            }
        }
    }

    /// Website erasure also removes unlabelled legacy writing from that browser.
    func erase(bundleId: String, host: String? = nil) throws {
        guard storageIssue == nil, key != nil else { throw WritingStorageError.keyUnavailable }
        let old = documents, oldDeletions = deletions
        if let host {
            guard let host = WebsiteRule.host(from: host) else { throw CocoaError(.validationMissingMandatoryProperty) }
            let id = bundleId + "|" + host
            deletions.sites[id] = nextEpoch(after: deletions.sites[id])
        } else {
            deletions.apps[bundleId] = nextEpoch(after: deletions.apps[bundleId])
        }
        let oldSpelling = spelling
        removeSpellingErased(since: oldDeletions)
        documents.removeAll { !survives($0) }
        do { try writeState() }
        catch { spelling = oldSpelling; documents = old; deletions = oldDeletions; throw error }
        refreshCounts()
        onErase?()
        onChange?(true)
        onSyncNeeded?()
    }

    func setRetention(days: Int) {
        retentionDays = [0, 7, 30, 90, 365].contains(days) ? days : 30
        enforceRetention()
    }

    func expiringCount(days: Int) -> Int {
        guard days > 0 else { return 0 }
        let since = now().addingTimeInterval(-Double(days) * 86400)
        return documents.filter { $0.updated < since }.count + spelling.entries.filter { $0.updated < since }.count
    }

    func enforceRetention() {
        guard storageIssue == nil, retentionDays > 0 else { return }
        let cutoff = now().addingTimeInterval(-Double(retentionDays) * 86400)
        let expired = documents.filter { $0.updated < cutoff }
        let oldSpelling = spelling
        spelling.entries.removeAll { $0.updated < cutoff }
        guard !expired.isEmpty || oldSpelling.entries.count != spelling.entries.count else { return }
        let old = documents, oldDeletions = deletions
        for doc in expired { deletions.ids[doc.key] = now() }
        documents.removeAll { deletions.ids[$0.key] != nil }
        do { try writeState() }
        catch {
            spelling = oldSpelling
            documents = old
            deletions = oldDeletions
            storageIssue = "Could not apply writing retention. Learning is paused."
            onErase?()
            onChange?(true)
            return
        }
        refreshCounts()
        onErase?()
        onChange?(true)
        onSyncNeeded?()
    }

    private func trim() -> Bool {
        documents.sort { $0.updated < $1.updated }
        let count = documents.count
        var total = documents.reduce(0) { $0 + $1.text.count }
        var removed = 0
        while total > maxCharacters, removed < documents.count {
            let doc = documents[removed]
            deletions.ids[doc.key] = now()
            total -= doc.text.count
            removed += 1
        }
        documents.removeFirst(removed)
        if retentionDays > 0 {
            let cutoff = now().addingTimeInterval(-Double(retentionDays) * 86400)
            for doc in documents where doc.updated < cutoff { deletions.ids[doc.key] = now() }
            documents.removeAll { deletions.ids[$0.key] != nil }
        }
        refreshCounts()
        return documents.count != count
    }

    private func refreshCounts() {
        documentCount = documents.count + spelling.entries.count
        characterCount = documents.reduce(0) { $0 + $1.text.count }
            + spelling.entries.reduce(0) { $0 + $1.change.original.count + $1.change.corrected.count }
    }

    private func writeState() throws {
        guard storageIssue == nil, let key else { throw WritingStorageError.keyUnavailable }
        let state = State(documents: documents.filter { $0.scope == nil }, erasedBefore: erasedBefore,
                          deletions: deletions, scopedDocuments: documents.filter { $0.scope != nil }, spelling: spelling)
        let data = try JSONEncoder().encode(state)
        let sealed = try AES.GCM.seal(data, using: key).combined!
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try sealed.write(to: fileURL, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }

    private func persist(invalidatesIndex: Bool) {
        do { try writeState() }
        catch {
            storageIssue = "Could not save learned writing. Learning is paused; retry secure storage before continuing."
            onErase?()
        }
        onChange?(invalidatesIndex || storageIssue != nil)
        onSyncNeeded?()
    }

    private func load() {
        do {
            let data = try secureKey()
            let candidate = SymmetricKey(data: data)
            spelling = SpellingMemory()
            if FileManager.default.fileExists(atPath: fileURL.path) {
                let sealed = try SecureStorageFile.read(fileURL, maximumBytes: 16 * 1024 * 1024)
                let plain = try AES.GCM.open(AES.GCM.SealedBox(combined: sealed), using: candidate)
                if let state = try? JSONDecoder().decode(State.self, from: plain) {
                    spelling = state.spelling ?? SpellingMemory()
                    erasedBefore = state.erasedBefore
                    deletions = state.deletions ?? Deletions()
                    documents = (state.documents + (state.scopedDocuments ?? []))
                        .compactMap(Self.validatedDocument).filter { survives($0) }
                } else {
                    documents = try JSONDecoder().decode([Document].self, from: plain).compactMap(Self.validatedDocument)
                }
            }
            // Prove the key can decrypt an existing legacy store before cleanup.
            if !FileManager.default.fileExists(atPath: fileURL.path),
               FileManager.default.fileExists(atPath: legacyHistoryURL.path) {
                _ = try AES.GCM.open(AES.GCM.SealedBox(combined: SecureStorageFile.read(legacyHistoryURL, maximumBytes: 16 * 1024 * 1024)), using: candidate)
            }
            guard try keyVault.read() == data else { throw WritingStorageError.conflictingKey }
            key = candidate
            storageIssue = nil
            if FileManager.default.fileExists(atPath: keyURL.path) {
                try FileManager.default.removeItem(at: keyURL)
            }
            refreshCounts()
        } catch {
            key = nil
            storageIssue = (error as? WritingStorageError)?.localizedDescription
                ?? WritingStorageError.unreadableHistory.localizedDescription
        }
    }

    func retrySecureStorage() {
        load()
        enforceRetention()
        onErase?()
        onChange?(true)
    }

    /// One-time import of the old snippet history (entries only).
    private func importLegacyHistory() {
        guard erasedBefore == nil else { return }
        let marker = "writingStoreImportedLegacy"
        guard !UserDefaults.standard.bool(forKey: marker) else { return }
        guard FileManager.default.fileExists(atPath: legacyHistoryURL.path), let key,
              let sealed = try? SecureStorageFile.read(legacyHistoryURL, maximumBytes: 16 * 1024 * 1024),
              let box = try? AES.GCM.SealedBox(combined: sealed),
              let data = try? AES.GCM.open(box, using: key) else { return }
        struct Legacy: Decodable { var entries: [String] }
        let entries = (try? JSONDecoder().decode(Legacy.self, from: data).entries)
            ?? (try? JSONDecoder().decode([String].self, from: data)) ?? []
        for entry in entries { record(entry, bundleId: "imported", storedScope: nil, fieldKey: nil, kind: .message) }
        if storageIssue == nil { UserDefaults.standard.set(true, forKey: marker) }
        Log.shared.info("writingstore.writing_store_imported")
    }

    private func secureKey() throws -> Data {
        let saved = try keyVault.read()
        if let saved, saved.count != 32 { throw WritingStorageError.invalidKey }
        var legacy: Data?
        if FileManager.default.fileExists(atPath: keyURL.path) {
            let attributes = try FileManager.default.attributesOfItem(atPath: keyURL.path)
            guard attributes[.type] as? FileAttributeType == .typeRegular,
                  (attributes[.size] as? NSNumber)?.intValue == 32 else { throw WritingStorageError.invalidKey }
            legacy = try SecureStorageFile.read(keyURL, maximumBytes: 32)
        }
        if let saved {
            if let legacy, saved != legacy { throw WritingStorageError.conflictingKey }
            return saved
        }
        let exists = FileManager.default.fileExists(atPath: fileURL.path)
            || FileManager.default.fileExists(atPath: legacyHistoryURL.path)
        guard legacy != nil || !exists else { throw WritingStorageError.invalidKey }
        let data = legacy ?? SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        try keyVault.insert(data)
        guard try keyVault.read() == data else { throw WritingStorageError.conflictingKey }
        return data
    }
}

/// Suffix index over the writing store, rebuilt in the background after changes.
@MainActor
final class PersonalIndex {
    static let shared = PersonalIndex(
        privacyFilter: { permitsLearning(bundleId: $0.bundleId, host: $0.host) },
        requestFilter: { permitsLearning(bundleId: $0.bundleId, host: $0.host) },
        crossAppFilter: { !AppPolicyStore.policy(forBundleId: $0.bundleId, host: $0.host).isConversationApp }
    )
    private(set) var index: ScopedWritingIndex?
    private var rebuild: Task<Void, Never>?
    private let store: WritingStore
    private let rebuildDelay: TimeInterval
    private let privacyFilter: (WritingStore.Document) -> Bool
    private let requestFilter: (WritingScope) -> Bool
    private let crossAppFilter: (WritingStore.Document) -> Bool

    init(store: WritingStore = .shared, rebuildDelay: TimeInterval = 0.5,
         privacyFilter: @escaping (WritingStore.Document) -> Bool = { _ in true },
         requestFilter: @escaping (WritingScope) -> Bool = { _ in true },
         crossAppFilter: @escaping (WritingStore.Document) -> Bool = { _ in true }) {
        self.store = store
        self.rebuildDelay = rebuildDelay
        self.privacyFilter = privacyFilter
        self.requestFilter = requestFilter
        self.crossAppFilter = crossAppFilter
    }

    private static func permitsLearning(bundleId: String, host: String?) -> Bool {
        (host != nil || !ContentAccessPolicy.isBrowser(bundleId))
            && AppSettings.shared.allowsLearning(bundleId: bundleId, host: host)
    }

    func invalidate() {
        rebuild?.cancel()
        index = nil
    }

    func refresh() { scheduleRebuild(delay: 0, invalidate: true) }

    func start() {
        store.onChange = { [weak self] invalidate in self?.scheduleRebuild(invalidate: invalidate) }
        refresh()
    }

    func hint(after typed: String, bundleId: String, scope: PersonalizationScope, enabled: Bool) -> RetrievalHint? {
        hint(after: typed, scope: WritingScope(bundleId: bundleId), reuse: scope, enabled: enabled)
    }

    func hint(after typed: String, scope: WritingScope, reuse: PersonalizationScope, enabled: Bool) -> RetrievalHint? {
        guard enabled, store.storageIssue == nil, requestFilter(scope) else { return nil }
        return index?.continuation(after: typed, in: WritingStore.storedScope(scope), reuse: reuse)
    }

    private func scheduleRebuild(delay: TimeInterval? = nil, invalidate: Bool) {
        rebuild?.cancel()
        if invalidate { index = nil }
        let delay = delay ?? rebuildDelay
        rebuild = Task { [weak self] in
            if delay > 0 { try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
            guard !Task.isCancelled, let self else { return }
            let documents = self.store.allDocuments.filter(self.privacyFilter).map { doc in
                let scope = doc.scope ?? WritingScope(bundleId: doc.bundleId, host: doc.host)
                return ScopedWritingIndex.Document(text: doc.text, scope: scope, updated: doc.updated, isLegacy: doc.scope == nil,
                                                   allowsCrossAppReuse: self.crossAppFilter(doc))
            }
            let built = await Task.detached(priority: .utility) { ScopedWritingIndex(documents: documents) }.value
            guard !Task.isCancelled else { return }
            self.index = built.isEmpty ? nil : built
            Log.shared.debug("writingstore.personal_index")
        }
    }
}
