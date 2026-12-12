import AppKit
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

    // MARK: Menu notifications and automatic checks

    private func feed(_ entries: [[String: Any]]) throws -> Data {
        try JSONSerialization.data(withJSONObject: entries)
    }

    func testBadgeRequiresAReleaseOnTheSignedFeed() throws {
        let missingHash = release("v3.0", notes: "No published checksum")
        let data = [
            release("v4.0", draft: true), release("v3.3", prerelease: true),
            release("v3.2", assets: []), release("v3.1", repo: "someone/TabType"),
            missingHash, release("v2.9"), release("v2.10"), release("v2.4")
        ]
        guard case .available(let release) = UpdateFeed.select(from: data, channel: forkChannel, currentVersion: "2.2.2") else {
            return XCTFail("Expected the newest published build on this feed")
        }
        XCTAssertEqual(release.menuTitle, "Update Available · 2.10…")
        XCTAssertEqual(release.sha256, checksum)
    }

    @MainActor
    func testDisabledChannelNeverReadsTheCacheOrChecksForAnUpdate() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let candidate = try XCTUnwrap(UpdateFeed.release(from: release("v2.3.0"), repo: fork))
        UpdateHistory(defaults: defaults, currentVersion: "2.2.2", channel: forkChannel).record(candidate)
        let updater = Updater(defaults: defaults, currentVersion: "2.2.2", channel: nil) { _ in
            XCTFail("A disabled build must never contact any feed")
            return Data()
        }
        XCTAssertTrue(updater.isLocalFork)
        updater.automatic = true
        XCTAssertFalse(updater.automatic)
        XCTAssertNil(updater.state.availableRelease)
        XCTAssertNil(updater.checkIfDue())
        await updater.check()
        guard case .failed = updater.state else { return XCTFail("Expected local-build guidance") }
        XCTAssertNil(updater.state.availableRelease)
    }

    func testCacheCannotCrossChannelsOrSkipReleaseChecks() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let history = UpdateHistory(defaults: defaults, currentVersion: "2.2.2", channel: forkChannel)
        var candidate = try XCTUnwrap(UpdateFeed.release(from: release("v2.3.0"), repo: fork))
        history.record(candidate)
        for other in [UpdateFeed.Channel(repo: fork, configured: false), .init(repo: "another/TabType", configured: true)] {
            let changed = UpdateHistory(defaults: defaults, currentVersion: "2.2.2", channel: other)
            XCTAssertNil(changed.available)
            XCTAssertTrue(changed.isDue())
        }
        candidate.size = 0
        history.record(candidate)
        XCTAssertNil(history.available)
        XCTAssertTrue(history.isDue())
    }

    @MainActor
    func testWithdrawnReleaseClearsTheBadge() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var replies = try [feed([release("v2.3.0")]), feed([])]
        let updater = Updater(defaults: defaults, currentVersion: "2.2.2", channel: forkChannel) { _ in replies.removeFirst() }
        await updater.check()
        XCTAssertNotNil(updater.state.availableRelease)
        await updater.check()
        XCTAssertNil(updater.state.availableRelease)
        XCTAssertNil(UpdateHistory(defaults: defaults, currentVersion: "2.2.2", channel: forkChannel).available)
    }

    func testSuccessfulCheckAndOptOutAcrossLaunches() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let now = Date()
        let release = try XCTUnwrap(UpdateFeed.release(from: release("v2.3.0"), repo: fork))
        let history = UpdateHistory(defaults: defaults, currentVersion: "2.2.2", channel: forkChannel)
        XCTAssertTrue(history.isDue(at: now))
        history.record(release, at: now)
        XCTAssertFalse(history.isDue(at: now.addingTimeInterval(3599)))
        XCTAssertTrue(history.isDue(at: now.addingTimeInterval(3600)))
        XCTAssertEqual(UpdateHistory(defaults: defaults, currentVersion: "2.2.2", channel: forkChannel).available, release)
        let upgraded = UpdateHistory(defaults: defaults, currentVersion: "2.3.0", channel: forkChannel)
        XCTAssertNil(upgraded.available)
        XCTAssertTrue(upgraded.isDue(at: now))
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
        let newer = try feed([release("v2.3.0")])
        let older = try feed([release("v2.0.0")])
        var replies = [newer, Data("invalid".utf8), older]
        let updater = Updater(defaults: defaults, currentVersion: "2.2.2", channel: forkChannel) { _ in replies.removeFirst() }
        await updater.check()
        let release = try XCTUnwrap(updater.state.availableRelease)
        XCTAssertEqual(release.version, "2.3.0")
        XCTAssertEqual(Updater(defaults: defaults, currentVersion: "2.2.2", channel: forkChannel).state, .available(release))
        await updater.check()
        guard case .failed = updater.state else { return XCTFail("Expected an invalid response") }
        XCTAssertEqual(updater.state.availableRelease, release)
        await updater.check()
        XCTAssertEqual(updater.state, .upToDate)
        XCTAssertNil(Updater(defaults: defaults, currentVersion: "2.2.2", channel: forkChannel).state.availableRelease)
    }

    @MainActor
    func testAutomaticCheckPublishesAndRestoresBadgeWithoutAnotherRequest() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let newer = try feed([release("v2.3.0")])
        let expected = UpdateFeed.releasesAPI(for: forkChannel)
        let updater = Updater(defaults: defaults, currentVersion: "2.2.2", channel: forkChannel) { url in
            XCTAssertEqual(url, expected)
            return newer
        }
        let request = try XCTUnwrap(updater.checkIfDue())
        await request.value
        let release = try XCTUnwrap(updater.state.availableRelease)
        XCTAssertEqual(release.menuTitle, "Update Available · 2.3.0…")
        let relaunched = Updater(defaults: defaults, currentVersion: "2.2.2", channel: forkChannel) { _ in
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
        let newer = try feed([release("v2.3.0")])
        weak var controller: Updater?
        let updater = Updater(defaults: defaults, currentVersion: "2.2.2", channel: forkChannel) { _ in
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
        let newer = try feed([release("v2.3.0")])
        let updater = Updater(defaults: defaults, currentVersion: "2.2.2", channel: forkChannel) { _ in newer }
        updater.automatic = false
        XCTAssertNil(updater.checkIfDue())
        XCTAssertEqual(updater.state, .idle)
        await updater.check()
        XCTAssertEqual(updater.state.availableRelease?.version, "2.3.0")
        XCTAssertNil(Updater(defaults: defaults, currentVersion: "2.2.2", channel: forkChannel).state.availableRelease)
    }

    @MainActor
    func testOfflineLaunchRetriesWithoutCheckingOnEveryMenuOpen() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let newer = try feed([release("v2.3.1")])
        var requests = 0
        let updater = Updater(defaults: defaults, currentVersion: "2.3.0", channel: forkChannel) { _ in
            requests += 1
            if requests == 1 { throw URLError(.notConnectedToInternet) }
            return newer
        }
        let first = try XCTUnwrap(updater.checkIfDue())
        await first.value
        guard case .failed = updater.state else { return XCTFail("Expected an offline launch") }
        let now = Date()
        XCTAssertNil(updater.checkIfDue(at: now))
        XCTAssertNil(updater.checkIfDue(at: now.addingTimeInterval(300)))
        let retry = try XCTUnwrap(updater.checkIfDue(at: now.addingTimeInterval(600)))
        await retry.value
        XCTAssertEqual(requests, 2)
        XCTAssertEqual(updater.state.availableRelease?.version, "2.3.1")
        XCTAssertNil(updater.checkIfDue(at: now.addingTimeInterval(1200)))
    }

    // MARK: Native menu

    @MainActor
    func testLiveMenuCommandAndStatusBadgeFollowTheSameFutureRelease() async throws {
        _ = NSApplication.shared
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let newer = try feed([release("v2.4.0", draft: true), release("v2.3.1")])
        let current = try feed([release("v2.3.0")])
        var replies = [newer, Data("offline".utf8), current]
        let updater = Updater(defaults: defaults, currentVersion: "2.3.0", channel: forkChannel) { _ in
            replies.removeFirst()
        }
        var visits = 0
        let button = NSButton(frame: NSRect(x: 0, y: 0, width: 36, height: 22))
        let controller = UpdateMenuController(updater: updater, button: button) { visits += 1 }
        let command = try XCTUnwrap(controller.item)
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.addItem(NSMenuItem())
        menu.addItem(command)
        menu.addItem(.separator())
        XCTAssertTrue(controller.badge.isHidden)
        XCTAssertEqual(command.title, "Check for Updates…")

        let first = try XCTUnwrap(updater.checkIfDue())
        await first.value
        button.layoutSubtreeIfNeeded()
        XCTAssertFalse(controller.badge.isHidden)
        XCTAssertTrue(button.bounds.contains(controller.badge.frame))
        XCTAssertEqual(button.accessibilityLabel(), "TabType 2.3.1 update available")
        XCTAssertTrue(menu.item(at: 1) === command)
        XCTAssertEqual(command.title, "Update Available · 2.3.1…")
        XCTAssertTrue(command.isEnabled)
        XCTAssertNotNil(command.image)
        menu.performActionForItem(at: 1)
        XCTAssertEqual(visits, 1)
        XCTAssertFalse(updater.state.isBusy, "Reviewing a release must never start an install")

        controller.warning = "Paused"
        await updater.check()
        XCTAssertFalse(controller.badge.isHidden)
        XCTAssertEqual(button.toolTip, "TabType 2.3.1 update available\nPaused")
        XCTAssertEqual(command.title, "Update Available · 2.3.1…")
        await updater.check()
        XCTAssertTrue(controller.badge.isHidden)
        XCTAssertEqual(button.toolTip, "Paused")
        XCTAssertEqual(command.title, "Check for Updates…")
        XCTAssertEqual(menu.numberOfItems, 3)
        XCTAssertTrue(menu.item(at: 1) === command)
    }

    @MainActor
    func testMenuChecksOnDemandWithoutEnablingAutomaticChecks() async throws {
        _ = NSApplication.shared
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let newer = try feed([release("v2.3.1")])
        let updater = Updater(defaults: defaults, currentVersion: "2.3.0", channel: forkChannel) { _ in newer }
        updater.automatic = false
        var visits = 0
        let controller = UpdateMenuController(updater: updater, button: nil) { visits += 1 }
        let menu = NSMenu()
        menu.addItem(try XCTUnwrap(controller.item))
        menu.performActionForItem(at: 0)
        let deadline = ContinuousClock.now + .seconds(2)
        while updater.state.availableRelease == nil && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(visits, 1)
        XCTAssertFalse(updater.automatic)
        XCTAssertEqual(controller.item?.title, "Update Available · 2.3.1…")
        let disabled = Updater(defaults: defaults, currentVersion: "2.3.0", channel: nil)
        XCTAssertNil(UpdateMenuController(updater: disabled, button: nil) {}.item)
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
