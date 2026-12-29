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
}

extension InstalledApps {
    /// What `app`, one of `apps`, leaves in `~/Library`, sorted by path. See `leftoversByApp(home:)`.
    public func leftovers(of app: InstalledApp, home: URL) -> [Leftover] {
        leftoversByApp(home: home)[app.url.path] ?? []
    }

    /// What each of `apps` leaves in `~/Library`, sorted by path, under the path of the app. Links are neither listed nor
    /// followed. Every folder is read once, however many apps there are.
    ///
    /// Each entry of the known locations is judged by its name:
    /// - The bundle ID of the app, or of an extension inside it, is certain. If the app is installed twice it is not,
    ///   because the copy that stays needs it.
    /// - The bundle ID followed by more, the ID behind a team ID, and a name of the app are uncertain.
    /// - What belongs to an app with a longer bundle ID is that app's alone.
    func leftoversByApp(home: URL) -> [String: [Leftover]] {
        var found: [String: [Leftover]] = [:]
        let byVendor = Dictionary(grouping: apps.filter { $0.vendor != nil }) { $0.vendor ?? "" }
        for location in LeftoverLocations.all {
            for entry in Discovery.listEntries(of: location, in: home) {
                let claims = claims(on: entry.name, in: location)
                for claim in claims {
                    found[claim.app.url.path, default: []].append(Leftover(url: entry.url, isCertain: claim.isCertain))
                }
                // The vendor's folder is never offered as a whole; only what is named after one of its apps in it.
                guard entry.isDirectory, LeftoverLocations.withVendorFolders.contains(location),
                      let vendorApps = byVendor[entry.name.lowercased()]?.filter({ app in !claims.contains { $0.app == app } }),
                      !vendorApps.isEmpty else { continue }
                for inner in Discovery.listEntries(of: "\(location)/\(entry.name)", in: home) {
                    for claim in self.claims(on: inner.name, in: location) where vendorApps.contains(claim.app) {
                        found[claim.app.url.path, default: []].append(Leftover(url: inner.url, isCertain: false))
                    }
                }
            }
        }
        return found.mapValues { $0.sorted { $0.url.path < $1.url.path } }
    }

    /// The apps an entry called `name` belongs to, certainly or possibly.
    private func claims(on name: String, in location: String) -> [(app: InstalledApp, isCertain: Bool)] {
        let stem = Self.stem(of: name)
        let byID = owners(ofBundleID: stem)
        if !byID.isEmpty {
            return byID.map { app in
                let isExact = stem == app.bundleID.lowercased() || app.extensionIDs.contains { $0.lowercased() == stem }
                return (app, isExact && byID.count == 1)
            }
        }
        var possible: [InstalledApp] = []
        if LeftoverLocations.shared.contains(location), let id = Self.withoutGroupPrefix(stem) {
            possible = owners(ofBundleID: id)
        }
        if possible.isEmpty { possible = owners(ofName: stem) }
        if possible.isEmpty, let name = Self.withoutVersion(stem) { possible = owners(ofName: name) }
        return possible.map { ($0, false) }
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

    /// `androidstudio` for `androidstudio2026.2`; `nil` when no version ends it.
    private static func withoutVersion(_ stem: String) -> String? {
        stem.replacing(" ", with: "").wholeMatch(of: /(.+?)[\-_]?[0-9][0-9.]*/).map { String($0.1) }
    }
}

private extension InstalledApp {
    /// `google` for `com.google.Chrome`; `nil` for an ID without a vendor in it (`md.obsidian`).
    var vendor: String? {
        let parts = bundleID.lowercased().split(separator: ".")
        return parts.count >= 3 ? String(parts[1]) : nil
    }
}
