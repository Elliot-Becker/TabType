import Foundation
import CryptoKit

/// Downloads, verifies and swaps in an update. It never relaunches or quits
/// anything, so the whole path can run against throwaway copies in tests.
enum UpdateInstaller {
    struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }

    /// The app's folder can't be written. The verified disk image is kept for
    /// the user to install by hand.
    struct NeedsManualInstall: Error, CustomStringConvertible {
        let dmg: URL
        var description: String { "Couldn't replace the app — drag the new TabType from the opened disk image" }
    }

    struct Request: Sendable {
        var release: UpdateFeed.Release
        var channel: UpdateFeed.Channel
        var installed: URL
        /// Test fixtures only: lets a file:// DMG stand in for GitHub. Compiled
        /// out of Release builds.
        var allowFileTransport = false
    }

    /// Returns the URL of the newly installed app.
    static func install(_ request: Request,
                        progress: @escaping @MainActor @Sendable (String) -> Void) async throws -> URL {
        let fm = FileManager.default
        let release = request.release
        let installed = request.installed.standardizedFileURL
        // One update at a time across every TabType process of this user.
        let lock = try UpdateLock.acquire()
        defer { lock.release() }

        guard !isSymlink(installed) else { throw Failure("The installed app is a symbolic link") }
        // Read the installed copy once; every later check compares against this.
        let identity = try UpdateSignatureVerifier.identity(at: installed)
        guard let installedFacts = UpdateFeed.facts(of: installed), let installedVersion = installedFacts.version,
              UpdateFeed.channel(for: installedFacts) == request.channel else {
            throw Failure("This copy of TabType can't install updates")
        }
        guard release.dmg.isFileURL || UpdateFeed.isAllowedAssetURL(release.dmg, repo: request.channel.repo,
                                                                     tag: release.tag, version: release.version) else {
            throw Failure("Unsupported download location")
        }

        let work = fm.temporaryDirectory.appendingPathComponent("TabType-update-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        var keepWork = false
        defer { if !keepWork { try? fm.removeItem(at: work) } }

        await progress("Downloading \(release.version)…")
        let dmg = work.appendingPathComponent(UpdateFeed.assetName(for: release.version))
        try await download(release.dmg, to: dmg, expectedBytes: release.size, allowFile: request.allowFileTransport)

        await progress("Verifying…")
        guard try sha256(of: dmg) == release.sha256 else { throw Failure("Checksum mismatch — download discarded") }

        let mount = work.appendingPathComponent("mount", isDirectory: true)
        try run("/usr/bin/hdiutil", ["attach", dmg.path, "-nobrowse", "-readonly", "-noautoopen", "-mountpoint", mount.path])
        var mounted = true
        // Runs before the work folder's cleanup: never delete under a live mount.
        defer { if mounted, (try? detach(mount)) == nil { keepWork = true } }

        let candidate = mount.appendingPathComponent("TabType.app")
        guard !isSymlink(candidate) else { throw Failure("The disk image's app is a symbolic link") }
        try verify(candidate, identity: identity, release: release, installedVersion: installedVersion, channel: request.channel)

        await progress("Installing…")
        // A private, uniquely named staging folder on the app's own volume.
        let staging: URL
        do {
            staging = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: installed, create: true)
        } catch {
            keepWork = true
            throw NeedsManualInstall(dmg: dmg)
        }
        defer { try? fm.removeItem(at: staging) }
        let staged = staging.appendingPathComponent(installed.lastPathComponent)
        do {
            try run("/usr/bin/ditto", [candidate.path, staged.path])
        } catch {
            keepWork = true
            throw NeedsManualInstall(dmg: dmg)
        }
        try detach(mount)
        mounted = false
        try verify(staged, identity: identity, release: release, installedVersion: installedVersion, channel: request.channel)

        // Last point to stop. Past here the swap completes or is undone.
        try Task.checkCancellation()
        guard !isSymlink(installed), (try? UpdateSignatureVerifier.identity(at: installed)) == identity,
              UpdateFeed.facts(of: installed) == installedFacts else {
            throw Failure("TabType changed while the update was being prepared")
        }

        let backup = installed.deletingLastPathComponent()
            .appendingPathComponent(".TabType-previous-\(UUID().uuidString).app")
        do {
            try swap(staged, into: installed, backup: backup)
        } catch let failure as SwapFailure where failure.restored {
            keepWork = true
            throw NeedsManualInstall(dmg: dmg)
        }
        do {
            try verify(installed, identity: identity, release: release, installedVersion: installedVersion, channel: request.channel)
        } catch {
            do {
                try restore(backup, into: installed, setAsideAt: staging.appendingPathComponent("rejected.app"))
                guard (try? UpdateSignatureVerifier.identity(at: installed)) == identity,
                      UpdateFeed.facts(of: installed) == installedFacts else { throw Failure("restored copy didn't verify") }
            } catch {
                throw Failure("The update failed verification and the previous version couldn't be put back. It is at \(backup.path)")
            }
            throw Failure("The installed update failed verification, so the previous version was put back (\(error))")
        }
        try? fm.removeItem(at: backup)
        return installed
    }

    struct SwapFailure: Error, CustomStringConvertible {
        /// The original app is back in place (or never moved).
        let restored: Bool
        let backup: URL
        var description: String {
            restored ? "Couldn't replace the app" : "Couldn't replace the app. The previous version is at \(backup.path)"
        }
    }

    /// Two renames on one volume: installed → backup, staged → installed.
    /// If the second fails the first is undone.
    static func swap(_ staged: URL, into installed: URL, backup: URL) throws {
        let fm = FileManager.default
        do {
            try fm.moveItem(at: installed, to: backup)
        } catch {
            throw SwapFailure(restored: fm.fileExists(atPath: installed.path), backup: backup)
        }
        do {
            try fm.moveItem(at: staged, to: installed)
        } catch {
            if !fm.fileExists(atPath: installed.path), (try? fm.moveItem(at: backup, to: installed)) != nil {
                throw SwapFailure(restored: true, backup: backup)
            }
            throw SwapFailure(restored: false, backup: backup)
        }
    }

    /// Put the backup back, moving whatever is installed aside first.
    static func restore(_ backup: URL, into installed: URL, setAsideAt rejected: URL) throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath: backup.path) else { throw Failure("No backup to restore") }
        if fm.fileExists(atPath: installed.path) || isSymlink(installed) { try fm.moveItem(at: installed, to: rejected) }
        try fm.moveItem(at: backup, to: installed)
    }

    /// Detach, forcing only if a plain detach fails. Throws while still mounted.
    static func detach(_ mount: URL) throws {
        if (try? run("/usr/bin/hdiutil", ["detach", mount.path])) != nil { return }
        try run("/usr/bin/hdiutil", ["detach", mount.path, "-force"])
    }

    /// An exclusive flock on a per-user file, released on close (or process exit).
    struct UpdateLock {
        let descriptor: Int32
        static func acquire(at path: String = FileManager.default.temporaryDirectory
                                .appendingPathComponent("app.tabtype.TabType.update.lock").path) throws -> UpdateLock {
            let fd = open(path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
            guard fd >= 0 else { throw Failure("Couldn't start the update") }
            guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
                close(fd)
                throw Failure("Another update is already in progress")
            }
            return UpdateLock(descriptor: fd)
        }
        func release() { close(descriptor) }
    }

    static func verify(_ app: URL, identity: UpdateSignatureVerifier.Identity, release: UpdateFeed.Release,
                       installedVersion: String, channel: UpdateFeed.Channel) throws {
        try UpdateSignatureVerifier.verifyUpdate(at: app, matching: identity)
        guard let facts = UpdateFeed.facts(of: app) else { throw Failure("Couldn't read the update's version") }
        try UpdateFeed.checkCandidate(facts, release: release, installedVersion: installedVersion, channel: channel)
    }

    // MARK: Download

    static func download(_ url: URL, to destination: URL, expectedBytes: Int64, allowFile: Bool) async throws {
        guard expectedBytes > 0, expectedBytes <= UpdateFeed.maxDownloadBytes else {
            throw Failure("The release's download size is out of range")
        }
        if url.isFileURL {
            #if DEBUG
            guard allowFile else { throw Failure("Unsupported download location") }
            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? -1
            guard Int64(size) == expectedBytes else { throw Failure("The download's size doesn't match the release") }
            try FileManager.default.copyItem(at: url, to: destination)
            return
            #else
            throw Failure("Unsupported download location")
            #endif
        }
        guard UpdateFeed.isAllowedRedirect(url) else { throw Failure("Unsupported download location") }
        try Task.checkCancellation()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 15 * 60
        let delegate = CappedDownload(destination: destination, expectedBytes: expectedBytes)
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        try await delegate.run(url, in: session)
    }

    /// Follows only GitHub asset redirects, stops as soon as more bytes arrive
    /// than the release declared, and accepts only a 200 response of that size.
    private final class CappedDownload: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
        private let destination: URL
        private let expectedBytes: Int64
        private let lock = NSLock()
        private var failure: Error?
        private var continuation: CheckedContinuation<Void, Error>?

        init(destination: URL, expectedBytes: Int64) {
            self.destination = destination
            self.expectedBytes = expectedBytes
        }

        private var task: URLSessionDownloadTask?

        func run(_ url: URL, in session: URLSession) async throws {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    let task = session.downloadTask(with: url)
                    lock.withLock {
                        self.continuation = continuation
                        self.task = task
                    }
                    task.resume()
                }
            } onCancel: {
                record(CancellationError())
                lock.withLock { task }?.cancel()
            }
        }

        private func record(_ error: Error) {
            lock.withLock { if failure == nil { failure = error } }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            if let url = request.url, UpdateFeed.isAllowedRedirect(url) {
                completionHandler(request)
            } else {
                record(Failure("The download was redirected somewhere unexpected"))
                completionHandler(nil)
                task.cancel()
            }
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                        totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
            let declared = totalBytesExpectedToWrite != NSURLSessionTransferSizeUnknown ? totalBytesExpectedToWrite : 0
            if totalBytesWritten > expectedBytes || declared > expectedBytes {
                record(Failure("The download is larger than the release says"))
                downloadTask.cancel()
            }
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
            guard (downloadTask.response as? HTTPURLResponse)?.statusCode == 200 else {
                record(Failure("The download failed"))
                return
            }
            do {
                let size = try location.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? -1
                guard Int64(size) == expectedBytes else { throw Failure("The download's size doesn't match the release") }
                try FileManager.default.moveItem(at: location, to: destination)
            } catch {
                record(error)
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            let (continuation, outcome): (CheckedContinuation<Void, Error>?, Error?) = lock.withLock {
                defer { self.continuation = nil }
                return (self.continuation, failure ?? error)
            }
            if let outcome { continuation?.resume(throwing: outcome) } else { continuation?.resume() }
        }
    }

    // MARK: Helpers

    static func sha256(of file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func isSymlink(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true
    }

    @discardableResult
    static func run(_ tool: String, _ args: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = args
        let out = Pipe()
        process.standardOutput = out
        process.standardError = out
        try process.run()
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw Failure("\(URL(fileURLWithPath: tool).lastPathComponent) failed: \(text)")
        }
        return text
    }
}
