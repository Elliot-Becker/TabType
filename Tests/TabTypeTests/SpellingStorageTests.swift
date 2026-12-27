import Foundation
import TabTypeKit
import XCTest
@testable import TabType

@MainActor
final class SpellingStorageTests: XCTestCase {
    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func teach(_ scope: WritingScope, to store: WritingStore) {
        for _ in 1...2 {
            store.rejectCorrection(SpellingChange(original: "Otay", corrected: "Okay"), scope: scope, language: "en")
        }
    }

    func testSpellingIsEncryptedLocalOnlyAndErasable() async throws {
        let url = try directory()
        let vault = TestWritingKeyVault()
        let scope = WritingScope(bundleId: "chat", conversationID: "messages:id:12345")
        let store = WritingStore(directory: url, keyVault: vault)
        teach(scope, to: store)
        XCTAssertEqual(store.documentCount, 1)
        XCTAssertEqual(store.appScopes.first?.bundleId, "chat")
        XCTAssertTrue(store.allDocuments.isEmpty)
        let encrypted = try Data(contentsOf: url.appendingPathComponent("writing.enc"))
        XCTAssertNil(encrypted.range(of: Data("Otay".utf8)))
        let reloaded = WritingStore(directory: url, keyVault: vault)
        XCTAssertTrue(reloaded.spellingPreferences(scope: scope, language: "en").protects("Otay"))
        try reloaded.erase(bundleId: "chat")
        XCTAssertFalse(reloaded.spellingPreferences(scope: scope, language: "en").protects("Otay"))
        teach(scope, to: reloaded)
        try reloaded.eraseAll()
        XCTAssertEqual(WritingStore(directory: url, keyVault: vault).documentCount, 0)
    }

    func testSiteDeletionRetentionAndRemoteErase() async throws {
        let url = try directory()
        let vault = TestWritingKeyVault()
        var time = Date()
        let store = WritingStore(directory: url, keyVault: vault, now: { time })
        let site = WritingScope(bundleId: "browser", host: "chat.example.com", conversationID: "1")
        let other = WritingScope(bundleId: "browser", host: "example.org", conversationID: "1")
        teach(site, to: store)
        XCTAssertFalse(store.spellingPreferences(scope: other, language: "en").protects("Otay"))
        teach(other, to: store)
        try store.erase(bundleId: "browser", host: "example.com")
        XCTAssertFalse(store.spellingPreferences(scope: site, language: "en").protects("Otay"))
        XCTAssertTrue(store.spellingPreferences(scope: other, language: "en").protects("Otay"))
        time = time.addingTimeInterval(8 * 86400)
        XCTAssertEqual(store.expiringCount(days: 7), 1)
        store.setRetention(days: 7)
        XCTAssertEqual(store.documentCount, 0)
        teach(site, to: store)
        store.merge([], erasedBefore: time)
        XCTAssertEqual(store.documentCount, 0)
    }
}
