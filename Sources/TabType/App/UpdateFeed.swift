import Foundation

/// Which GitHub releases a build may update from, and which release in a feed
/// it will accept. Pure functions over plain values, so the policy is testable
/// without the network or Bundle.main.
enum UpdateFeed {
    /// Only this exact bundle may replace itself. Test copies with other
    /// identifiers (e.g. app.tabtype.TabType.redesigntest) never update.
    static let productionBundleID = "app.tabtype.TabType"
    /// Builds without a TabTypeUpdateRepo key keep following the original project.
    static let upstreamRepo = "nilava/TabType"
    static let maxDownloadBytes: Int64 = 300 * 1024 * 1024
    /// github.com answers an asset download with a redirect to one of these.
    static let assetRedirectHosts: Set<String> = [
        "github.com",
        "objects.githubusercontent.com",
        "release-assets.githubusercontent.com",
        "github-releases.githubusercontent.com",
    ]

    struct Channel: Codable, Equatable, Sendable {
        let repo: String
        /// From the signed TabTypeUpdateRepo key rather than the upstream default.
        let configured: Bool
    }

    struct Release: Codable, Equatable, Sendable {
        var version: String
        var tag: String
        var page: URL
        var dmg: URL
        var size: Int64
        var sha256: String

        var menuTitle: String { "Update Available · \(version)…" }

        /// Apply the same constraints to fresh releases and restored badge metadata.
        func isValid(for repo: String) -> Bool {
            UpdateFeed.version(fromTag: tag) == version &&
                page.scheme == "https" && page.host?.lowercased() == "github.com" &&
                UpdateFeed.isAllowedAssetURL(dmg, repo: repo, tag: tag, version: version) &&
                size > 0 && size <= UpdateFeed.maxDownloadBytes &&
                sha256.range(of: #"^[0-9a-f]{64}$"#, options: .regularExpression) != nil
        }
    }

    enum Selection: Equatable {
        case available(Release)
        case upToDate
        case noRelease
    }

    /// The app's signed Info.plist values that decide whether it may update.
    struct BundleFacts: Equatable, Sendable {
        var bundleID: String?
        var version: String?
        var updateRepo: String?
        var forkBuild: String?
    }

    struct CandidateError: Error, CustomStringConvertible {
        let description: String
    }

    // MARK: Channel

    static func channel(bundleID: String?, forkBuild: String?, updateRepo: String?) -> Channel? {
        guard bundleID == productionBundleID else { return nil }
        if let updateRepo {
            return isValidRepo(updateRepo) ? Channel(repo: updateRepo, configured: true) : nil
        }
        return forkBuild == nil ? Channel(repo: upstreamRepo, configured: false) : nil
    }

    static func channel(for facts: BundleFacts) -> Channel? {
        channel(bundleID: facts.bundleID, forkBuild: facts.forkBuild, updateRepo: facts.updateRepo)
    }

    /// "owner/name" with GitHub's own character rules; nothing else reaches a URL.
    static func isValidRepo(_ repo: String) -> Bool {
        let parts = repo.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 2 else { return false }
        return parts[0].range(of: #"^[A-Za-z0-9][A-Za-z0-9-]{0,38}$"#, options: .regularExpression) != nil
            && parts[1].range(of: #"^[A-Za-z0-9._-]{1,100}$"#, options: .regularExpression) != nil
            && parts[1] != "." && parts[1] != ".."
    }

    static func releasesAPI(for channel: Channel) -> URL {
        URL(string: "https://api.github.com/repos/\(channel.repo)/releases?per_page=20")!
    }

    // MARK: Release selection

    /// "v2.3.0" → "2.3.0". Only 2–4 numeric components; anything else is ignored
    /// rather than guessed at.
    static func version(fromTag tag: String) -> String? {
        let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        return version.range(of: #"^[0-9]{1,6}(\.[0-9]{1,6}){1,3}$"#, options: .regularExpression) != nil ? version : nil
    }

    static func assetName(for version: String) -> String { "TabType-\(version).dmg" }

    /// The asset must be this release's own DMG on github.com.
    static func isAllowedAssetURL(_ url: URL, repo: String, tag: String, version: String) -> Bool {
        guard url.scheme == "https", url.host?.lowercased() == "github.com",
              url.port == nil, url.user == nil, url.password == nil,
              url.query == nil, url.fragment == nil else { return false }
        let expected = "/\(repo)/releases/download/\(tag)/\(assetName(for: version))"
        return url.path.lowercased() == expected.lowercased()
    }

    static func isAllowedRedirect(_ url: URL) -> Bool {
        guard url.scheme == "https", url.port == nil, let host = url.host?.lowercased() else { return false }
        return assetRedirectHosts.contains(host)
    }

    /// The newest eligible release in the feed. Drafts never count; a
    /// configured (fork) channel also skips pre-releases. Upstream marks its
    /// releases as pre-release, so the default channel still accepts them.
    static func select(from list: [[String: Any]], channel: Channel, currentVersion: String) -> Selection {
        var best: Release?
        for json in list {
            guard (json["draft"] as? Bool) != true else { continue }
            if channel.configured, (json["prerelease"] as? Bool) == true { continue }
            guard let release = release(from: json, repo: channel.repo) else { continue }
            if best.map({ isNewer(release.version, than: $0.version) }) ?? true { best = release }
        }
        guard let best else { return .noRelease }
        return isNewer(best.version, than: currentVersion) ? .available(best) : .upToDate
    }

    static func release(from json: [String: Any], repo: String) -> Release? {
        guard let tag = json["tag_name"] as? String, let version = version(fromTag: tag),
              let page = (json["html_url"] as? String).flatMap(URL.init(string:)),
              let assets = json["assets"] as? [[String: Any]],
              let sha256 = sha256(inNotes: json["body"] as? String ?? "")
        else { return nil }
        let matching = assets.filter { ($0["name"] as? String) == assetName(for: version) }
        guard matching.count == 1, let asset = matching.first,
              let dmg = (asset["browser_download_url"] as? String).flatMap(URL.init(string:)),
              let size = (asset["size"] as? Int).map(Int64.init)
        else { return nil }
        let release = Release(version: version, tag: tag, page: page, dmg: dmg, size: size, sha256: sha256)
        return release.isValid(for: repo) ? release : nil
    }

    /// "1.10.0" > "1.9.2"; pre-release suffixes are ignored.
    static func isNewer(_ a: String, than b: String) -> Bool {
        func parts(_ v: String) -> [Int] {
            v.split(separator: "-").first.map { $0.split(separator: ".").map { Int($0) ?? 0 } } ?? []
        }
        let x = parts(a), y = parts(b)
        for i in 0..<max(x.count, y.count) {
            let l = i < x.count ? x[i] : 0, r = i < y.count ? y[i] : 0
            if l != r { return l > r }
        }
        return false
    }

    /// The release notes' "**SHA-256** `…`" line. Two different checksums make
    /// the notes ambiguous, so neither is trusted.
    static func sha256(inNotes notes: String) -> String? {
        let pattern = try! NSRegularExpression(pattern: #"SHA-256\**\s*`([0-9a-fA-F]{64})`"#)
        let range = NSRange(notes.startIndex..., in: notes)
        let found = Set(pattern.matches(in: notes, range: range).compactMap { match in
            Range(match.range(at: 1), in: notes).map { notes[$0].lowercased() }
        })
        return found.count == 1 ? found.first : nil
    }

    // MARK: Candidate app

    static func facts(of app: URL) -> BundleFacts? {
        let plist = app.appendingPathComponent("Contents/Info.plist")
        guard let info = NSDictionary(contentsOf: plist) as? [String: Any] else { return nil }
        return BundleFacts(bundleID: info["CFBundleIdentifier"] as? String,
                           version: info["CFBundleShortVersionString"] as? String,
                           updateRepo: info["TabTypeUpdateRepo"] as? String,
                           forkBuild: info["TabTypeForkBuild"] as? String)
    }

    /// Checks on the signed candidate's own Info.plist, after its signature has
    /// been verified: right app, the version the release claims, newer than the
    /// installed copy (no replay of an older signed build), and still on the
    /// same channel.
    static func checkCandidate(_ candidate: BundleFacts, release: Release, installedVersion: String,
                               channel: Channel) throws {
        guard candidate.bundleID == productionBundleID else {
            throw CandidateError(description: "The update is a different app")
        }
        guard candidate.version == release.version else {
            throw CandidateError(description: "The update's version doesn't match the release")
        }
        guard isNewer(release.version, than: installedVersion) else {
            throw CandidateError(description: "The update isn't newer than this copy")
        }
        guard Self.channel(for: candidate) == channel else {
            throw CandidateError(description: "The update would follow a different release feed")
        }
    }
}

typealias UpdateRelease = UpdateFeed.Release

/// Store the last successful check and its result together, so relaunching
/// between checks keeps the menu badge. No update binary is cached.
struct UpdateHistory {
    static let checkInterval: TimeInterval = 60 * 60
    static let retryInterval: TimeInterval = 10 * 60

    let defaults: UserDefaults
    let currentVersion: String
    let channel: UpdateFeed.Channel?

    private struct Check: Codable {
        let channel: UpdateFeed.Channel
        let date: Date
        let available: UpdateRelease?
    }
    private static let key = "updates.lastSuccessfulCheck"
    private static let autoKey = "checkForUpdates"

    var automatic: Bool {
        get { channel != nil && (defaults.object(forKey: Self.autoKey) as? Bool ?? true) }
        nonmutating set {
            guard channel != nil else { return }
            defaults.set(newValue, forKey: Self.autoKey)
            if !newValue { defaults.removeObject(forKey: Self.key) }
        }
    }

    private var last: Check? {
        guard automatic, let channel, let data = defaults.data(forKey: Self.key),
              let check = try? JSONDecoder().decode(Check.self, from: data),
              check.channel == channel, check.available?.isValid(for: channel.repo) != false else { return nil }
        return check
    }

    var available: UpdateRelease? {
        guard let release = last?.available, UpdateFeed.isNewer(release.version, than: currentVersion) else {
            return nil
        }
        return release
    }

    func isDue(at now: Date = Date(), lastFailure: Date? = nil) -> Bool {
        guard automatic else { return false }
        if let lastFailure {
            let elapsed = now.timeIntervalSince(lastFailure)
            return elapsed < 0 || elapsed >= Self.retryInterval
        }
        guard let last else { return true }
        // A check that found the version we just installed belongs to the
        // previous app. Look for any follow-up release on first launch.
        if let release = last.available, !UpdateFeed.isNewer(release.version, than: currentVersion) { return true }
        let elapsed = now.timeIntervalSince(last.date)
        return elapsed < 0 || elapsed >= Self.checkInterval
    }

    func record(_ release: UpdateRelease?, at date: Date = Date()) {
        guard automatic, let channel else { return }
        defaults.set(try? JSONEncoder().encode(Check(channel: channel, date: date, available: release)), forKey: Self.key)
    }
}
