import XCTest
@testable import TabType

@MainActor
final class DiagnosticRetentionTests: XCTestCase {
    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    func testDeleteDiagnosticsRemovesLegacyCapturesAndLeavesOtherFiles() throws {
        let root = try directory()
        let outside = try directory()
        let keep = outside.appendingPathComponent("keep.png")
        try Data([1]).write(to: keep)
        for name in ["tabtype.log", "tabtype.1.log", "unrelated.txt"] { try Data([1]).write(to: root.appendingPathComponent(name)) }
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("fit"), withDestinationURL: outside)
        try Log.clearFiles(in: root)
        try Log.clearFiles(in: root)
        XCTAssertTrue(FileManager.default.fileExists(atPath: keep.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("unrelated.txt").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("tabtype.log").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("fit").path))
    }

    func testEventLogsUseBoundedMetricsAndOwnerOnlyFiles() throws {
        let root = try directory()
        let log = Log(directory: root)
        log.info("prediction.completed", count: -3, milliseconds: Int.max)
        log.debug("must.not.appear")
        log.flush()
        let file = root.appendingPathComponent("events-v2.log")
        let text = try String(contentsOf: file, encoding: .utf8)
        XCTAssertTrue(text.contains("prediction.completed count=0 milliseconds=60000"))
        XCTAssertFalse(text.contains("must.not.appear"))
        let attrs = try FileManager.default.attributesOfItem(atPath: file.path)
        XCTAssertEqual((attrs[.posixPermissions] as? NSNumber)?.intValue, 0o600)
    }

    func testLoggerRefusesToFollowAnExistingLogSymlink() throws {
        let root = try directory(), outside = try directory()
        let target = outside.appendingPathComponent("keep.txt")
        try Data("keep unchanged".utf8).write(to: target)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("events-v2.log"), withDestinationURL: target)
        let log = Log(directory: root)
        log.info("harmless.event")
        log.flush()
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "keep unchanged")
    }

}
