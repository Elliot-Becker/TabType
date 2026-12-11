import AppKit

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
        case idle, checking, upToDate
        case available(Release)
        case installing(String)
        case failed(String)
    }

    @Published private(set) var state: State = .idle
    private let defaults = UserDefaults.standard
    private static let autoKey = "checkForUpdates"
    private static let lastCheckKey = "lastUpdateCheck"

    var automatic: Bool {
        get { !isLocalFork && (defaults.object(forKey: Self.autoKey) as? Bool ?? true) }
        set { defaults.set(newValue, forKey: Self.autoKey); objectWillChange.send() }
    }

    var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    private init() {}

    /// Where this copy gets updates from, or nil when it must not update itself.
    var channel: UpdateFeed.Channel? {
        UpdateFeed.channel(bundleID: Bundle.main.bundleIdentifier,
                           forkBuild: Bundle.main.object(forInfoDictionaryKey: "TabTypeForkBuild") as? String,
                           updateRepo: Bundle.main.object(forInfoDictionaryKey: "TabTypeUpdateRepo") as? String)
    }

    var isLocalFork: Bool { channel == nil }

    nonisolated static func permitsReleaseUpdates(forkBuild: String?, updateRepo: String? = nil,
                                                  bundleID: String? = UpdateFeed.productionBundleID) -> Bool {
        UpdateFeed.channel(bundleID: bundleID, forkBuild: forkBuild, updateRepo: updateRepo) != nil
    }

    /// At launch and daily, when automatic checks are on.
    func checkIfDue() {
        guard automatic else { return }
        let last = defaults.object(forKey: Self.lastCheckKey) as? Date ?? .distantPast
        guard Date().timeIntervalSince(last) > 20 * 3600 else { return }
        Task { await check() }
    }

    func check() async {
        guard let channel else {
            state = .failed("This fork uses verified local builds. Upstream updates cannot replace it.")
            return
        }
        if case .installing = state { return }
        state = .checking
        defaults.set(Date(), forKey: Self.lastCheckKey)
        do {
            var request = URLRequest(url: UpdateFeed.releasesAPI(for: channel), timeoutInterval: 30)
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw UpdateInstaller.Failure("HTTP") }
            let list = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] ?? []
            switch UpdateFeed.select(from: list, channel: channel, currentVersion: currentVersion) {
            case .available(let release): state = .available(release)
            case .upToDate: state = .upToDate
            case .noRelease: state = .failed("No release found")
            }
            Log.shared.info("updater.updates_latest")
        } catch {
            state = .failed("Couldn't check for updates")
            Log.shared.info("updater.updates_check_failed")
        }
    }

    /// "1.10.0" > "1.9.2"; pre-release suffixes are ignored.
    nonisolated static func isNewer(_ a: String, than b: String) -> Bool { UpdateFeed.isNewer(a, than: b) }

    /// The release notes' "**SHA-256** `…`" line.
    nonisolated static func sha256(inNotes notes: String) -> String? { UpdateFeed.sha256(inNotes: notes) }

    func install(_ release: Release) {
        guard let channel else { state = .failed("Install a verified fork build to keep its privacy protections."); return }
        if case .installing = state { return }
        state = .installing("Downloading \(release.version)…")
        let request = UpdateInstaller.Request(release: release, channel: channel, installed: Bundle.main.bundleURL)
        Task {
            do {
                let installed = try await UpdateInstaller.install(request) { step in self.state = .installing(step) }
                Log.shared.info("updater.updates_installed")
                guard Self.relaunch(installed) else {
                    state = .failed("TabType \(release.version) is installed. Quit and reopen TabType to finish.")
                    return
                }
                state = .installing("Restarting…")
                Self.outsideMainQueue { NSApp.terminate(nil) }
            } catch let manual as UpdateInstaller.NeedsManualInstall {
                state = .failed(NSWorkspace.shared.open(manual.dmg)
                                ? manual.description
                                : "Couldn't replace the app. The verified update is at \(manual.dmg.path)")
                Log.shared.info("updater.updates_install_failed")
            } catch {
                state = .failed("\(error)")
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
