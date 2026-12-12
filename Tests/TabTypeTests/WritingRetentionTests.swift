import CryptoKit
import TabTypeKit
import XCTest
@testable import TabType

@MainActor
final class WritingRetentionTests: XCTestCase {
    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    func testEraseCannotBeReversedByStaleOrLegacyPeer() throws {
        let root = try directory()
        let store = WritingStore(directory: root)
        store.record("Old writing that should never return after erasing.", bundleId: "test", fieldKey: nil, kind: .message)
        let old = store.allDocuments
        var synced = false
        store.onSyncNeeded = { synced = true }
        try Data("legacy".utf8).write(to: root.appendingPathComponent("typing-history.enc"))
        try Data("pending".utf8).write(to: root.appendingPathComponent("import-writing.jsonl"))
        try store.eraseAll()
        XCTAssertTrue(synced)
        XCTAssertNotNil(store.erasedBefore)
        XCTAssertEqual(store.documentCount, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("typing-history.enc").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("import-writing.jsonl").path))
        store.merge(old)
        XCTAssertEqual(store.documentCount, 0)
        let reloaded = WritingStore(directory: root)
        reloaded.merge(old)
        XCTAssertEqual(reloaded.documentCount, 0)
        XCTAssertEqual(reloaded.erasedBefore, store.erasedBefore)
        // A stale peer can rewrite a draft after the erase; it must adopt the erase first.
        var rewritten = old[0]
        rewritten.updated = Date().addingTimeInterval(10)
        reloaded.merge([rewritten])
        XCTAssertEqual(reloaded.documentCount, 0)
    }

    func testOfflineEditedCopyCannotReturnAfterPeerAdoptsDeletion() throws {
        let a = WritingStore(directory: try directory())
        let b = WritingStore(directory: try directory())
        a.record("An old private draft that must remain erased.", bundleId: "test", fieldKey: "draft", kind: .field)
        b.merge(a.allDocuments)
        try a.eraseAll()
        b.record("An old private draft that must remain erased. Minor offline edit.", bundleId: "test", fieldKey: "draft", kind: .field)
        b.merge([], erasedBefore: a.erasedBefore)
        a.merge(b.allDocuments, erasedBefore: b.erasedBefore)
        XCTAssertEqual(b.documentCount, 0)
        XCTAssertEqual(a.documentCount, 0)
    }

    func testDeletionPropagatesAndNewWritingStillMerges() throws {
        let a = WritingStore(directory: try directory())
        let b = WritingStore(directory: try directory())
        a.record("A harmless original sentence to learn from.", bundleId: "test", fieldKey: nil, kind: .message)
        b.merge(a.allDocuments)
        XCTAssertEqual(b.documentCount, 1)
        try a.eraseAll()
        b.merge([], erasedBefore: a.erasedBefore)
        XCTAssertEqual(b.documentCount, 0)
        b.record("A newly written sentence after the deletion.", bundleId: "test", fieldKey: nil, kind: .message)
        a.merge(b.allDocuments, erasedBefore: b.erasedBefore)
        XCTAssertEqual(a.texts, b.texts)
        XCTAssertEqual(a.documentCount, 1)
    }

    func testLegacyEncryptedArrayStillLoads() throws {
        let root = try directory()
        let keyData = Data(repeating: 7, count: 32)
        try keyData.write(to: root.appendingPathComponent("history.key"))
        let docs = [WritingStore.Document(key: "legacy", bundleId: "test", text: "Existing legitimate writing is preserved.", updated: Date())]
        let box = try AES.GCM.seal(JSONEncoder().encode(docs), using: SymmetricKey(data: keyData))
        try box.combined!.write(to: root.appendingPathComponent("writing.enc"))
        let store = WritingStore(directory: root)
        XCTAssertEqual(store.allDocuments, docs)
    }

    func testScopedWritingReloadsAndDoesNotAppearInTheLegacyPartition() throws {
        let root = try directory()
        let vault = TestWritingKeyVault()
        let store = WritingStore(directory: root, keyVault: vault)
        let chat = WritingScope(bundleId: "com.apple.MobileSMS", conversationID: "contact:Alex Example")
        store.record("I can call after my appointment.", scope: chat, fieldKey: nil, kind: .message)
        let doc = try XCTUnwrap(store.allDocuments.first)
        XCTAssertEqual(doc.scope, WritingStore.storedScope(chat))
        XCTAssertNotEqual(doc.scope?.conversationID, chat.conversationID)

        let reloaded = WritingStore(directory: root, keyVault: vault)
        XCTAssertEqual(reloaded.allDocuments, [doc])
        let key = SymmetricKey(data: try XCTUnwrap(vault.data))
        let box = try AES.GCM.SealedBox(combined: Data(contentsOf: root.appendingPathComponent("writing.enc")))
        let data = try AES.GCM.open(box, using: key)
        struct LegacyState: Decodable { let documents: [WritingStore.Document] }
        XCTAssertTrue(try JSONDecoder().decode(LegacyState.self, from: data).documents.isEmpty)
    }

    func testShortWritingIsRecordedOnlyForItsVerifiedConversation() throws {
        let store = WritingStore(directory: try directory())
        let app = "com.apple.MobileSMS"
        store.record("I can help.", scope: WritingScope(bundleId: app, isConversation: true), fieldKey: nil, kind: .message)
        XCTAssertTrue(store.allDocuments.isEmpty)
        let alex = WritingScope(bundleId: app, conversationID: "alex")
        let taylor = WritingScope(bundleId: app, conversationID: "taylor")
        store.record("I can help.", scope: alex, fieldKey: nil, kind: .message)
        store.record("I can help.", scope: taylor, fieldKey: nil, kind: .message)
        store.record("I can help.", scope: alex, fieldKey: nil, kind: .message)
        XCTAssertEqual(Set(store.allDocuments.compactMap(\.scope)), Set([alex, taylor].map(WritingStore.storedScope)))
        XCTAssertEqual(store.documentCount, 2)
    }

    func testRepeatedWritingRemainsEvidenceAcrossSeparateSends() throws {
        let store = WritingStore(directory: try directory())
        let chat = WritingScope(bundleId: "com.apple.MobileSMS", conversationID: "alex")
        let text = "I can call after my appointment."
        store.merge([WritingStore.Document(key: "previous-send", bundleId: chat.bundleId, text: text,
                                           updated: Date().addingTimeInterval(-60), scope: WritingStore.storedScope(chat))])
        store.record(text, scope: chat, fieldKey: nil, kind: .message)
        XCTAssertEqual(store.documentCount, 2)
    }

    func testExcerptsAccumulateForOneDraftWithoutDuplicatingAnObservation() throws {
        let root = try directory()
        let store = WritingStore(directory: root)
        let scope = WritingScope(bundleId: "com.apple.Notes")
        let first = "A note about the agenda for Thursday."
        let second = "A later addition about the financial review."
        for item in [first, second, first] {
            store.record(item, scope: scope, fieldKey: "Agenda", kind: .excerpt)
        }
        XCTAssertEqual(Set(WritingStore(directory: root).texts), Set([first, second]))
        XCTAssertEqual(store.documentCount, 2)
    }

    func testScopedSyncKeepsLegacyReadersFromFlatteningConversationHistory() throws {
        let a = WritingStore(directory: try directory())
        let b = WritingStore(directory: try directory())
        let chat = WritingScope(bundleId: "com.apple.MobileSMS", conversationID: "alex")
        a.record("This sentence stays with this conversation.", scope: chat, fieldKey: nil, kind: .message)
        let source = SyncManager.Payload(machine: "Test Mac", written: Date(), settingsChangedAt: Date(),
                                         settings: AppSettings.shared.syncSnapshot, writing: a.allDocuments, erasedBefore: nil)
        let encoded = try JSONEncoder().encode(source)
        struct LegacyPayload: Decodable { let writing: [WritingStore.Document] }
        XCTAssertTrue(try JSONDecoder().decode(LegacyPayload.self, from: encoded).writing.isEmpty)

        let payload = try JSONDecoder().decode(SyncManager.Payload.self, from: encoded)
        b.merge(payload.allWriting, erasedBefore: payload.erasedBefore, deletions: payload.deletions)
        XCTAssertEqual(b.allDocuments, a.allDocuments)
        try b.eraseAll()
        b.merge(payload.allWriting, erasedBefore: payload.erasedBefore)
        XCTAssertTrue(b.allDocuments.isEmpty)
    }

    func testWebsiteDeletionAlsoRevokesScopedWritingOnAnOfflinePeer() throws {
        let a = WritingStore(directory: try directory())
        let b = WritingStore(directory: try directory())
        let chat = WritingScope(bundleId: "browser", host: "chat.example.com", conversationID: "alex")
        a.record("This conversation phrase belongs on one website.", scope: chat, fieldKey: nil, kind: .message)
        b.merge(a.allDocuments)
        XCTAssertEqual(b.allDocuments.first?.host, "chat.example.com")
        try a.erase(bundleId: "browser", host: "example.com")
        a.merge(b.allDocuments)
        XCTAssertTrue(a.allDocuments.isEmpty)
        b.merge([], deletions: a.deletions)
        XCTAssertTrue(b.allDocuments.isEmpty)
        b.record("This new message was sent after the website deletion.", scope: chat, fieldKey: nil, kind: .message)
        a.merge(b.allDocuments, deletions: b.deletions)
        XCTAssertEqual(a.documentCount, 1)
    }

}
