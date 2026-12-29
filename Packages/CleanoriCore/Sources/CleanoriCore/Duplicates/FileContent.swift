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
        /// The last change of anything about the file. Unlike the modification date it cannot be put back.
        let changedSeconds: Int
        let changedNanoseconds: Int

        fileprivate init(_ info: stat) {
            device = info.st_dev
            inode = info.st_ino
            size = Int64(info.st_size)
            modifiedSeconds = info.st_mtimespec.tv_sec
            modifiedNanoseconds = info.st_mtimespec.tv_nsec
            changedSeconds = info.st_ctimespec.tv_sec
            changedNanoseconds = info.st_ctimespec.tv_nsec
        }

        /// Whether both are the same file, in whatever version.
        func isSameFile(as other: Identity) -> Bool { device == other.device && inode == other.inode }

        /// Whether nothing was written to the file in between, going by its size and modification date. Opening a file or
        /// tagging it is no such change, though `==` tells those apart too.
        func isSameVersion(as other: Identity) -> Bool {
            isSameFile(as: other) && size == other.size
                && modifiedSeconds == other.modifiedSeconds && modifiedNanoseconds == other.modifiedNanoseconds
        }
    }

    /// The file at `path` itself; `nil` when that is not a regular file.
    static func identity(atPath path: String) -> Identity? {
        var info = stat()
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        return Identity(info)
    }

    /// Called with the path once the first bytes of a file have been read. Only tests set it, to change files right then.
    @TaskLocal static var whileReading: (@Sendable (String) -> Void)?

    /// The SHA-256 of the file at `path`, or of its first `limit` bytes, and which version of the file that was.
    ///
    /// `nil` when it is not a regular file, cannot be read, is only in iCloud, or was written to while it was read. It says
    /// nothing about what is at `path` by then: another file may have taken the place of the one that was read. Throws
    /// only `CancellationError`.
    static func digest(atPath path: String, upTo limit: Int = .max) throws -> (hex: String, identity: Identity)? {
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
                if done == 0 { whileReading?(path) }
                done += count
            }
            guard fstat(file, &info) == 0, Identity(info).isSameVersion(as: identity), limit < .max || done == identity.size else { return nil }
            return (hasher.finalize().map { String(format: "%02x", $0) }.joined(), identity)
        }
    }

    /// What only the file at `path` uses on disk, and how many files on the volume are clones of one another with it. `nil`
    /// when the volume does not say (only APFS does).
    static func space(atPath path: String) -> (ownBytes: Int64, clones: Int)? {
        let wanted = attrgroup_t(ATTR_CMNEXT_PRIVATESIZE | ATTR_CMNEXT_CLONE_REFCNT)
        var list = attrlist()
        list.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        list.commonattr = attrgroup_t(ATTR_CMN_RETURNED_ATTRS)
        list.forkattr = wanted
        // The length (4 bytes), five sets of returned attributes (20), then the two values in the order of their bits.
        return withUnsafeTemporaryAllocation(byteCount: 64, alignment: 8) { buffer in
            guard getattrlist(path, &list, buffer.baseAddress, buffer.count, UInt32(FSOPT_ATTR_CMN_EXTENDED | FSOPT_NOFOLLOW)) == 0,
                  buffer.loadUnaligned(fromByteOffset: 20, as: attrgroup_t.self) & wanted == wanted else { return nil }
            return (buffer.loadUnaligned(fromByteOffset: 24, as: Int64.self), Int(buffer.loadUnaligned(fromByteOffset: 32, as: UInt32.self)))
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
