import Foundation

/// One row of the Uninstaller: an app and what it would leave behind.
public struct AppEntry: Sendable, Identifiable {
    public let app: InstalledApp
    /// The app itself. Its `lock` says why it cannot be removed.
    public let item: ScanItem
    /// Largest first. Only those that are certainly this app's are ticked by default.
    public let leftovers: [ScanItem]

    public var id: String { item.id }
    public var leftoverBytes: Int64 { leftovers.reduce(0) { $0 + $1.size.bytes } }
    public var totalBytes: Int64 { item.size.bytes + leftoverBytes }

    public init(app: InstalledApp, item: ScanItem, leftovers: [ScanItem]) {
        self.app = app
        self.item = item
        self.leftovers = leftovers
    }
}

extension Sequence where Element == AppEntry {
    /// What all the leftovers take. One that several apps share is listed with each of them, but takes its space once.
    public var uniqueLeftoverBytes: Int64 {
        var seen = Set<String>()
        return reduce(0) { total, entry in
            entry.leftovers.reduce(total) { seen.insert($1.url.path).inserted ? $0 + $1.size.bytes : $0 }
        }
    }

    public var uniqueTotalBytes: Int64 { reduce(uniqueLeftoverBytes) { $0 + $1.item.size.bytes } }
}

/// The rule IDs of the Uninstaller's items. Like Large Files, it has no catalog rule; `Cleaner.uninstall` knows them.
enum UninstallRule {
    static let app = "uninstall.app"
    static let leftover = "uninstall.leftover"
}

/// Who owns a file, and whether macOS protects it (System Integrity Protection).
public struct FileOwnership: Sendable, Equatable {
    public let ownerID: uid_t
    public let isRestricted: Bool

    public init(ownerID: uid_t, isRestricted: Bool) {
        self.ownerID = ownerID
        self.isRestricted = isRestricted
    }

    /// Read from the item itself, never from a link's target. `nil` when it cannot be inspected.
    @Sendable public static func of(_ url: URL) -> FileOwnership? {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return nil }
        return FileOwnership(ownerID: info.st_uid, isRestricted: info.st_flags & UInt32(SF_RESTRICTED) != 0)
    }
}

/// Lists the installed apps with what each would leave behind. It only looks; `Cleaner.uninstall` removes.
public struct UninstallScanner: Sendable {
    /// How many apps are measured at once.
    private static let maxConcurrentApps = 4
    private static let ownBundleID = "dev.ori.Cleanori"

    private let env: CoreEnvironment
    private let ownership: @Sendable (URL) -> FileOwnership?
    private let safety: SafetyGuard

    /// `ownership` tells who owns an app. Tests pass their own, since they cannot make files that belong to root.
    public init(env: CoreEnvironment, ownership: @escaping @Sendable (URL) -> FileOwnership? = FileOwnership.of) {
        self.env = env
        self.ownership = ownership
        safety = SafetyGuard(home: env.home)
    }

    /// Every app in `env.applicationFolders`, the largest total first. An app that is gone by the time it is measured is
    /// left out. Cancelling the calling task ends the scan with `CancellationError`.
    ///
    /// `progress` reports how many entries have been measured in total; the count never goes down.
    public func scan(progress: (@Sendable (ScanProgress) -> Void)? = nil) async throws -> [AppEntry] {
        try Task.checkCancellation()
        let installed = InstalledApps.find(in: env.applicationFolders)
        let leftovers = installed.leftoversByApp(home: env.home)
        let total = progress.map(ProgressTotal.init)
        let entries = try await withThrowingTaskGroup(of: AppEntry?.self) { tasks in
            var found: [AppEntry] = []
            var pending = installed.apps.makeIterator()
            var running = 0
            while true {
                while running < Self.maxConcurrentApps, let app = pending.next() {
                    tasks.addTask { try await entry(for: app, leftovers: leftovers[app.url.path] ?? [], progress: total) }
                    running += 1
                }
                guard running > 0, let entry = try await tasks.next() else { break }
                running -= 1
                if let entry { found.append(entry) }
            }
            return found
        }
        try Task.checkCancellation()
        return entries.sorted {
            $0.totalBytes != $1.totalBytes ? $0.totalBytes > $1.totalBytes : $0.app.url.path < $1.app.url.path
        }
    }

    // MARK: - After the scan

    /// `old` as it is now, for the moment the user asks to remove it: which leftovers there are, whose they are and whether
    /// the app runs can all have changed since the scan. Sizes are kept, and only what is new is measured. `nil` when the
    /// app is gone or another one is in its place.
    public func refresh(_ old: AppEntry) async throws -> AppEntry? {
        let installed = InstalledApps.find(in: env.applicationFolders)
        guard let app = installed.apps.first(where: { $0.url.path == old.app.url.path }), app.bundleID == old.app.bundleID
        else { return nil }
        var known = Dictionary(old.leftovers.map { ($0.url.path, $0.size) }, uniquingKeysWith: { first, _ in first })
        if app.version == old.app.version { known[app.url.path] = old.item.size }
        return try await entry(for: app, leftovers: installed.leftovers(of: app, home: env.home), known: known, progress: nil)
    }

    /// `entries` with the locks that hold right now: an app may have been opened or quit since the scan.
    public func withCurrentLocks(_ entries: [AppEntry]) -> [AppEntry] {
        entries.map { entry in
            var item = entry.item
            item.lock = lock(for: entry.app, locks: item.locks)
            return AppEntry(app: entry.app, item: item, leftovers: entry.leftovers)
        }
    }

    // MARK: - One app

    private func entry(
        for app: InstalledApp, leftovers found: [Leftover], known: [String: SizeResult] = [:], progress: ProgressTotal?
    ) async throws -> AppEntry? {
        let locks: [LockCondition] = [
            .appRunning(bundleID: app.bundleID, name: app.displayName), .bundleRunning(url: app.url, name: app.displayName),
        ]
        let lock = lock(for: app, locks: locks)
        guard let size = try await size(of: app.url, known: known, progress: progress) else { return nil }
        let item = ScanItem(
            ruleID: UninstallRule.app, url: app.url, displayName: app.displayName, detail: app.version, size: size,
            method: .trash, lock: lock, locks: locks
        )

        var leftovers: [ScanItem] = []
        let homePrefix = env.home.path + "/"
        for leftover in found {
            guard let size = try await self.size(of: leftover.url, known: known, progress: progress) else { continue }
            var protected: LockReason?
            if case .denied = safety.check(leftover.url, method: .trash, isCatalogItem: false) { protected = .protectedLocation }
            let path = leftover.url.path
            leftovers.append(ScanItem(
                ruleID: UninstallRule.leftover, url: leftover.url,
                displayName: path.hasPrefix(homePrefix) ? String(path.dropFirst(homePrefix.count)) : path,
                size: size, method: .trash, isSelectedByDefault: leftover.isCertain && protected == nil, lock: protected,
                locks: locks
            ))
        }
        leftovers.sort { $0.size.bytes != $1.size.bytes ? $0.size.bytes > $1.size.bytes : $0.url.path < $1.url.path }
        return AppEntry(app: app, item: item, leftovers: leftovers)
    }

    /// Why the app cannot be removed, the reason that will not change first.
    private func lock(for app: InstalledApp, locks: [LockCondition]) -> LockReason? {
        let owner = ownership(app.url)
        if owner?.isRestricted == true { return .partOfMacOS }
        if app.bundleID.caseInsensitiveCompare(Self.ownBundleID) == .orderedSame { return .thisApp }
        let parent = app.url.deletingLastPathComponent().path
        if !env.applicationFolders.contains(where: { $0.path == parent }) { return .inSubfolder }
        // Moving a folder to the Trash changes the folder itself, which only its owner may do.
        if owner?.ownerID != getuid() { return .needsAdministrator }
        return locks.lazy.compactMap { $0.evaluate(env.processes) }.first
    }

    /// `nil` when nothing is there any more. What cannot be measured for another reason counts as 0 bytes, approximate.
    private func size(of url: URL, known: [String: SizeResult], progress: ProgressTotal?) async throws -> SizeResult? {
        if let size = known[url.path] { return size }
        do {
            return try await DirectorySizer().size(of: url, progress: progress?.callbackForOneItem())
        } catch let cancellation as CancellationError {
            throw cancellation
        } catch let error as POSIXError where error.code == .ENOENT {
            return nil
        } catch {
            return SizeResult(bytes: 0, fileCount: 0, isApproximate: true)
        }
    }
}
