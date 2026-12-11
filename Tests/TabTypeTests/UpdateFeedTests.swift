import XCTest
@testable import TabType

final class UpdateFeedTests: XCTestCase {
    private let fork = "Elliot-Becker/TabType"
    private let checksum = String(repeating: "ab", count: 32)

    // MARK: Channel

    func testFeedComesFromTheSignedInfoPlistKey() {
        XCTAssertEqual(UpdateFeed.channel(bundleID: "app.tabtype.TabType", forkBuild: nil, updateRepo: fork),
                       .init(repo: fork, configured: true))
        XCTAssertEqual(UpdateFeed.channel(bundleID: "app.tabtype.TabType", forkBuild: nil, updateRepo: nil),
                       .init(repo: "nilava/TabType", configured: false))
    }

    func testForkBuildsUpdateOnlyWhenTheyCarryAFeed() {
        XCTAssertNil(UpdateFeed.channel(bundleID: "app.tabtype.TabType", forkBuild: "2026.12.09.1", updateRepo: nil))
        XCTAssertEqual(UpdateFeed.channel(bundleID: "app.tabtype.TabType", forkBuild: "2026.12.09.1", updateRepo: fork)?.repo, fork)
        XCTAssertFalse(Updater.permitsReleaseUpdates(forkBuild: "2026.12.09.1"))
        XCTAssertTrue(Updater.permitsReleaseUpdates(forkBuild: "2026.12.09.1", updateRepo: fork))
    }

    func testOnlyTheProductionBundleUpdates() {
        for id in ["app.tabtype.TabType.redesigntest", "app.tabtype.tabtype", "app.tabtype.TabType ", "", nil] as [String?] {
            XCTAssertNil(UpdateFeed.channel(bundleID: id, forkBuild: nil, updateRepo: fork), String(describing: id))
            XCTAssertNil(UpdateFeed.channel(bundleID: id, forkBuild: nil, updateRepo: nil), String(describing: id))
            XCTAssertFalse(Updater.permitsReleaseUpdates(forkBuild: nil, updateRepo: fork, bundleID: id))
        }
    }

    func testMalformedFeedDisablesUpdatesInsteadOfFallingBack() {
        for repo in ["", "Elliot-Becker", "a/b/c", "../x", "owner/..", "own er/x", "owner/x?y", "-owner/x", "https://github.com/a/b"] {
            XCTAssertNil(UpdateFeed.channel(bundleID: "app.tabtype.TabType", forkBuild: nil, updateRepo: repo), repo)
        }
        XCTAssertEqual(UpdateFeed.releasesAPI(for: .init(repo: fork, configured: true)).absoluteString,
                       "https://api.github.com/repos/Elliot-Becker/TabType/releases?per_page=20")
    }

    // MARK: Versions and checksums

    func testTagsMustBePlainVersions() {
        XCTAssertEqual(UpdateFeed.version(fromTag: "v2.3.0"), "2.3.0")
        XCTAssertEqual(UpdateFeed.version(fromTag: "2.3"), "2.3")
        for tag in ["v2", "v2.3.0-beta", "latest", "v2.x.0", "v2.3.0.1.5", "vv2.3.0", " v2.3.0"] {
            XCTAssertNil(UpdateFeed.version(fromTag: tag), tag)
        }
    }

    func testIsNewer() {
        XCTAssertTrue(UpdateFeed.isNewer("2.3.0", than: "2.2.0"))
        XCTAssertTrue(UpdateFeed.isNewer("2.10", than: "2.9.9"))
        XCTAssertFalse(UpdateFeed.isNewer("2.2.0", than: "2.2"))
        XCTAssertFalse(UpdateFeed.isNewer("2.1.9", than: "2.2.0"))
    }

    func testChecksumMustBeUnambiguous() {
        XCTAssertEqual(UpdateFeed.sha256(inNotes: "**SHA-256** `\(checksum.uppercased())`"), checksum)
        XCTAssertEqual(UpdateFeed.sha256(inNotes: "**SHA-256** `\(checksum)`\nagain: SHA-256 `\(checksum)`"), checksum)
        let other = String(repeating: "cd", count: 32)
        XCTAssertNil(UpdateFeed.sha256(inNotes: "**SHA-256** `\(checksum)`\n**SHA-256** `\(other)`"))
        XCTAssertNil(UpdateFeed.sha256(inNotes: "**SHA-256** `\(checksum.dropLast())`"))
        XCTAssertNil(UpdateFeed.sha256(inNotes: "no checksum"))
    }

    // MARK: Release selection

    private func release(_ tag: String, assets: [[String: Any]]? = nil, draft: Bool = false, prerelease: Bool = false,
                         notes: String? = nil, repo: String? = nil) -> [String: Any] {
        let repo = repo ?? fork
        let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        return [
            "tag_name": tag, "draft": draft, "prerelease": prerelease,
            "html_url": "https://github.com/\(repo)/releases/tag/\(tag)",
            "body": notes ?? "**SHA-256** `\(checksum)`",
            "assets": assets ?? [asset(version: version, tag: tag, repo: repo)],
        ]
    }

    private func asset(version: String, tag: String, repo: String? = nil, name: String? = nil,
                       url: String? = nil, size: Int = 40_000_000) -> [String: Any] {
        let name = name ?? "TabType-\(version).dmg"
        return ["name": name, "size": size,
                "browser_download_url": url ?? "https://github.com/\(repo ?? fork)/releases/download/\(tag)/\(name)"]
    }

    private var forkChannel: UpdateFeed.Channel { .init(repo: fork, configured: true) }

    func testPicksTheNewestEligibleReleaseNotTheFirst() {
        let list = [release("v2.2.1"), release("v2.4.0", draft: true), release("v2.3.0"), release("v2.2.5")]
        guard case .available(let picked) = UpdateFeed.select(from: list, channel: forkChannel, currentVersion: "2.2.0")
        else { return XCTFail("expected an update") }
        XCTAssertEqual(picked.version, "2.3.0")
        XCTAssertEqual(picked.dmg.absoluteString, "https://github.com/\(fork)/releases/download/v2.3.0/TabType-2.3.0.dmg")
        XCTAssertEqual(picked.size, 40_000_000)
        XCTAssertEqual(picked.sha256, checksum)
        XCTAssertEqual(UpdateFeed.select(from: list, channel: forkChannel, currentVersion: "2.3.0"), .upToDate)
        XCTAssertEqual(UpdateFeed.select(from: [], channel: forkChannel, currentVersion: "2.3.0"), .noRelease)
    }

    func testForkFeedSkipsPreReleasesButUpstreamKeepsThem() {
        let pre = release("v2.3.0", prerelease: true)
        XCTAssertEqual(UpdateFeed.select(from: [pre], channel: forkChannel, currentVersion: "2.2.0"), .noRelease)
        let upstream = UpdateFeed.Channel(repo: "nilava/TabType", configured: false)
        let upstreamPre = release("v2.3.0", prerelease: true, repo: "nilava/TabType")
        guard case .available = UpdateFeed.select(from: [upstreamPre], channel: upstream, currentVersion: "2.2.0")
        else { return XCTFail("upstream pre-releases stay eligible") }
    }

    func testOnlyTheReleasesOwnNamedDMGIsAccepted() {
        let tag = "v2.3.0"
        let rejected: [[[String: Any]]] = [
            [asset(version: "2.3.0", tag: tag, name: "TabType.dmg")],
            [asset(version: "2.3.0", tag: tag, name: "TabType-2.2.9.dmg")],
            [asset(version: "2.3.0", tag: tag), asset(version: "2.3.0", tag: tag)],
            [asset(version: "2.3.0", tag: tag, url: "http://github.com/\(fork)/releases/download/v2.3.0/TabType-2.3.0.dmg")],
            [asset(version: "2.3.0", tag: tag, url: "https://evil.example/\(fork)/releases/download/v2.3.0/TabType-2.3.0.dmg")],
            [asset(version: "2.3.0", tag: tag, url: "https://github.com/someone/TabType/releases/download/v2.3.0/TabType-2.3.0.dmg")],
            [asset(version: "2.3.0", tag: tag, url: "https://github.com/\(fork)/releases/download/v2.2.0/TabType-2.3.0.dmg")],
            [asset(version: "2.3.0", tag: tag, url: "https://github.com/\(fork)/releases/download/v2.3.0/TabType-2.3.0.dmg?x=1")],
            [asset(version: "2.3.0", tag: tag, size: 0)],
            [asset(version: "2.3.0", tag: tag, size: 301 * 1024 * 1024)],
        ]
        for (i, assets) in rejected.enumerated() {
            XCTAssertNil(UpdateFeed.release(from: release(tag, assets: assets), repo: fork), "case \(i)")
        }
        XCTAssertNil(UpdateFeed.release(from: release(tag, notes: "no checksum"), repo: fork))
        XCTAssertNil(UpdateFeed.release(from: release("v2.3.0-beta"), repo: fork))
        XCTAssertNotNil(UpdateFeed.release(from: release(tag), repo: fork))
    }

    func testDownloadRedirectsStayOnGitHubAssetHosts() {
        for url in ["https://objects.githubusercontent.com/x", "https://release-assets.githubusercontent.com/x",
                    "https://github.com/a/b"] {
            XCTAssertTrue(UpdateFeed.isAllowedRedirect(URL(string: url)!), url)
        }
        for url in ["http://objects.githubusercontent.com/x", "https://example.com/x",
                    "https://objects.githubusercontent.com.evil.example/x", "https://objects.githubusercontent.com:8443/x",
                    "file:///tmp/x.dmg"] {
            XCTAssertFalse(UpdateFeed.isAllowedRedirect(URL(string: url)!), url)
        }
    }

    // MARK: Signed candidate

    func testCandidateMustMatchTheReleaseBeNewerAndStayOnTheFeed() throws {
        let release = UpdateFeed.Release(version: "2.3.0", tag: "v2.3.0", page: URL(string: "https://github.com")!,
                                         dmg: URL(string: "https://github.com")!, size: 1, sha256: checksum)
        let good = UpdateFeed.BundleFacts(bundleID: "app.tabtype.TabType", version: "2.3.0", updateRepo: fork)
        XCTAssertNoThrow(try UpdateFeed.checkCandidate(good, release: release, installedVersion: "2.2.0", channel: forkChannel))

        var wrong = good; wrong.bundleID = "app.tabtype.TabType.redesigntest"
        XCTAssertThrowsError(try UpdateFeed.checkCandidate(wrong, release: release, installedVersion: "2.2.0", channel: forkChannel))
        wrong = good; wrong.version = "2.1.0"
        XCTAssertThrowsError(try UpdateFeed.checkCandidate(wrong, release: release, installedVersion: "2.2.0", channel: forkChannel))
        XCTAssertThrowsError(try UpdateFeed.checkCandidate(good, release: release, installedVersion: "2.3.0", channel: forkChannel))
        wrong = good; wrong.updateRepo = "someone/TabType"
        XCTAssertThrowsError(try UpdateFeed.checkCandidate(wrong, release: release, installedVersion: "2.2.0", channel: forkChannel))
        wrong = good; wrong.updateRepo = nil
        XCTAssertThrowsError(try UpdateFeed.checkCandidate(wrong, release: release, installedVersion: "2.2.0", channel: forkChannel))
    }
}

/// The swap and rollback steps, with failures forced by missing files.
final class UpdateSwapTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("swap-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    private func app(_ name: String, marker: String) throws -> URL {
        let url = root.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try Data(marker.utf8).write(to: url.appendingPathComponent("marker"))
        return url
    }

    private func marker(_ url: URL) -> String? {
        (try? Data(contentsOf: url.appendingPathComponent("marker"))).map { String(decoding: $0, as: UTF8.self) }
    }

    func testSwapMovesTheOldCopyAsideAndTheNewOneIn() throws {
        let installed = try app("TabType.app", marker: "old")
        let staged = try app("staged.app", marker: "new")
        let backup = root.appendingPathComponent(".previous.app")
        try UpdateInstaller.swap(staged, into: installed, backup: backup)
        XCTAssertEqual(marker(installed), "new")
        XCTAssertEqual(marker(backup), "old")
    }

    func testFailedSwapPutsTheOriginalBack() throws {
        let installed = try app("TabType.app", marker: "old")
        let missing = root.appendingPathComponent("missing.app")
        let backup = root.appendingPathComponent(".previous.app")
        XCTAssertThrowsError(try UpdateInstaller.swap(missing, into: installed, backup: backup)) { error in
            XCTAssertEqual((error as? UpdateInstaller.SwapFailure)?.restored, true)
        }
        XCTAssertEqual(marker(installed), "old")
        XCTAssertFalse(FileManager.default.fileExists(atPath: backup.path))
    }

    func testRestoreSetsTheRejectedCopyAside() throws {
        let installed = try app("TabType.app", marker: "new")
        let backup = try app(".previous.app", marker: "old")
        let rejected = root.appendingPathComponent("rejected.app")
        try UpdateInstaller.restore(backup, into: installed, setAsideAt: rejected)
        XCTAssertEqual(marker(installed), "old")
        XCTAssertEqual(marker(rejected), "new")
        XCTAssertThrowsError(try UpdateInstaller.restore(backup, into: installed, setAsideAt: rejected))
        XCTAssertEqual(marker(installed), "old", "a missing backup leaves the installed copy alone")
    }

    func testOnlyOneUpdateAtATime() throws {
        let path = root.appendingPathComponent("update.lock").path
        let first = try UpdateInstaller.UpdateLock.acquire(at: path)
        XCTAssertThrowsError(try UpdateInstaller.UpdateLock.acquire(at: path))
        first.release()
        let again = try UpdateInstaller.UpdateLock.acquire(at: path)
        again.release()
    }
}

/// Real signed bundles and disk images; run Scripts/test-update-install.sh.
final class UpdateInstallerFixtureTests: XCTestCase {
    private var fixtures: URL!
    private var sandbox: URL!
    private let channel = UpdateFeed.Channel(repo: "Elliot-Becker/TabType", configured: true)

    override func setUpWithError() throws {
        guard let folder = ProcessInfo.processInfo.environment["TABTYPE_UPDATE_FIXTURES"] else {
            throw XCTSkip("Run Scripts/test-update-install.sh for signed app and disk image fixtures")
        }
        fixtures = URL(fileURLWithPath: folder)
        sandbox = fixtures.appendingPathComponent("run-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: sandbox, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let sandbox { try? FileManager.default.removeItem(at: sandbox) }
    }

    /// A fresh copy of a fixture app standing in for the installed TabType.
    private func installedCopy(_ name: String = "installed") throws -> URL {
        let folder = sandbox.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let app = folder.appendingPathComponent("TabType.app")
        try UpdateInstaller.run("/usr/bin/ditto", [fixtures.appendingPathComponent("apps/\(name)/TabType.app").path, app.path])
        return app
    }

    private func request(_ dmgName: String, version: String = "2.3.0", installed: URL) throws -> UpdateInstaller.Request {
        let dmg = fixtures.appendingPathComponent("\(dmgName).dmg")
        let size = try dmg.resourceValues(forKeys: [.fileSizeKey]).fileSize!
        let release = UpdateFeed.Release(version: version, tag: "v\(version)",
                                         page: URL(string: "https://github.com/Elliot-Becker/TabType/releases")!,
                                         dmg: dmg, size: Int64(size), sha256: try UpdateInstaller.sha256(of: dmg))
        return .init(release: release, channel: channel, installed: installed, allowFileTransport: true)
    }

    private func appVersion(of app: URL) -> String? { UpdateFeed.facts(of: app)?.version }

    private func siblings(of app: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: app.deletingLastPathComponent().path).sorted()
    }

    func testOlderSignedCopyUpdatesItselfToTheNewerOne() async throws {
        let installed = try installedCopy()
        let result = try await UpdateInstaller.install(try request("genuine", installed: installed)) { _ in }
        XCTAssertEqual(result.standardizedFileURL.path, installed.standardizedFileURL.path)
        XCTAssertEqual(appVersion(of: installed), "2.3.0")
        XCTAssertNoThrow(try UpdateInstaller.run("/usr/bin/codesign", ["--verify", "--strict", installed.path]))
        XCTAssertEqual(try siblings(of: installed), ["TabType.app"], "no backup or staging left behind")
    }

    private func assertRefused(_ dmg: String, version: String = "2.3.0", installed name: String = "installed",
                               because reason: String,
                               file: StaticString = #filePath, line: UInt = #line) async throws {
        let installed = try installedCopy(name)
        let before = try UpdateSignatureVerifier.identity(at: installed)
        do {
            _ = try await UpdateInstaller.install(try request(dmg, version: version, installed: installed)) { _ in }
            XCTFail("\(dmg) was installed", file: file, line: line)
        } catch {
            XCTAssertFalse(error is UpdateInstaller.NeedsManualInstall, "\(dmg): \(error)", file: file, line: line)
            XCTAssertTrue("\(error)".contains(reason), "\(dmg): \(error)", file: file, line: line)
        }
        XCTAssertEqual(appVersion(of: installed), "2.2.0", file: file, line: line)
        XCTAssertEqual(try UpdateSignatureVerifier.identity(at: installed), before, file: file, line: line)
        XCTAssertEqual(try siblings(of: installed), ["TabType.app"], file: file, line: line)
    }

    func testDifferentCertificateIsRefused() async throws { try await assertRefused("other-signer", because: "signature verification failed") }

    func testReplayedOlderSignedBuildIsRefused() async throws {
        try await assertRefused("older", version: "2.3.0", because: "doesn't match the release") // release claims 2.3.0, app inside is 2.1.0
        try await assertRefused("older", version: "2.1.0", because: "isn't newer") // honest about being older
    }

    func testBuildForAnotherFeedIsRefused() async throws {
        try await assertRefused("other-feed", because: "different release feed")
        try await assertRefused("upstream-feed", because: "different release feed")
    }

    func testTestCopyWithAnotherBundleIDIsNeverReplaced() async throws {
        try await assertRefused("genuine", installed: "redesign", because: "can't install updates")
    }

    func testTamperedDownloadIsRefusedByChecksum() async throws {
        let installed = try installedCopy()
        var req = try request("genuine", installed: installed)
        req.release.sha256 = String(repeating: "0", count: 64)
        do {
            _ = try await UpdateInstaller.install(req) { _ in }
            XCTFail("installed despite checksum mismatch")
        } catch {
            XCTAssertTrue("\(error)".contains("Checksum"), "\(error)")
        }
        XCTAssertEqual(appVersion(of: installed), "2.2.0")
    }

    func testSizeMismatchIsRefusedBeforeHashing() async throws {
        let installed = try installedCopy()
        var req = try request("genuine", installed: installed)
        req.release.size -= 1
        do {
            _ = try await UpdateInstaller.install(req) { _ in }
            XCTFail("installed despite size mismatch")
        } catch {
            XCTAssertTrue("\(error)".contains("size"), "\(error)")
        }
    }

    func testFileTransportNeedsTheTestOptIn() async throws {
        let installed = try installedCopy()
        var req = try request("genuine", installed: installed)
        req.allowFileTransport = false
        do {
            _ = try await UpdateInstaller.install(req) { _ in }
            XCTFail("file transport used without opt-in")
        } catch {
            XCTAssertTrue("\(error)".contains("Unsupported download location"), "\(error)")
        }
    }
}

/// The quit after an update must leave the main queue free for the app
/// delegate's main-actor shutdown task, or NSApp.terminate waits forever.
@MainActor
final class UpdateRelaunchTests: XCTestCase {
    /// Stands in for NSApp.terminate with .terminateLater: spin a nested run
    /// loop until a main-actor task has run.
    private static func nestedLoopLetsMainActorWorkRun() -> Bool {
        var done = false
        Task { @MainActor in done = true }
        let deadline = Date().addingTimeInterval(1)
        while !done, Date() < deadline { _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.05)) }
        return done
    }

    func testQuittingFromAMainActorTaskStarvesTheShutdownTask() async {
        let finished = expectation(description: "nested loop returned")
        var ran = true
        Task { @MainActor in
            ran = Self.nestedLoopLetsMainActorWorkRun()
            finished.fulfill()
        }
        await fulfillment(of: [finished], timeout: 5)
        XCTAssertFalse(ran, "If this starts passing, the hazard Updater.outsideMainQueue avoids is gone")
    }

    func testOutsideMainQueueLetsTheShutdownTaskRun() async {
        let finished = expectation(description: "nested loop returned")
        var ran = false
        Task { @MainActor in
            Updater.outsideMainQueue {
                ran = Self.nestedLoopLetsMainActorWorkRun()
                finished.fulfill()
            }
        }
        await fulfillment(of: [finished], timeout: 5)
        XCTAssertTrue(ran)
    }
}
