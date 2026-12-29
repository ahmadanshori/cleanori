import Darwin
import Foundation

/// Whether the app has Full Disk Access, which decides if protected folders can be sized exactly.
public enum FullDiskAccess {
    public enum Status: Sendable {
        case allowed, refused
        /// The folder that tells is missing, or could not be read for another reason.
        case unknown
    }

    /// Lists `Library/Containers/com.apple.Safari` under `home`, a folder macOS protects: it answers with a permission
    /// error (`EPERM` or `EACCES`) when access is refused.
    public static func status(home: URL) -> Status {
        let probe = home.appending(path: "Library/Containers/com.apple.Safari", directoryHint: .isDirectory)
        guard let directory = opendir(probe.path) else { return isPermissionError(errno) ? .refused : .unknown }
        defer { closedir(directory) }
        // Opening can work where reading the entries is what is refused.
        errno = 0
        _ = readdir(directory)
        return isPermissionError(errno) ? .refused : .allowed
    }

    /// Whether access has not been refused. What is unknown counts as granted: a banner that cannot be cleared would be
    /// wrong more often than right.
    public static func isGranted(home: URL) -> Bool { status(home: home) != .refused }

    /// Whether macOS guards `url` against an app without Full Disk Access that wants to move it: anything inside
    /// `Library/Containers` and `Library/Group Containers`, where sandboxed apps keep their data. Seen on macOS 27.3: the
    /// first is always refused, the second falls under App Data, which macOS may ask about instead. The other leftovers
    /// of the same app could be moved.
    public static func isNeeded(toMove url: URL, home: URL) -> Bool {
        let path = url.standardizedFileURL.pathComponents
        return ["Library/Containers", "Library/Group Containers"].contains { folder in
            let guarded = home.appending(path: folder, directoryHint: .isDirectory).standardizedFileURL.pathComponents
            return path.count > guarded.count && path.starts(with: guarded)
        }
    }

    private static func isPermissionError(_ code: Int32) -> Bool {
        code == EPERM || code == EACCES
    }
}
