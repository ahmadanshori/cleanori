import Foundation

/// A browser that keeps its cache in a folder of its own name in `Library/Caches`.
private struct Browser {
    /// Below `Library/Caches`.
    let folder: String
    let bundleID: String
    let name: String

    static let all = [
        Browser(folder: "Google/Chrome", bundleID: "com.google.Chrome", name: "Google Chrome"),
        Browser(folder: "Google/Chrome Canary", bundleID: "com.google.Chrome.canary", name: "Chrome Canary"),
        Browser(folder: "Microsoft Edge", bundleID: "com.microsoft.edgemac", name: "Microsoft Edge"),
        Browser(folder: "BraveSoftware/Brave-Browser", bundleID: "com.brave.Browser", name: "Brave"),
        Browser(folder: "Firefox", bundleID: "org.mozilla.firefox", name: "Firefox"),
        Browser(folder: "Vivaldi", bundleID: "com.vivaldi.Vivaldi", name: "Vivaldi"),
        Browser(folder: "Chromium", bundleID: "org.chromium.Chromium", name: "Chromium"),
    ]
}

extension Discovery {
    private static let cachesFolder = "Library/Caches"
    private static let supportFolder = "Library/Application Support"

    /// The caches of the known browsers, and those of installed Electron apps.
    ///
    /// An Electron app is a small Chromium: in its folder in `Library/Application Support` it keeps `Code Cache` and
    /// `GPUCache`, which is how it is recognised, next to its settings and the user's data. Only the four folders that
    /// hold nothing but caches are offered. A folder that no installed app owns is left out, because nothing could tell
    /// whether it is in use.
    static func browserAndElectronCaches() -> Function {
        { env in
            let caches = env.home.appending(path: cachesFolder, directoryHint: .isDirectory)
            let browsers = Browser.all.filter { ProjectDiscovery.containsRealFolder($0.folder, in: caches) }.map { browser in
                DiscoveredItem(
                    url: caches.appending(path: browser.folder, directoryHint: .isDirectory),
                    displayName: browser.folder,
                    detail: browser.name,
                    locks: [.appRunning(bundleID: browser.bundleID, name: browser.name)]
                )
            }

            let apps = InstalledApps.find(in: env.applicationFolders)
            let support = env.home.appending(path: supportFolder, directoryHint: .isDirectory)
            let electron = listSubdirectories(of: support).flatMap { folder -> [DiscoveredItem] in
                let present = electronCacheFolders.filter { ProjectDiscovery.containsRealFolder($0, in: folder.url) }
                guard present.contains(where: chromiumMarks.contains) else { return [] }
                let owners = apps.owners(ofFolderNamed: folder.name)
                guard !owners.isEmpty else { return [] }
                return present.map { cache in
                    DiscoveredItem(
                        url: folder.url.appending(path: cache, directoryHint: .isDirectory),
                        displayName: "\(folder.name)/\(cache)",
                        detail: owners.map(\.displayName).joined(separator: ", "),
                        locks: locks(of: owners)
                    )
                }
            }
            return browsers + electron
        }
    }

    private static let electronCacheFolders = ["Cache", "Code Cache", "GPUCache", "CachedData"]
    /// Folders only Chromium makes; `Cache` alone could be anything.
    private static let chromiumMarks: Set<String> = ["Code Cache", "GPUCache"]

    /// One lock for each app: the folder is in use while any of them runs.
    private static func locks(of owners: [InstalledApp]) -> [LockCondition] {
        owners.map { .appRunning(bundleID: $0.bundleID, name: $0.displayName) }
    }
}
