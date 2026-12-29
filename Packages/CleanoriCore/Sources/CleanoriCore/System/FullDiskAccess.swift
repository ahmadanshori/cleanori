import Darwin
import Foundation

/// Whether the app has Full Disk Access, which decides if protected folders can be sized exactly.
public enum FullDiskAccess {
    /// Opens the Full Disk Access pane of System Settings.
    public static let settingsURL = URL(
        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles"
    )!

    /// Whether access has not been refused: `false` only when listing `Library/Containers/com.apple.Safari` under
    /// `home` fails with a permission error (`EPERM` or `EACCES`), which is how macOS answers for a folder it
    /// protects. Any other outcome is `true`, including a missing folder (`ENOENT`) or any other error: those say
    /// nothing about access, and a banner that cannot be cleared would be wrong more often than right.
    public static func isGranted(home: URL) -> Bool {
        let probe = home.appending(path: "Library/Containers/com.apple.Safari", directoryHint: .isDirectory)
        guard let directory = opendir(probe.path) else { return !isPermissionError(errno) }
        defer { closedir(directory) }
        // Opening can work where reading the entries is what is refused.
        errno = 0
        _ = readdir(directory)
        return !isPermissionError(errno)
    }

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
