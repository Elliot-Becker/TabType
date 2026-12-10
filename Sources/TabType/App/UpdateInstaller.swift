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
        guard !isSymlink(installed) else { throw Failure("The installed app is a symbolic link") }
        // Read the installed identity once; every later check compares against it.
        let identity = try UpdateSignatureVerifier.identity(at: installed)
        guard let installedFacts = UpdateFeed.facts(of: installed), let installedVersion = installedFacts.version,
              UpdateFeed.channel(for: installedFacts) == request.channel else {
            throw Failure("This copy of TabType can't install updates")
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
        // Detach before returning, so a manual-install handoff never races this mount.
        defer { if mounted { _ = try? run("/usr/bin/hdiutil", ["detach", mount.path, "-force"]) } }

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
        if (try? run("/usr/bin/hdiutil", ["detach", mount.path])) != nil { mounted = false }
        try verify(staged, identity: identity, release: release, installedVersion: installedVersion, channel: request.channel)

        // The installed copy must still be the one checked at the start.
        guard !isSymlink(installed), (try? UpdateSignatureVerifier.identity(at: installed)) == identity else {
            throw Failure("TabType changed while the update was being prepared")
        }

        let backupName = ".TabType-previous-\(UUID().uuidString).app"
        let backup = installed.deletingLastPathComponent().appendingPathComponent(backupName)
        let result: URL
        do {
            result = try fm.replaceItemAt(installed, withItemAt: staged, backupItemName: backupName,
                                          options: [.withoutDeletingBackupItem]) ?? installed
        } catch {
            keepWork = true
            throw NeedsManualInstall(dmg: dmg)
        }
        do {
            try verify(result, identity: identity, release: release, installedVersion: installedVersion, channel: request.channel)
        } catch {
            if fm.fileExists(atPath: backup.path) {
                _ = try? fm.replaceItemAt(result, withItemAt: backup)
            }
            throw Failure("The installed update failed verification, so the previous version was put back (\(error))")
        }
        try? fm.removeItem(at: backup)
        return result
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

        func run(_ url: URL, in session: URLSession) async throws {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                lock.withLock { self.continuation = continuation }
                session.downloadTask(with: url).resume()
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
