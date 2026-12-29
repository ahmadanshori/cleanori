import CryptoKit
import Darwin
import Foundation

/// Reads files to tell whether their content is the same. It never follows a link and never makes macOS download a
/// file that is only in iCloud.
enum FileContent {
    /// Which file is at a path, and which version of it.
    struct Identity: Sendable, Equatable {
        let device: dev_t
        let inode: ino_t
        let size: Int64
        let modifiedSeconds: Int
        let modifiedNanoseconds: Int

        fileprivate init(_ info: stat) {
            device = info.st_dev
            inode = info.st_ino
            size = Int64(info.st_size)
            modifiedSeconds = info.st_mtimespec.tv_sec
            modifiedNanoseconds = info.st_mtimespec.tv_nsec
        }

        /// Whether both are the same file, in whatever version.
        func isSameFile(as other: Identity) -> Bool { device == other.device && inode == other.inode }
    }

    /// The file at `path` itself; `nil` when that is not a regular file.
    static func identity(atPath path: String) -> Identity? {
        var info = stat()
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        return Identity(info)
    }

    /// The SHA-256 of the file at `path`, or of its first `limit` bytes, and which version of the file that was.
    ///
    /// `nil` when it is not a regular file, cannot be read, is only in iCloud, or changed while it was read.
    /// `whileReading` is called once after the first bytes; tests change the file there. Throws only `CancellationError`.
    static func digest(
        atPath path: String, upTo limit: Int = .max, whileReading: () -> Void = {}
    ) throws -> (hex: String, identity: Identity)? {
        try withoutDownloads {
            // Not blocking: opening a pipe would otherwise wait for someone to write to it.
            let file = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard file >= 0 else { return nil }
            defer { close(file) }
            var info = stat()
            guard fstat(file, &info) == 0, info.st_mode & S_IFMT == S_IFREG, !isDataless(info) else { return nil }
            let identity = Identity(info)
            // What is read here is read once, so it must not push other files out of memory.
            _ = fcntl(file, F_NOCACHE, 1)

            let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: 1 << 20, alignment: 1 << 14)
            defer { buffer.deallocate() }
            var hasher = SHA256()
            var done = 0
            while done < limit {
                try Task.checkCancellation()
                let count = read(file, buffer.baseAddress, min(buffer.count, limit - done))
                if count < 0, errno == EINTR { continue }
                guard count >= 0 else { return nil }
                if count == 0 { break }
                hasher.update(bufferPointer: UnsafeRawBufferPointer(rebasing: buffer[..<count]))
                if done == 0 { whileReading() }
                done += count
            }
            guard fstat(file, &info) == 0, Identity(info) == identity, limit < .max || done == identity.size else { return nil }
            return (hasher.finalize().map { String(format: "%02x", $0) }.joined(), identity)
        }
    }

    /// Whether the content is not on this Mac: reading the file, or listing the folder, would download it.
    static func isDataless(_ info: stat) -> Bool { info.st_flags & UInt32(SF_DATALESS) != 0 }

    /// Runs `body` with macOS told to fail, on this thread, rather than download what is only in iCloud. The checks for
    /// such files come first; this is for one that is evicted right after its check.
    static func withoutDownloads<Result>(_ body: () throws -> Result) rethrows -> Result {
        let type = IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES
        let previous = getiopolicy_np(type, IOPOL_SCOPE_THREAD)
        setiopolicy_np(type, IOPOL_SCOPE_THREAD, IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
        defer { setiopolicy_np(type, IOPOL_SCOPE_THREAD, max(previous, IOPOL_MATERIALIZE_DATALESS_FILES_DEFAULT)) }
        return try body()
    }
}
