import AppKit
import Combine
import CryptoKit

/// Checks only fetch release metadata. The user starts the download in About.
@MainActor
final class Updater: ObservableObject {
    static let shared = Updater()
    typealias Release = UpdateRelease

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
    private let fetch: @MainActor () async throws -> Data

    var automatic: Bool {
        get { history.automatic }
        set {
            guard newValue != automatic else { return }
            objectWillChange.send()
            history.automatic = newValue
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

    init(defaults: UserDefaults = .standard,
         currentVersion: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0",
         fetch: @escaping @MainActor () async throws -> Data = Updater.fetchReleases) {
        history = UpdateHistory(defaults: defaults, currentVersion: currentVersion)
        self.fetch = fetch
        if let release = history.available { state = .available(release) }
    }

    private static func fetchReleases() async throws -> Data {
        var request = URLRequest(url: Release.feed, cachePolicy: .reloadIgnoringLocalCacheData)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw URLError(.badServerResponse)
        }
        return data
    }

    /// At launch and daily, when automatic checks are on.
    @discardableResult
    func checkIfDue() -> Task<Void, Never>? {
        guard automaticCheck == nil, !state.isBusy, history.isDue() else { return nil }
        automaticCheck = Task {
            await check()
            // Opting out clears the handle and may already have started a new check.
            if !Task.isCancelled { automaticCheck = nil }
        }
        return automaticCheck
    }

    func check() async {
        guard !state.isBusy, !Task.isCancelled else { return }
        let last = state.availableRelease
        state = .checking(last)
        do {
            let data = try await fetch()
            guard !Task.isCancelled else { return }
            let release = try Release.latest(in: data)
            if let release, Self.isNewer(release.version, than: currentVersion) {
                history.record(release)
                state = .available(release)
            } else {
                history.record(nil)
                state = .upToDate
            }
        } catch {
            guard !Task.isCancelled else { return }
            state = .failed("Couldn’t check for updates. Try again later.", last)
            Log.shared.info("updates: check failed: \(error)")
        }
    }

    nonisolated static func isNewer(_ a: String, than b: String) -> Bool {
        Release.isNewer(a, than: b)
    }

    nonisolated static func sha256(inNotes notes: String) -> String? {
        Release.sha256(inNotes: notes)
    }

    func install(_ release: Release) {
        guard !state.isBusy, state.availableRelease == release else { return }
        state = .installing("Downloading \(release.version)…")
        Task {
            do {
                let (tmp, _) = try await URLSession.shared.download(from: release.dmg)
                let dmg = FileManager.default.temporaryDirectory.appendingPathComponent("TabType-\(UUID().uuidString).dmg")
                try FileManager.default.moveItem(at: tmp, to: dmg)

                state = .installing("Verifying…")
                let digest = try await Task.detached {
                    SHA256.hash(data: try Data(contentsOf: dmg)).map { String(format: "%02x", $0) }.joined()
                }.value
                guard digest == release.sha256 else { throw UpdateError("Checksum mismatch — download discarded") }

                let mount = FileManager.default.temporaryDirectory.appendingPathComponent("TabType-update-\(UUID().uuidString)")
                try await Self.background { try Self.run("/usr/bin/hdiutil", ["attach", dmg.path, "-nobrowse", "-readonly", "-mountpoint", mount.path]) }
                defer { try? Self.run("/usr/bin/hdiutil", ["detach", mount.path, "-force"]) }
                let newApp = mount.appendingPathComponent("TabType.app")
                let bundlePath = Bundle.main.bundlePath
                try await Self.background {
                    try UpdateSignatureVerifier.verifyUpdate(at: newApp, replacing: URL(fileURLWithPath: bundlePath))
                }

                state = .installing("Installing…")
                let current = URL(fileURLWithPath: Bundle.main.bundlePath)
                let staged = current.deletingLastPathComponent().appendingPathComponent(".TabType-update.app")
                do {
                    try? FileManager.default.removeItem(at: staged)
                    try await Self.background { try Self.run("/usr/bin/ditto", [newApp.path, staged.path]) }
                    try await Self.background {
                        try UpdateSignatureVerifier.verifyUpdate(at: staged, replacing: current)
                    }
                    _ = try FileManager.default.replaceItemAt(current, withItemAt: staged)
                } catch {
                    // Can't write next to the app (e.g. admin-owned folder): hand the
                    // verified DMG to the user.
                    NSWorkspace.shared.open(dmg)
                    throw UpdateError("Couldn't replace the app — drag the new TabType from the opened disk image")
                }
                Log.shared.info("updates: installed \(release.version), relaunching")
                let path = current.path
                try Self.run("/bin/sh", ["-c", "(sleep 1; /usr/bin/open \"$1\") >/dev/null 2>&1 &", "TabType", path])
                NSApp.terminate(nil)
            } catch {
                state = .failed("\(error)", release)
                Log.shared.info("updates: install failed: \(error)")
            }
        }
    }

    // MARK: Helpers

    struct UpdateError: Error, CustomStringConvertible {
        let description: String
        init(_ d: String) { description = d }
    }

    /// Run blocking work (disk images, codesign, copying) off the main thread.
    @discardableResult
    nonisolated private static func background<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await Task.detached(priority: .userInitiated) { try work() }.value
    }

    @discardableResult
    nonisolated private static func run(_ tool: String, _ args: [String]) throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        let out = Pipe()
        p.standardOutput = out
        p.standardError = out
        try p.run()
        p.waitUntilExit()
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        guard p.terminationStatus == 0 else { throw UpdateError("\(URL(fileURLWithPath: tool).lastPathComponent) failed: \(text)") }
        return text
    }

}
