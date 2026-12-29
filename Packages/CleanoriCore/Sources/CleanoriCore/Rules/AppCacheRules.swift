import Foundation

/// A browser that keeps its cache in a folder of its own name in `Library/Caches`.
private struct Browser {
    /// Below `Library/Caches`.
    let folder: String
    /// Every edition that uses the folder.
    let bundleIDs: [String]
    let name: String

    static let all = [
        Browser(folder: "Google/Chrome", bundleIDs: ["com.google.Chrome"], name: "Google Chrome"),
        Browser(folder: "Google/Chrome Canary", bundleIDs: ["com.google.Chrome.canary"], name: "Chrome Canary"),
        Browser(folder: "Microsoft Edge", bundleIDs: ["com.microsoft.edgemac"], name: "Microsoft Edge"),
        Browser(folder: "BraveSoftware/Brave-Browser", bundleIDs: ["com.brave.Browser"], name: "Brave"),
        Browser(
            folder: "Firefox",
            bundleIDs: ["org.mozilla.firefox", "org.mozilla.firefoxdeveloperedition", "org.mozilla.nightly"],
            name: "Firefox"
        ),
        Browser(folder: "Vivaldi", bundleIDs: ["com.vivaldi.Vivaldi"], name: "Vivaldi"),
        Browser(folder: "Chromium", bundleIDs: ["org.chromium.Chromium"], name: "Chromium"),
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
            let browsers = Browser.all.compactMap { browser -> DiscoveredItem? in
                let folder = "\(cachesFolder)/\(browser.folder)"
                guard ProjectDiscovery.containsRealFolder(folder, in: env.home) else { return nil }
                return DiscoveredItem(
                    url: env.home.appending(path: folder, directoryHint: .isDirectory),
                    displayName: browser.folder,
                    detail: browser.name,
                    locks: browser.bundleIDs.map { .appRunning(bundleID: $0, name: browser.name) }
                )
            }

            let apps = InstalledApps.find(in: env.applicationFolders)
            let electron = listSubdirectories(of: supportFolder, in: env.home).flatMap { folder -> [DiscoveredItem] in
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

    /// The folders in `Library/Caches` that can be tied to an app or a known tool: an installed app owns it, its name is
    /// a bundle ID, or it is one of `toolCaches`. Never one of macOS's own (`com.apple.*`), and never one that another
    /// rule offers. Any other name (`GeoServices`) says nothing about whose it is, so it is left out.
    static func appCaches() -> Function {
        { env in
            let apps = InstalledApps.find(in: env.applicationFolders)
            return listSubdirectories(of: cachesFolder, in: env.home).compactMap { folder in
                let name = folder.name.lowercased()
                guard !name.hasPrefix("com.apple."), !cachesOfOtherRules.contains(name) else { return nil }
                var item = folder.item
                let owners = apps.owners(ofFolderNamed: folder.name)
                guard !owners.isEmpty || isBundleID(folder.name) || toolCaches.contains(name) else { return nil }
                if !owners.isEmpty { item.detail = owners.map(\.displayName).joined(separator: ", ") }
                item.locks = locks(of: owners)
                // An app that is installed somewhere else can be running all the same.
                if isBundleID(folder.name) { item.locks.append(.appOfFolderRunning(folder: folder.name)) }
                return item
            }
        }
    }

    /// Caches in `Library/Caches` that are named after a tool (lowercased).
    private static let toolCaches: Set<String> = ["electron", "node-gyp", "deno", "typescript"]

    /// What the other rules offer in `Library/Caches`, whole or in part (lowercased).
    private static let cachesOfOtherRules: Set<String> = Set(
        ["homebrew", "org.swift.swiftpm", "cocoapods", "reactnative", "pip", "pnpm", "yarn", "go-build"]
            + Browser.all.compactMap { $0.folder.split(separator: "/").first?.lowercased() }
    )

    /// Whether `name` looks like `com.example.App`.
    private static func isBundleID(_ name: String) -> Bool {
        name.wholeMatch(of: /[a-z]{2,}(\.[A-Za-z0-9_\-]+)+/) != nil
    }

    private static let electronCacheFolders = ["Cache", "Code Cache", "GPUCache", "CachedData"]
    /// Folders only Chromium makes; `Cache` alone could be anything.
    private static let chromiumMarks: Set<String> = ["Code Cache", "GPUCache"]

    /// One lock for each app: the folder is in use while any of them runs.
    private static func locks(of owners: [InstalledApp]) -> [LockCondition] {
        owners.map { .appRunning(bundleID: $0.bundleID, name: $0.displayName) }
    }
}
