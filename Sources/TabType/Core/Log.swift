import Foundation
import Darwin

/// Lightweight file logger for diagnosing behavior in specific apps without a
/// debugger. Writes static events and bounded numeric metrics only. Detailed entries are
/// gated by `verbose` so normal runs stay quiet. The file is capped: past
/// `maxBytes` its newest `keptBytes` move to events-v2.1.log and it starts over,
/// so the event log never piles up. Runtime strings are rejected by the API.
final class Log: @unchecked Sendable {
    static let shared = Log()

    var verbose = false

    private let url: URL
    private let previousURL: URL
    private let directory: URL
    private let queue = DispatchQueue(label: "app.tabtype.log")
    private let formatter: DateFormatter
    private var writesSinceCheck = 0

    static let maxBytes: UInt64 = 5 * 1024 * 1024
    static let keptBytes = 1024 * 1024

    init(directory supplied: URL? = nil) {
        let dir = supplied ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/TabType", isDirectory: true)
        directory = dir
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // A new filename keeps old, potentially content-bearing logs out of a
        // routine diagnostic export. Owner-triggered Delete Logs removes both.
        url = dir.appendingPathComponent("events-v2.log")
        previousURL = dir.appendingPathComponent("events-v2.1.log")
        formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        queue.async { [self] in rotateIfNeeded() }
    }

    static var fileURL: URL { shared.url }

    /// Always-logged line (lifecycle, errors).
    func info(_ event: StaticString, count: Int? = nil, milliseconds: Int? = nil) {
        write(event, count: count, milliseconds: milliseconds)
    }

    /// Only logged when verbose logging is enabled.
    func debug(_ event: StaticString, count: Int? = nil, milliseconds: Int? = nil) {
        guard verbose else { return }
        write(event, count: count, milliseconds: milliseconds)
    }

    func flush() { queue.sync {} }

    /// Include captures created by older versions; new versions never save them.
    func clear() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async { [directory] in
                do {
                    try Self.clearFiles(in: directory)
                    continuation.resume()
                } catch { continuation.resume(throwing: error) }
            }
        }
    }

    static func clearFiles(in directory: URL) throws {
        for name in ["tabtype.log", "tabtype.1.log", "events-v2.log", "events-v2.1.log", "fit"] {
            do { try FileManager.default.removeItem(at: directory.appendingPathComponent(name)) }
            catch let error as CocoaError where error.code == .fileNoSuchFile { continue }
        }
    }

    private func write(_ event: StaticString, count: Int?, milliseconds: Int?) {
        queue.async { [self] in
            var line = "[\(formatter.string(from: Date()))] \(event)"
            if let count { line += " count=\(min(max(count, 0), 1_000_000))" }
            if let milliseconds { line += " milliseconds=\(min(max(milliseconds, 0), 60_000))" }
            line += "\n"
            writesSinceCheck += 1
            if writesSinceCheck >= 500 { writesSinceCheck = 0; rotateIfNeeded() }
            guard let data = line.data(using: .utf8) else { return }
            let fd = open(url.path, O_WRONLY | O_CREAT | O_APPEND | O_NOFOLLOW, 0o600)
            guard fd >= 0 else { return }
            defer { close(fd) }
            _ = fchmod(fd, 0o600)
            data.withUnsafeBytes { bytes in
                guard let base = bytes.baseAddress else { return }
                var offset = 0
                while offset < bytes.count {
                    let wrote = Darwin.write(fd, base.advanced(by: offset), bytes.count - offset)
                    if wrote < 0, errno == EINTR { continue }
                    guard wrote > 0 else { break }
                    offset += wrote
                }
            }
        }
    }

    /// On the log queue.
    private func rotateIfNeeded() {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              attrs[.type] as? FileAttributeType == .typeRegular,
              let size = attrs[.size] as? UInt64,
              size > Self.maxBytes else { return }
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else { return }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        try? handle.seek(toOffset: size - UInt64(Self.keptBytes))
        var tail = handle.readDataToEndOfFile()
        // Start at a whole line.
        if let newline = tail.firstIndex(of: 0x0A) { tail = tail.suffix(from: tail.index(after: newline)) }
        try? tail.write(to: previousURL, options: .atomic)
        try? Data().write(to: url, options: .atomic)
    }
}
