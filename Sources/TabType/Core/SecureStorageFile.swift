import Foundation
import Darwin

/// Bounded, regular-file reads that never follow a final-component symlink.
enum SecureStorageFile {
    static func read(_ url: URL, maximumBytes: Int) throws -> Data {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else { throw WritingStorageError.unreadableHistory }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var metadata = stat()
        guard fstat(fd, &metadata) == 0, metadata.st_mode & S_IFMT == S_IFREG,
              metadata.st_size >= 0, metadata.st_size <= maximumBytes else {
            throw WritingStorageError.unreadableHistory
        }
        let data = try handle.read(upToCount: maximumBytes + 1) ?? Data()
        guard data.count <= maximumBytes, data.count == metadata.st_size else { throw WritingStorageError.unreadableHistory }
        return data
    }
}
