import Foundation

/// An app found in one of `CoreEnvironment.applicationFolders`.
public struct InstalledApp: Sendable, Equatable {
    public let url: URL
    public let bundleID: String
    /// The name Finder shows: the file name without `.app`.
    public let displayName: String
    /// Every name the app goes by: `displayName`, `CFBundleName` and `CFBundleDisplayName`. Apps name their data folders
    /// after any of them (`Code` is the `CFBundleName` of Visual Studio Code). The executable's name is left out
    /// because it is often generic (`studio`, `stable`).
    public let names: Set<String>
}

/// The apps that are installed, to tell whose a cache folder is.
public struct InstalledApps: Sendable {
    /// Sorted by path.
    public let apps: [InstalledApp]

    /// Looks for apps directly in `folders` and one folder down (`/Applications/Utilities`). Links are not followed, an
    /// app inside another app is not listed, and neither is one without a readable bundle ID.
    public static func find(in folders: [URL]) -> InstalledApps {
        var apps: [InstalledApp] = []
        for folder in folders {
            for child in realFolders(in: folder) {
                if isApp(child) {
                    apps += [app(at: child)].compactMap(\.self)
                } else {
                    apps += realFolders(in: child).filter(isApp).compactMap(app(at:))
                }
            }
        }
        return InstalledApps(apps: apps.sorted { $0.url.path < $1.url.path })
    }

    /// The apps a folder called `name` in `Library/Caches` or `Library/Application Support` belongs to, whatever the
    /// letter case. The first of these that matches decides:
    /// 1. the bundle ID, alone or followed by a `.` (`com.microsoft.VSCode.ShipIt`); the longest one wins;
    /// 2. a folder name known to be unlike any name of its app;
    /// 3. a name of the app, with or without its spaces (`UnityHub`). Apps can share a name, so this can be several.
    public func owners(ofFolderNamed name: String) -> [InstalledApp] {
        let folder = name.lowercased()
        let byID = apps.filter { app in
            let id = app.bundleID.lowercased()
            return folder == id || folder.hasPrefix(id + ".")
        }
        if let longest = byID.map(\.bundleID.count).max() {
            return byID.filter { $0.bundleID.count == longest }
        }
        if let id = Self.unlikelyFolderNames[folder] {
            let known = apps.filter { $0.bundleID == id }
            if !known.isEmpty { return known }
        }
        return apps.filter { app in
            app.names.contains {
                let name = $0.lowercased()
                return name == folder || name.replacing(" ", with: "") == folder
            }
        }
    }

    /// Lowercased folder name to bundle ID.
    private static let unlikelyFolderNames = ["codex": "com.openai.codex"] // the ChatGPT app

    // MARK: - Reading

    private static func isApp(_ url: URL) -> Bool { url.pathExtension.lowercased() == "app" }

    private static func app(at url: URL) -> InstalledApp? {
        let plist = url.appending(path: "Contents/Info.plist", directoryHint: .notDirectory)
        guard let data = try? Data(contentsOf: plist),
              let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let bundleID = info["CFBundleIdentifier"] as? String, !bundleID.isEmpty
        else { return nil }
        let displayName = url.deletingPathExtension().lastPathComponent
        let others = ["CFBundleName", "CFBundleDisplayName"].compactMap { info[$0] as? String }.filter { !$0.isEmpty }
        return InstalledApp(url: url, bundleID: bundleID, displayName: displayName, names: Set([displayName] + others))
    }

    /// The folders directly in `folder` that are not links. Empty when it is missing or unreadable.
    private static func realFolders(in folder: URL) -> [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.map { folder.appending(path: $0, directoryHint: .isDirectory) }.filter {
            var info = stat()
            return lstat($0.path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
        }
    }
}
