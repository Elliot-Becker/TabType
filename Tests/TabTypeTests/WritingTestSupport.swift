import Foundation
@testable import TabType

@MainActor
final class TestWritingKeyVault: WritingKeyVault {
    var data: Data?
    var fails = false
    var insertions = 0
    static var directories: [String: TestWritingKeyVault] = [:]
    func read() throws -> Data? {
        if fails { throw WritingStorageError.keyUnavailable }
        return data
    }
    func insert(_ key: Data) throws {
        if fails { throw WritingStorageError.keyUnavailable }
        if let data, data != key { throw WritingStorageError.conflictingKey }
        data = key; insertions += 1
    }
}

extension WritingStore {
    convenience init(directory: URL) {
        let id = directory.standardizedFileURL.path
        let vault = TestWritingKeyVault.directories[id] ?? TestWritingKeyVault()
        TestWritingKeyVault.directories[id] = vault
        self.init(directory: directory, keyVault: vault)
    }
}
