import XCTest
@testable import TabType

final class UpdateFeedTests: XCTestCase {
    private let digest = String(repeating: "a", count: 64)
    private let base = "https://github.com/Elliot-Becker/TabType/releases"

    private func entry(_ version: String, draft: Bool = false, artifact: String = "TabType.dmg",
                       checksum: Bool = true, state: String = "uploaded", notes: String = "") -> [String: Any] {
        var asset = ["browser_download_url": "\(base)/download/v\(version)/\(artifact)", "state": state]
        if checksum { asset["digest"] = "sha256:" + digest }
        return ["draft": draft, "tag_name": "v" + version, "body": notes,
                "html_url": "\(base)/tag/v\(version)", "assets": [asset]]
    }

    private func feed(_ entries: [[String: Any]]) throws -> Data {
        try JSONSerialization.data(withJSONObject: entries)
    }

    func testLatestBuildSkipsDraftsAndIncompleteUploads() throws {
        let data = try feed([
            entry("4.0", draft: true), entry("3.2", artifact: "source.zip"),
            entry("3.1", state: "starter"), entry("3.0", checksum: false),
            entry("2.9"), entry("2.10"), entry("2.4")
        ])
        let release = try XCTUnwrap(UpdateRelease.latest(in: data))
        XCTAssertEqual(release.version, "2.10")
        XCTAssertEqual(release.menuTitle, "Update Available · 2.10…")
        XCTAssertEqual(release.sha256, digest)
    }

    func testReleaseNotesFallbackAndEmptyFeed() throws {
        let notes = "SHA-256: \(digest.uppercased())"
        let data = try feed([entry("2.2.0-beta", checksum: false, notes: notes)])
        XCTAssertEqual(try UpdateRelease.latest(in: data)?.sha256, digest)
        XCTAssertNil(try UpdateRelease.latest(in: feed([])))
        XCTAssertNil(try UpdateRelease.latest(in: feed([entry("2.2.0", checksum: false)])))
        let conflict = "SHA-256: " + String(repeating: "b", count: 64)
        XCTAssertNil(try UpdateRelease.latest(in: feed([entry("2.2.0", notes: conflict)])))
        XCTAssertThrowsError(try UpdateRelease.latest(in: Data("{}".utf8)))
    }

    func testSuccessfulCheckAndOptOutAcrossLaunches() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let now = Date()
        let release = try XCTUnwrap(UpdateRelease.latest(in: feed([entry("2.2.0")])))
        let history = UpdateHistory(defaults: defaults, currentVersion: "2.1.0")
        XCTAssertTrue(history.isDue(at: now))
        history.record(release, at: now)
        XCTAssertFalse(history.isDue(at: now.addingTimeInterval(3600)))
        XCTAssertTrue(history.isDue(at: now.addingTimeInterval(24 * 3600)))
        XCTAssertEqual(UpdateHistory(defaults: defaults, currentVersion: "2.1.0").available, release)
        XCTAssertNil(UpdateHistory(defaults: defaults, currentVersion: "2.2.0").available)
        history.automatic = false
        XCTAssertFalse(history.isDue(at: now.addingTimeInterval(24 * 3600)))
        history.record(release, at: now)
        history.automatic = true
        XCTAssertNil(history.available)
        XCTAssertTrue(history.isDue(at: now))
    }

    @MainActor
    func testRefreshPreservesKnownUpdateUntilSuperseded() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let newer = try feed([entry("2.2.0")])
        let older = try feed([entry("2.0.0")])
        var replies = [newer, Data("invalid".utf8), older]
        let updater = Updater(defaults: defaults, currentVersion: "2.1.0") { replies.removeFirst() }
        await updater.check()
        let release = try XCTUnwrap(updater.state.availableRelease)
        XCTAssertEqual(release.version, "2.2.0")
        XCTAssertEqual(Updater(defaults: defaults, currentVersion: "2.1.0").state, .available(release))
        await updater.check()
        guard case .failed = updater.state else { return XCTFail("Expected an invalid response") }
        XCTAssertEqual(updater.state.availableRelease, release)
        await updater.check()
        XCTAssertEqual(updater.state, .upToDate)
        XCTAssertNil(Updater(defaults: defaults, currentVersion: "2.1.0").state.availableRelease)
    }

    @MainActor
    func testAutomaticCheckPublishesAndRestoresBadgeWithoutAnotherRequest() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let newer = try feed([entry("2.2.0")])
        let updater = Updater(defaults: defaults, currentVersion: "2.1.0") { newer }
        let request = try XCTUnwrap(updater.checkIfDue())
        await request.value
        let release = try XCTUnwrap(updater.state.availableRelease)
        XCTAssertEqual(release.menuTitle, "Update Available · 2.2.0…")
        let relaunched = Updater(defaults: defaults, currentVersion: "2.1.0") {
            XCTFail("A recent check should be reused")
            return Data()
        }
        XCTAssertEqual(relaunched.state.availableRelease, release)
        XCTAssertNil(relaunched.checkIfDue())
        relaunched.automatic = false
        XCTAssertNil(relaunched.state.availableRelease)
    }

    @MainActor
    func testAutomaticCheckRespectsOptOutDuringFetch() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let newer = try feed([entry("2.2.0")])
        weak var controller: Updater?
        let updater = Updater(defaults: defaults, currentVersion: "2.1.0") {
            controller?.automatic = false
            return newer
        }
        controller = updater
        let request = try XCTUnwrap(updater.checkIfDue())
        XCTAssertNil(updater.checkIfDue())
        await request.value
        XCTAssertTrue(request.isCancelled)
        XCTAssertFalse(updater.automatic)
        XCTAssertEqual(updater.state, .idle)
        XCTAssertNil(updater.checkIfDue())
    }

    @MainActor
    func testManualCheckWorksWithAutomaticChecksDisabled() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let newer = try feed([entry("2.2.0")])
        let updater = Updater(defaults: defaults, currentVersion: "2.1.0") { newer }
        updater.automatic = false
        XCTAssertNil(updater.checkIfDue())
        XCTAssertEqual(updater.state, .idle)
        await updater.check()
        XCTAssertEqual(updater.state.availableRelease?.version, "2.2.0")
        XCTAssertNil(Updater(defaults: defaults, currentVersion: "2.1.0").state.availableRelease)
    }
}
