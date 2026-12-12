import Combine
import CommonCrypto
import CryptoKit
import Foundation
import Security

/// Sync between Macs through iCloud Drive, end-to-end encrypted (Cotypist syncs
/// over iCloud too; CloudKit needs a paid developer account, iCloud Drive
/// doesn't). Each Mac writes one AES-GCM-sealed file to
/// iCloud Drive/TabType Sync/ with its settings and learned writing; the key is
/// derived from a passphrase the user sets on every Mac, so Apple only ever
/// stores ciphertext. Merge: the newest settings win; writing is combined.
@MainActor
final class SyncManager: ObservableObject {
    static let shared = SyncManager(defaults: .standard, settings: .shared) { .shared }

    @Published private(set) var status = ""
    @Published private(set) var otherMacs = 0

    private let defaults: UserDefaults
    private let settings: AppSettings
    private let resolveStore: @MainActor () -> WritingStore
    private var store: WritingStore { resolveStore() }
    private var settingsWatch: AnyCancellable?
    private var timer: Timer?
    private var pendingSync: DispatchWorkItem?
    private var applyingRemote = false

    private static let enabledKey = "syncEnabled"
    private static let machineKey = "syncMachineID"
    private static let settingsChangedKey = "syncSettingsChangedAt"
    private static let keychainService = "app.tabtype.sync"

    var enabled: Bool {
        get { defaults.bool(forKey: Self.enabledKey) }
        set {
            defaults.set(newValue, forKey: Self.enabledKey)
            objectWillChange.send()
            if newValue { start() } else { stop(); status = "" }
        }
    }

    var hasPassphrase: Bool { Self.readPassphrase() != nil }

    /// iCloud Drive's folder for TabType (nil when iCloud Drive is off).
    var folder: URL? {
        let drive = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true)
        guard FileManager.default.fileExists(atPath: drive.path) else { return nil }
        return drive.appendingPathComponent("TabType Sync", isDirectory: true)
    }

    private var machineID: String {
        if let id = defaults.string(forKey: Self.machineKey) { return id }
        let id = UUID().uuidString
        defaults.set(id, forKey: Self.machineKey)
        return id
    }

    private var settingsChangedAt: Date {
        get { defaults.object(forKey: Self.settingsChangedKey) as? Date ?? .distantPast }
        set { defaults.set(newValue, forKey: Self.settingsChangedKey) }
    }

    init(defaults: UserDefaults, settings: AppSettings, store: @escaping @MainActor () -> WritingStore) {
        self.defaults = defaults
        self.settings = settings
        self.resolveStore = store
    }

    func start() {
        guard enabled else { return }
        settingsWatch = settings.objectWillChange.sink { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.applyingRemote else { return }
                self.settingsChangedAt = Date()
                self.scheduleSync(after: 5)
            }
        }
        store.onSyncNeeded = { [weak self] in
            guard let self else { return }
            self.scheduleSync(after: self.store.documentCount == 0 ? 0 : 30)
        }
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 10 * 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.syncNow() }
        }
        syncNow()
    }

    func stop() {
        pendingSync?.cancel()
        pendingSync = nil
        settingsWatch = nil
        timer?.invalidate()
        timer = nil
        store.onSyncNeeded = nil
    }

    func setPassphrase(_ passphrase: String) {
        guard passphrase.count >= 12 else { status = "Use at least 12 characters"; return }
        do { try Self.storePassphrase(passphrase) }
        catch { status = "Could not save the sync passphrase; the previous value is preserved"; return }
        objectWillChange.send()
        syncNow()
    }

    private func scheduleSync(after delay: TimeInterval) {
        pendingSync?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.syncNow() }
        pendingSync = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    // MARK: Sync

    struct Payload: Codable {
        var machine: String
        var written: Date
        var settingsChangedAt: Date
        var settings: SyncedSettings
        var writing: [WritingStore.Document]
        var erasedBefore: Date? = nil
        var privacyVersion: Int? = 2
        var deletions: WritingStore.Deletions? = nil
        /// Keep scoped writing away from older clients that apply `writing`
        /// across conversations. They still receive the deletion watermarks.
        var scopedWriting: [WritingStore.Document]? = nil

        init(machine: String, written: Date, settingsChangedAt: Date, settings: SyncedSettings,
             writing: [WritingStore.Document], erasedBefore: Date?, deletions: WritingStore.Deletions? = nil) {
            self.machine = machine
            self.written = written
            self.settingsChangedAt = settingsChangedAt
            self.settings = settings
            self.writing = writing.filter { $0.scope == nil }
            self.erasedBefore = erasedBefore
            self.deletions = deletions
            scopedWriting = writing.filter { $0.scope != nil }
        }

        var allWriting: [WritingStore.Document] { writing + (scopedWriting ?? []) }
    }

    func syncNow() {
        guard enabled else { return }
        guard store.storageIssue == nil else { status = "Secure writing storage is unavailable; sync is paused"; return }
        guard let folder else { status = "Turn on iCloud Drive to sync"; return }
        guard let passphrase = Self.readPassphrase() else { status = "Set a sync passphrase"; return }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let key = try Self.key(passphrase: passphrase, salt: try Self.salt(in: folder))

            // Read the other Macs first, then write ours with the merged result.
            var others = 0
            var unreadable = 0
            for file in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            where file.pathExtension == "tabtypesync" && file.deletingPathExtension().lastPathComponent != machineID {
                guard let sealed = try? SecureStorageFile.read(file, maximumBytes: 16 * 1024 * 1024),
                      let box = try? AES.GCM.SealedBox(combined: sealed),
                      let data = try? AES.GCM.open(box, using: key),
                      let payload = try? JSONDecoder().decode(Payload.self, from: data),
                      (payload.privacyVersion ?? 1) <= 2 else {
                    unreadable += 1
                    continue
                }
                others += 1
                store.merge(payload.allWriting, erasedBefore: payload.erasedBefore, deletions: payload.deletions)
                // Older peers cannot broaden the new privacy choices.
                if payload.privacyVersion == 2, payload.settingsChangedAt > settingsChangedAt {
                    applyingRemote = true
                    settings.apply(payload.settings)
                    applyingRemote = false
                    settingsChangedAt = payload.settingsChangedAt
                }
            }

            let mine = Payload(machine: Host.current().localizedName ?? "Mac", written: Date(),
                               settingsChangedAt: settingsChangedAt, settings: settings.syncSnapshot,
                               writing: store.allDocuments, erasedBefore: store.erasedBefore,
                               deletions: store.deletions)
            let sealed = try AES.GCM.seal(try JSONEncoder().encode(mine), using: key).combined!
            try sealed.write(to: folder.appendingPathComponent("\(machineID).tabtypesync"), options: .atomic)

            otherMacs = others
            let time = Date().formatted(date: .omitted, time: .shortened)
            status = unreadable > 0
                ? "Synced at \(time) — \(unreadable) Mac(s) use a different passphrase"
                : "Synced at \(time) with \(others) other Mac\(others == 1 ? "" : "s")"
        } catch {
            status = "Sync failed: \(error.localizedDescription)"
            Log.shared.info("syncmanager.sync")
        }
    }

    // MARK: Keys

    /// The folder's shared random salt (made by the first Mac to sync).
    static func salt(in folder: URL) throws -> Data {
        let url = folder.appendingPathComponent("salt")
        if FileManager.default.fileExists(atPath: url.path) {
            let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
            guard attrs[.type] as? FileAttributeType == .typeRegular,
                  (attrs[.size] as? NSNumber)?.intValue == 16 else { throw WritingStorageError.invalidKey }
            return try SecureStorageFile.read(url, maximumBytes: 16)
        }
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        guard !files.contains(where: { $0.pathExtension == "tabtypesync" }) else { throw WritingStorageError.invalidKey }
        var bytes = [UInt8](repeating: 0, count: 16)
        guard SecRandomCopyBytes(kSecRandomDefault, 16, &bytes) == errSecSuccess else { throw CocoaError(.fileWriteUnknown) }
        let salt = Data(bytes)
        do { try salt.write(to: url, options: .withoutOverwriting) }
        catch {
            // Another Mac/process may have won creation; use only a valid salt.
            let existing = try SecureStorageFile.read(url, maximumBytes: 16)
            guard existing.count == 16 else { throw WritingStorageError.invalidKey }
            return existing
        }
        return salt
    }

    /// PBKDF2-HMAC-SHA256, 200k rounds.
    nonisolated static func key(passphrase: String, salt: Data) throws -> SymmetricKey {
        var derived = [UInt8](repeating: 0, count: 32)
        let pw = Array(passphrase.utf8)
        let status = salt.withUnsafeBytes { saltPtr in
            CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), pw.map { Int8(bitPattern: $0) }, pw.count,
                                 saltPtr.bindMemory(to: UInt8.self).baseAddress, salt.count,
                                 CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), 200_000, &derived, derived.count)
        }
        guard status == kCCSuccess else { throw CocoaError(.coderInvalidValue) }
        return SymmetricKey(data: derived)
    }

    private static func readPassphrase() -> String? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: keychainService,
                                    kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func storePassphrase(_ passphrase: String) throws {
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                   kSecAttrService as String: keychainService]
        let status = SecItemUpdate(base as CFDictionary, [kSecValueData as String: Data(passphrase.utf8)] as CFDictionary)
        if status == errSecSuccess { return }
        guard status == errSecItemNotFound else { throw WritingStorageError.keyUnavailable }
        var add = base
        add[kSecValueData as String] = Data(passphrase.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        guard SecItemAdd(add as CFDictionary, nil) == errSecSuccess else { throw WritingStorageError.keyUnavailable }
    }
}
