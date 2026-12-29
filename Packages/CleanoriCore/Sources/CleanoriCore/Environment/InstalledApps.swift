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
    /// `CFBundleShortVersionString`.
    public let version: String?
    /// The bundle IDs of the extensions and services inside the app that begin with its own. The others are
    /// components that many apps carry (`org.sparkle-project.*`).
    public let extensionIDs: Set<String>
}

/// The apps that are installed, to tell whose a cache folder is.
public struct InstalledApps: Sendable {
    /// Sorted by path.
    public let apps: [InstalledApp]
    /// By bundle ID, and by name with and without its spaces, all in lowercase.
    private let byID: [String: [InstalledApp]]
    private let byName: [String: [InstalledApp]]

    init(apps: [InstalledApp]) {
        self.apps = apps
        byID = Dictionary(grouping: apps) { $0.bundleID.lowercased() }
        var byName: [String: [InstalledApp]] = [:]
        for app in apps {
            let names = app.names.map { $0.lowercased() }
            for name in Set(names + names.map { $0.replacing(" ", with: "") }) { byName[name, default: []].append(app) }
        }
        self.byName = byName
    }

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
        let byID = owners(ofBundleID: name)
        return byID.isEmpty ? owners(ofName: name) : byID
    }

    /// The apps with the longest bundle ID that is `name` or the start of it, up to a `.` (step 1 above).
    func owners(ofBundleID name: String) -> [InstalledApp] {
        var id = Substring(name.lowercased())
        while true {
            if let found = byID[String(id)] { return found }
            guard let dot = id.lastIndex(of: ".") else { return [] }
            id = id[..<dot]
        }
    }

    /// The apps that go by `name` (steps 2 and 3 above).
    func owners(ofName name: String) -> [InstalledApp] {
        let folder = name.lowercased()
        if let id = Self.unlikelyFolderNames[folder], let known = byID[id] { return known }
        return byName[folder] ?? []
    }

    /// Lowercased folder name to bundle ID.
    private static let unlikelyFolderNames = ["codex": "com.openai.codex"] // the ChatGPT app

    // MARK: - Reading

    private static func isApp(_ url: URL) -> Bool { url.pathExtension.lowercased() == "app" }

    static func app(at url: URL) -> InstalledApp? {
        guard let info = Self.info(ofBundleAt: url), let bundleID = Self.bundleID(in: info) else { return nil }
        let displayName = url.deletingPathExtension().lastPathComponent
        let others = ["CFBundleName", "CFBundleDisplayName"].compactMap { info[$0] as? String }.filter { !$0.isEmpty }
        let inside = ["Contents/PlugIns", "Contents/XPCServices"]
            .flatMap { realFolders(in: url.appending(path: $0, directoryHint: .isDirectory)) }
            .compactMap { Self.info(ofBundleAt: $0).flatMap(Self.bundleID(in:)) }
            .filter { $0.lowercased().hasPrefix(bundleID.lowercased() + ".") }
        return InstalledApp(
            url: url, bundleID: bundleID, displayName: displayName, names: Set([displayName] + others),
            version: info["CFBundleShortVersionString"] as? String, extensionIDs: Set(inside)
        )
    }

    /// The `Info.plist` of an app or an extension.
    private static func info(ofBundleAt url: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: url.appending(path: "Contents/Info.plist", directoryHint: .notDirectory))
        else { return nil }
        return try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
    }

    private static func bundleID(in info: [String: Any]) -> String? {
        (info["CFBundleIdentifier"] as? String).flatMap { $0.isEmpty ? nil : $0 }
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
