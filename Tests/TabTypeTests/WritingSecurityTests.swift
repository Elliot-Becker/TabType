import CryptoKit
import Security
import XCTest
@testable import TabType

@MainActor
final class WritingSecurityTests: XCTestCase {
    private func root() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    private func legacy(_ root: URL, key: Data = Data(repeating: 7, count: 32)) throws -> Data {
        let docs = [WritingStore.Document(key: "old", bundleId: "test", text: "Existing harmless writing must survive the migration.", updated: Date())]
        let sealed = try AES.GCM.seal(JSONEncoder().encode(docs), using: SymmetricKey(data: key)).combined!
        try sealed.write(to: root.appendingPathComponent("writing.enc"))
        try key.write(to: root.appendingPathComponent("history.key"))
        return sealed
    }

    func testMigrationPreservesWritingAndRemovesKeyFileOnlyAfterVerifiedVaultSave() throws {
        let dir = try root(), vault = TestWritingKeyVault()
        let original = try legacy(dir)
        let store = WritingStore(directory: dir, keyVault: vault)
        XCTAssertNil(store.storageIssue)
        XCTAssertEqual(store.documentCount, 1)
        XCTAssertEqual(vault.data, Data(repeating: 7, count: 32))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("history.key").path))
        XCTAssertEqual(try Data(contentsOf: dir.appendingPathComponent("writing.enc")), original)
        XCTAssertEqual(WritingStore(directory: dir, keyVault: vault).texts, store.texts)
    }

    func testMissingMalformedAndConflictingKeysNeverReplaceCiphertext() throws {
        for scenario in ["missing", "malformed", "conflicting", "locked", "corruptVault"] {
            let dir = try root(), vault = TestWritingKeyVault()
            let original = try legacy(dir)
            let file = dir.appendingPathComponent("history.key")
            switch scenario {
            case "missing": try FileManager.default.removeItem(at: file)
            case "malformed": try Data([1]).write(to: file)
            case "conflicting": vault.data = Data(repeating: 8, count: 32)
            case "corruptVault": vault.data = Data([1])
            default: vault.fails = true
            }
            let store = WritingStore(directory: dir, keyVault: vault)
            XCTAssertNotNil(store.storageIssue, scenario)
            store.record("This new sentence must not overwrite the old history.", bundleId: "test", fieldKey: nil, kind: .message)
            XCTAssertThrowsError(try store.eraseAll(), scenario)
            XCTAssertEqual(try Data(contentsOf: dir.appendingPathComponent("writing.enc")), original, scenario)
            XCTAssertEqual(vault.insertions, 0, scenario)
            XCTAssertTrue(store.allDocuments.isEmpty, scenario)
        }
    }

    func testLockedVaultCanRecoverWithoutRegeneratingOrLosingData() throws {
        let dir = try root(), vault = TestWritingKeyVault()
        let original = try legacy(dir)
        vault.fails = true
        let store = WritingStore(directory: dir, keyVault: vault)
        XCTAssertNotNil(store.storageIssue)
        vault.fails = false
        store.retrySecureStorage()
        XCTAssertNil(store.storageIssue)
        XCTAssertEqual(store.documentCount, 1)
        XCTAssertEqual(try Data(contentsOf: dir.appendingPathComponent("writing.enc")), original)
    }

    func testCorruptCiphertextPreservesOriginalAndLegacyKeyForRecovery() throws {
        let dir = try root(), vault = TestWritingKeyVault()
        _ = try legacy(dir)
        let corrupt = Data("not an encrypted state".utf8)
        try corrupt.write(to: dir.appendingPathComponent("writing.enc"))
        let store = WritingStore(directory: dir, keyVault: vault)
        XCTAssertNotNil(store.storageIssue)
        XCTAssertEqual(try Data(contentsOf: dir.appendingPathComponent("writing.enc")), corrupt)
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("history.key").path))
    }

    func testRecoveryEnforcesRetentionBeforeReusingWriting() throws {
        let dir = try root(), vault = TestWritingKeyVault()
        var clock = Date(timeIntervalSince1970: 1_000_000)
        let original = WritingStore(directory: dir, keyVault: vault, now: { clock })
        original.record("An old harmless sample must expire before it is reused.", bundleId: "test", fieldKey: nil, kind: .message)
        vault.fails = true
        let recovered = WritingStore(directory: dir, keyVault: vault, now: { clock })
        recovered.setRetention(days: 7)
        XCTAssertNotNil(recovered.storageIssue)
        clock = clock.addingTimeInterval(8 * 86400)
        vault.fails = false
        recovered.retrySecureStorage()
        XCTAssertNil(recovered.storageIssue)
        XCTAssertEqual(recovered.documentCount, 0)
        XCTAssertTrue(recovered.allDocuments.isEmpty)
    }

    /// Explicit local integration check. Uses a unique disposable item and never
    /// opens, replaces, or deletes the app's real learned-writing key.
    func testNativeKeychainInsertReadbackAndConflict() throws {
        guard ProcessInfo.processInfo.environment["TABTYPE_TEST_KEYCHAIN"] == "1" else {
            throw XCTSkip("Set TABTYPE_TEST_KEYCHAIN=1 for an isolated native Keychain check")
        }
        let service = "app.tabtype.tests.writing." + UUID().uuidString
        let account = "synthetic-only"
        defer {
            let cleanup: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service, kSecAttrAccount as String: account,
                kSecAttrSynchronizable as String: false]
            XCTAssertEqual(SecItemDelete(cleanup as CFDictionary), errSecSuccess)
        }
        let vault = KeychainWritingKeyVault(service: service, account: account)
        XCTAssertNil(try vault.read())
        let key = Data(repeating: 17, count: 32)
        try vault.insert(key)
        XCTAssertEqual(try vault.read(), key)
        try vault.insert(key)
        XCTAssertThrowsError(try vault.insert(Data(repeating: 18, count: 32)))
        XCTAssertEqual(try vault.read(), key)
    }

    func testAppDeletionBlocksUnknownStalePeerDocumentsAndAllowsNewWriting() throws {
        let a = WritingStore(directory: try root()), b = WritingStore(directory: try root())
        b.record("A private draft that the first Mac has never seen.", bundleId: "test", fieldKey: "draft", kind: .field)
        let stale = b.allDocuments
        try a.erase(bundleId: "test")
        a.merge(stale)
        XCTAssertEqual(a.documentCount, 0)
        b.merge([], deletions: a.deletions)
        XCTAssertEqual(b.documentCount, 0)
        b.record("A fresh draft written after adopting the deletion.", bundleId: "test", fieldKey: "draft", kind: .field)
        a.merge(b.allDocuments, deletions: b.deletions)
        XCTAssertEqual(a.documentCount, 1)
        XCTAssertNotEqual(a.allDocuments.first?.key, stale.first?.key)
    }

    func testWebsiteDeletionIncludesSubdomainsAndUnlabelledLegacyWriting() throws {
        let a = WritingStore(directory: try root()), b = WritingStore(directory: try root())
        for host in [nil, "mail.example.com", "other.test"] as [String?] {
            a.record("A harmless sample for this particular website.", bundleId: "browser", fieldKey: nil, kind: .message, host: host)
        }
        b.merge(a.allDocuments)
        let stale = b.allDocuments
        try a.erase(bundleId: "browser", host: "example.com")
        XCTAssertEqual(a.allDocuments.map(\.host), ["other.test"])
        var rewritten = stale
        for i in rewritten.indices { rewritten[i].updated = Date().addingTimeInterval(1000) }
        a.merge(rewritten)
        XCTAssertEqual(a.allDocuments.map(\.host), ["other.test"])
        b.merge([], deletions: a.deletions)
        b.record("A fresh sample after the website deletion.", bundleId: "browser", fieldKey: nil, kind: .message, host: "mail.example.com")
        a.merge(b.allDocuments, deletions: b.deletions)
        XCTAssertEqual(a.documentCount, 2)
    }

    func testRetentionDeletionSurvivesReloadAndAnOfflineRewrite() throws {
        let dir = try root(), vault = TestWritingKeyVault()
        var clock = Date(timeIntervalSince1970: 1_700_000_000)
        let store = WritingStore(directory: dir, keyVault: vault, now: { clock })
        store.record("An old sample that should expire after a week.", bundleId: "test", fieldKey: nil, kind: .message)
        var stale = store.allDocuments
        clock = clock.addingTimeInterval(8 * 86400)
        store.setRetention(days: 7)
        XCTAssertEqual(store.documentCount, 0)
        stale[0].updated = clock.addingTimeInterval(100)
        let reloaded = WritingStore(directory: dir, keyVault: vault, now: { clock })
        reloaded.merge(stale)
        XCTAssertEqual(reloaded.documentCount, 0)
        reloaded.record("A fresh sample after expiry remains useful.", bundleId: "test", fieldKey: nil, kind: .message)
        XCTAssertEqual(reloaded.documentCount, 1)
    }

    func testGlobalOffAndWebsiteExclusionsFailClosed() {
        func allowed(_ host: String?, enabled: Bool = true, choice: Bool? = nil) -> Bool {
            WritingLearningPolicy.allows(bundleId: "browser", host: host, enabled: enabled,
                appChoice: choice, excludedSites: ["example.com"], browser: true)
        }
        XCTAssertFalse(allowed("elsewhere.test", enabled: false, choice: true))
        XCTAssertFalse(allowed("mail.example.com"))
        XCTAssertFalse(allowed(nil))
        XCTAssertFalse(allowed("elsewhere.test", choice: false))
        XCTAssertTrue(allowed("elsewhere.test"))
    }

    func testSyncSaltIsNeverRegeneratedForExistingOrCorruptCloudData() throws {
        let dir = try root(), salt = dir.appendingPathComponent("salt")
        let created = try SyncManager.salt(in: dir)
        XCTAssertEqual(created.count, 16)
        XCTAssertEqual(try SyncManager.salt(in: dir), created)
        try Data([1]).write(to: salt)
        XCTAssertThrowsError(try SyncManager.salt(in: dir))
        XCTAssertEqual(try Data(contentsOf: salt), Data([1]))
        try FileManager.default.removeItem(at: salt)
        try Data([1]).write(to: dir.appendingPathComponent("other.tabtypesync"))
        XCTAssertThrowsError(try SyncManager.salt(in: dir))
        XCTAssertFalse(FileManager.default.fileExists(atPath: salt.path))
    }
}
