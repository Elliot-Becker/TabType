import AppKit
import Combine

/// In-app updates from GitHub Releases (Cotypist auto-updates with Sparkle;
/// TabType has no notarization or appcast signing key, so it does the same job
/// itself): check the release feed, and on request download the DMG, verify it
/// (the SHA-256 published in the release notes, the same signing identity as
/// the running app, and the signed version and feed inside it), swap the app in
/// place and relaunch. When the app can't be replaced in place, the verified
/// DMG is opened instead.
///
/// The feed is the signed Info.plist key TabTypeUpdateRepo ("owner/name") when
/// present; otherwise the original project, and only for unlabelled builds.
/// Only the bundle app.tabtype.TabType ever updates. See UpdateFeed.
@MainActor
final class Updater: ObservableObject {
    static let shared = Updater()

    typealias Release = UpdateFeed.Release

    enum State: Equatable {
        case idle, upToDate
        case checking(Release?)
        case available(Release)
        case installing(String)
        case failed(String, Release?)

        /// A refresh or intermittent connection shouldn't hide a known update.
        var availableRelease: Release? {
            switch self {
            case .checking(let last), .failed(_, let last): return last
            case .available(let release): return release
            case .idle, .upToDate, .installing: return nil
            }
        }

        var isBusy: Bool {
            switch self {
            case .checking, .installing: return true
            default: return false
            }
        }
    }

    @Published private(set) var state: State = .idle
    private let history: UpdateHistory
    private var automaticCheck: Task<Void, Never>?
    private var lastFailure: Date?
    private let fetch: @MainActor (URL) async throws -> Data

    var automatic: Bool {
        get { history.automatic }
        set {
            guard !isLocalFork, newValue != automatic else { return }
            objectWillChange.send()
            history.automatic = newValue
            lastFailure = nil
            if newValue {
                checkIfDue()
            } else {
                // A preference change must never interrupt an explicit install.
                if case .installing = state { return }
                if case .checking = state, automaticCheck == nil { return }
                automaticCheck?.cancel()
                automaticCheck = nil
                state = .idle
            }
        }
    }

    var currentVersion: String { history.currentVersion }

    private convenience init() {
        let bundle = Bundle.main
        let channel = UpdateFeed.channel(bundleID: bundle.bundleIdentifier,
            forkBuild: bundle.object(forInfoDictionaryKey: "TabTypeForkBuild") as? String,
            updateRepo: bundle.object(forInfoDictionaryKey: "TabTypeUpdateRepo") as? String)
        self.init(defaults: .standard,
                  currentVersion: bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0",
                  channel: channel)
    }

    init(defaults: UserDefaults, currentVersion: String, channel: UpdateFeed.Channel?,
         fetch: @escaping @MainActor (URL) async throws -> Data = Updater.fetchReleases) {
        history = UpdateHistory(defaults: defaults, currentVersion: currentVersion, channel: channel)
        self.fetch = fetch
        if let release = history.available { state = .available(release) }
    }

    private static func fetchReleases(from url: URL) async throws -> Data {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return data
    }

    /// Nil for builds whose signed metadata does not allow updates.
    var channel: UpdateFeed.Channel? { history.channel }

    var isLocalFork: Bool { channel == nil }

    nonisolated static func permitsReleaseUpdates(forkBuild: String?, updateRepo: String? = nil,
                                                  bundleID: String? = UpdateFeed.productionBundleID) -> Bool {
        UpdateFeed.channel(bundleID: bundleID, forkBuild: forkBuild, updateRepo: updateRepo) != nil
    }

    /// Automatic requests share a cooldown, even if the menu is opened repeatedly.
    /// Manual checks always bypass it.
    @discardableResult
    func checkIfDue(at now: Date = Date()) -> Task<Void, Never>? {
        guard automaticCheck == nil, !state.isBusy,
              history.isDue(at: now, lastFailure: lastFailure) else { return nil }
        automaticCheck = Task {
            await check()
            // Opting out clears the handle and may already have started a new check.
            if !Task.isCancelled { automaticCheck = nil }
        }
        return automaticCheck
    }

    func check() async {
        guard !state.isBusy, !Task.isCancelled else { return }
        guard let channel else {
            state = .failed("This fork uses verified local builds. Upstream updates cannot replace it.", nil)
            return
        }
        let last = state.availableRelease
        state = .checking(last)
        do {
            let data = try await fetch(UpdateFeed.releasesAPI(for: channel))
            guard !Task.isCancelled else { return }
            guard let list = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
                throw URLError(.cannotParseResponse)
            }
            lastFailure = nil
            switch UpdateFeed.select(from: list, channel: channel, currentVersion: currentVersion) {
            case .available(let release): state = .available(release)
            case .upToDate: state = .upToDate
            case .noRelease:
                lastFailure = Date()
                state = .failed("No release found", nil)
            }
            history.record(state.availableRelease)
            Log.shared.info("updater.updates_latest")
        } catch {
            guard !Task.isCancelled else { return }
            lastFailure = Date()
            state = .failed("Couldn't check for updates", last)
            Log.shared.info("updater.updates_check_failed")
        }
    }

    /// "1.10.0" > "1.9.2"; pre-release suffixes are ignored.
    nonisolated static func isNewer(_ a: String, than b: String) -> Bool { UpdateFeed.isNewer(a, than: b) }

    /// The release notes' "**SHA-256** `…`" line.
    nonisolated static func sha256(inNotes notes: String) -> String? { UpdateFeed.sha256(inNotes: notes) }

    func install(_ release: Release) {
        guard let channel else { state = .failed("Install a verified fork build to keep its privacy protections.", nil); return }
        guard !state.isBusy, state.availableRelease == release else { return }
        state = .installing("Downloading \(release.version)…")
        let request = UpdateInstaller.Request(release: release, channel: channel, installed: Bundle.main.bundleURL)
        Task {
            do {
                let installed = try await UpdateInstaller.install(request) { step in self.state = .installing(step) }
                Log.shared.info("updater.updates_installed")
                guard Self.relaunch(installed) else {
                    state = .failed("TabType \(release.version) is installed. Quit and reopen TabType to finish.", nil)
                    return
                }
                state = .installing("Restarting…")
                Self.outsideMainQueue { NSApp.terminate(nil) }
            } catch let manual as UpdateInstaller.NeedsManualInstall {
                state = .failed(NSWorkspace.shared.open(manual.dmg)
                                ? manual.description
                                : "Couldn't replace the app. The verified update is at \(manual.dmg.path)", release)
                Log.shared.info("updater.updates_install_failed")
            } catch {
                state = .failed("\(error)", release)
                Log.shared.info("updater.updates_install_failed")
            }
        }
    }

    /// Run `body` from the main run loop itself rather than from a main-queue
    /// job. NSApp.terminate waits in a nested run loop for the app delegate's
    /// main-actor shutdown task; called from a task on the main actor it holds
    /// the main queue, that task never runs, and the app hangs while quitting.
    nonisolated static func outsideMainQueue(_ body: @escaping @MainActor () -> Void) {
        let loop = CFRunLoopGetMain()
        CFRunLoopPerformBlock(loop, CFRunLoopMode.defaultMode.rawValue) { MainActor.assumeIsolated(body) }
        CFRunLoopWakeUp(loop)
    }

    /// Open the new copy once this process has actually exited. The helper
    /// gives up after a minute, so a cancelled quit leaves nothing behind.
    /// False when the helper couldn't be started; then don't quit.
    private static func relaunch(_ app: URL) -> Bool {
        let pid = String(ProcessInfo.processInfo.processIdentifier)
        let script = #"(i=0; while /bin/kill -0 "$1" 2>/dev/null; do i=$((i+1)); [ "$i" -gt 300 ] && exit 0; /bin/sleep 0.2; done; /usr/bin/open "$2") >/dev/null 2>&1 &"#
        return (try? UpdateInstaller.run("/bin/sh", ["-c", script, "sh", pid, app.path])) != nil
    }
}
