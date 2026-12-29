import Foundation

/// Something in `~/Library` that an app put there and that stays behind when only the app is removed.
public struct Leftover: Sendable, Equatable {
    public let url: URL
    /// It carries the bundle ID of this app and of no other installed one. Anything else is a good guess at most, so the
    /// user has to tick it.
    public let isCertain: Bool

    public init(url: URL, isCertain: Bool) {
        self.url = url
        self.isCertain = isCertain
    }
}

/// Where apps leave things, below the home folder.
enum LeftoverLocations {
    static let all = [
        "Library/Application Support", "Library/Caches", "Library/Preferences", "Library/Preferences/ByHost",
        "Library/Saved Application State", "Library/HTTPStorages", "Library/WebKit", "Library/Logs", "Library/Cookies",
        "Library/LaunchAgents", "Library/Application Scripts", "Library/Containers", "Library/Group Containers",
    ]
    /// Here some vendors keep one folder for all their apps (`Application Support/Google/Chrome`).
    static let withVendorFolders = ["Library/Application Support", "Library/Caches"]
    /// Here a name can start with a team ID or with `group.`, and what it holds is meant to be shared.
    static let shared = ["Library/Application Scripts", "Library/Group Containers"]

    /// Whether `url` lies directly in one of the locations, or in a folder directly in one that has vendor folders.
    static func contain(_ url: URL, home: URL) -> Bool {
        let parent = url.deletingLastPathComponent().path
        let grandparent = url.deletingLastPathComponent().deletingLastPathComponent().path
        return all.contains { home.appending(path: $0).path == parent }
            || withVendorFolders.contains { home.appending(path: $0).path == grandparent }
    }
}

extension InstalledApps {
    /// What `app`, one of `apps`, leaves in `~/Library`, sorted by path. Links are neither listed nor followed.
    ///
    /// Each entry of the known locations is judged by its name:
    /// - The bundle ID of the app, or of an extension inside it, is certain. If the app is installed twice it is not,
    ///   because the copy that stays needs it.
    /// - The bundle ID followed by more, the ID behind a team ID, and a name of the app are uncertain.
    /// - What belongs to an app with a longer bundle ID, and macOS's own `com.apple.*`, is not listed.
    public func leftovers(of app: InstalledApp, home: URL) -> [Leftover] {
        var found: [Leftover] = []
        for location in LeftoverLocations.all {
            for entry in Discovery.listEntries(of: location, in: home) {
                if let isCertain = certainty(of: entry.name, in: location, for: app) {
                    found.append(Leftover(url: entry.url, isCertain: isCertain))
                } else if entry.isDirectory, LeftoverLocations.withVendorFolders.contains(location),
                          entry.name.lowercased() == app.vendor {
                    // The vendor's folder is never offered as a whole; only what is named after this app in it.
                    found += Discovery.listEntries(of: "\(location)/\(entry.name)", in: home)
                        .filter { certainty(of: $0.name, in: location, for: app) != nil }
                        .map { Leftover(url: $0.url, isCertain: false) }
                }
            }
        }
        return found.sorted { $0.url.path < $1.url.path }
    }

    /// Whether an entry called `name` is certainly (`true`) or possibly (`false`) a leftover of `app`; `nil` when it is
    /// not one.
    private func certainty(of name: String, in location: String, for app: InstalledApp) -> Bool? {
        let stem = Self.stem(of: name)
        if stem.hasPrefix("com.apple."), !app.bundleID.lowercased().hasPrefix("com.apple.") { return nil }

        let byID = owners(ofBundleID: stem)
        if !byID.isEmpty {
            guard byID.contains(app) else { return nil }
            let isExact = stem == app.bundleID.lowercased() || app.extensionIDs.contains { $0.lowercased() == stem }
            return isExact && byID.count == 1
        }
        if LeftoverLocations.shared.contains(location), let id = Self.withoutGroupPrefix(stem),
           owners(ofBundleID: id).contains(app) {
            return false
        }
        let byName = owners(ofName: stem)
        if !byName.isEmpty { return byName.contains(app) ? false : nil }
        return app.names.contains { Self.isName($0, withVersion: stem) } ? false : nil
    }

    /// `name` in lowercase, without the ending macOS gives such files.
    private static func stem(of name: String) -> String {
        let name = name.lowercased()
        for ending in [".plist", ".savedstate", ".binarycookies"] where name.hasSuffix(ending) {
            return String(name.dropLast(ending.count))
        }
        return name
    }

    /// `com.x.app` for `abcde12345.com.x.app` and `group.com.x.app` (lowercased).
    private static func withoutGroupPrefix(_ stem: String) -> String? {
        stem.wholeMatch(of: /(?:[a-z0-9]{10}|group)\.(.+)/).map { String($0.1) }
    }

    /// Whether `stem` is `name` followed by a version: `androidstudio2026.2` for `Android Studio`.
    private static func isName(_ name: String, withVersion stem: String) -> Bool {
        let name = name.lowercased().replacing(" ", with: ""), folder = stem.replacing(" ", with: "")
        guard !name.isEmpty, folder.hasPrefix(name) else { return false }
        return folder.dropFirst(name.count).wholeMatch(of: /[\-_]?[0-9][0-9.]*/) != nil
    }
}

private extension InstalledApp {
    /// `google` for `com.google.Chrome`; `nil` for an ID without a vendor in it (`md.obsidian`).
    var vendor: String? {
        let parts = bundleID.lowercased().split(separator: ".")
        return parts.count >= 3 ? String(parts[1]) : nil
    }
}
