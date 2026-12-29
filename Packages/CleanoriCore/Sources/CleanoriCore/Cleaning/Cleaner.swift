import Foundation

/// Progress of a clean, reported once per step of each item: `started`, then exactly one of the others.
public enum CleanEvent: Sendable {
    case started(ScanItem)
    case finished(ScanItem, bytes: Int64)
    case skipped(ScanItem, reason: String)
    case failed(ScanItem, message: String)
}

/// What a clean did. Byte counts are the sizes measured by the scan.
public struct CleanReport: Sendable, Equatable {
    public var deletedBytes: Int64
    public var trashedBytes: Int64
    public var simctlBytes: Int64
    /// Item ID to the reason it was left alone.
    public var skipped: [String: String]
    /// Item ID to the system's error message.
    public var failed: [String: String]
    /// The IDs in `failed` that macOS refused for lack of permission.
    public var permissionDenied: Set<String>
    /// The first failure to write a log line, if any. The item it belongs to was still cleaned (or skipped).
    public var logError: String?

    public init(
        deletedBytes: Int64 = 0,
        trashedBytes: Int64 = 0,
        simctlBytes: Int64 = 0,
        skipped: [String: String] = [:],
        failed: [String: String] = [:],
        permissionDenied: Set<String> = [],
        logError: String? = nil
    ) {
        self.deletedBytes = deletedBytes
        self.trashedBytes = trashedBytes
        self.simctlBytes = simctlBytes
        self.skipped = skipped
        self.failed = failed
        self.permissionDenied = permissionDenied
        self.logError = logError
    }
}

public enum CleanerError: Error, Equatable {
    /// `clean` was called while another clean was still running.
    case alreadyRunning
    /// The clean log cannot be written, so nothing was cleaned. Carries the system's message.
    case logUnavailable(String)
}

/// The only component that deletes, trashes or removes anything (spec §5.9).
///
/// A clean first makes sure the log can be written (otherwise it throws `logUnavailable` and touches nothing),
/// then takes each item once, in order (a repeated item ID is ignored). Every item is revalidated right before
/// it is acted on; the first check that fails skips the item and nothing else happens to it:
/// 1. The path is a plain absolute file path: no `..` (the kernel resolves `..` after following links, while
///    `SafetyGuard` judges it as text) and no NUL (C APIs would stop reading there).
/// 2. Something still exists at the path (`lstat`); if not, `"No longer exists"`, which is not an error.
/// 3. The item's rule is known and uses the item's method, and none of the rule's or the item's own locks hold
///    right now (the lock found by the scan is not trusted). Only Large Files (`largeFiles`, `.trash`) needs no rule, and has
///    no locks.
/// 4. `.simctl`: a well-formed simulator UDID that the rule's `discover`, run again, still lists; the locks
///    once more; then `SimulatorControl.delete(udid:)`. The path rules below do not apply, since nothing is
///    removed by path.
/// 5. `.delete`: the rule's `discover`, run again, still finds exactly this path.
/// 6. `.delete`, `.trash`: the locks once more, since one may have appeared while `discover` ran.
/// 7. `.delete`, `.trash`: no folder between home and the item is a symbolic link (`lstat` on each).
/// 8. `SafetyGuard.check` allows exactly this URL, which is then removed (`FileManager.removeItem`) or moved
///    to the Trash (`Trasher.trash`). Nothing is awaited between this check and the action. A rule may ask for
///    read-only folders inside its items to be made writable when they keep `removeItem` from finishing.
///
/// A rule's `discover` runs at most once per clean; when it throws, every item of that rule that needs it is
/// skipped with `"Could not re-check rule"`. Each item ends up in the log as one line. One item failing never
/// stops the others.
public actor Cleaner {
    /// The rule ID Large Files gives its items. Large Files is not a catalog rule.
    static let largeFilesRuleID = "largeFiles"

    private let env: CoreEnvironment
    private let rules: [CleanupRule]
    private let log: CleanLog
    private let safetyGuard: SafetyGuard
    /// The components of `env.home`, for the walk in step 7.
    private let homeComponents: [String]
    /// Set before the first suspension point of `clean` and cleared on every way out of it.
    private var isRunning = false

    public init(env: CoreEnvironment, rules: [CleanupRule] = Catalog.all(), log: CleanLog) {
        self.env = env
        self.rules = rules
        self.log = log
        safetyGuard = SafetyGuard(home: env.home, applicationFolders: env.applicationFolders)
        homeComponents = Self.lexicalComponents(of: env.home.path)
    }

    /// Cleans `items` one after the other.
    ///
    /// Throws, without touching anything, `CleanerError.alreadyRunning` when another clean on this cleaner has
    /// not finished yet, and `CleanerError.logUnavailable` when the clean log cannot be written.
    public func clean(
        _ items: [ScanItem], onEvent: @Sendable (CleanEvent) -> Void = { _ in }
    ) async throws -> CleanReport {
        try start()
        defer { isRunning = false }

        var report = CleanReport()
        var rechecks = RecheckCache()
        var seen = Set<String>()
        for item in items where seen.insert(item.id).inserted {
            onEvent(.started(item))
            record(await clean(item, rechecks: &rechecks), of: item, in: &report, onEvent: onEvent)
        }
        return report
    }

    /// Moves the app of `entry` to the Trash, then `leftovers`, those of `entry.leftovers` that the user ticked.
    ///
    /// The app goes first. When it does not go, for whatever reason, its leftovers are all skipped: an app that stays
    /// must keep its data. Nothing is ever deleted for good. The scan is not trusted: the app must still be the same one,
    /// and what it leaves behind is worked out again before anything moves. A leftover that is not among that is skipped,
    /// and so is one that was certainly this app's in the scan and is not any more (a second copy was installed). Then
    /// each item is checked right before it is moved, as in `clean`; the app with `SafetyGuard.checkApp`.
    ///
    /// Throws like `clean`, without touching anything.
    public func uninstall(
        _ entry: AppEntry, leftovers: [ScanItem], onEvent: @Sendable (CleanEvent) -> Void = { _ in }
    ) throws -> CleanReport {
        try start()
        defer { isRunning = false }

        let installed = InstalledApps.find(in: env.applicationFolders)
        let current = installed.apps.first { $0.url.path == entry.item.url.path && $0.bundleID == entry.app.bundleID }
        let owned = Dictionary(
            (current.map { installed.leftovers(of: $0, home: env.home) } ?? []).map { ($0.url.path, $0.isCertain) },
            uniquingKeysWith: { $0 && $1 }
        )

        var report = CleanReport()
        let app = entry.item
        onEvent(.started(app))
        let outcome = trash(app, ofRule: UninstallRule.app) {
            if case .denied(let reason) = safetyGuard.checkApp(app.url) { return reason }
            return current == nil ? "Replaced by another app since the scan" : nil
        }
        record(outcome, of: app, in: &report, onEvent: onEvent)
        let isRemoved = if case .done = outcome { true } else { false }

        var seen: Set = [app.id]
        for leftover in leftovers where seen.insert(leftover.id).inserted {
            onEvent(.started(leftover))
            let outcome = isRemoved ? trash(leftover, ofRule: UninstallRule.leftover) {
                let verdict = safetyGuard.check(leftover.url, method: .trash, isCatalogItem: false)
                if case .denied(let reason) = verdict { return reason }
                guard let isCertain = owned[leftover.url.path] else { return "Not a leftover of this app" }
                return leftover.isSelectedByDefault && !isCertain ? "Another app uses it too" : nil
            } : .skip("The app was not removed")
            record(outcome, of: leftover, in: &report, onEvent: onEvent)
        }
        return report
    }

    /// Moves the ticked copies of each group to the Trash, and always leaves one copy.
    ///
    /// The scan is not trusted. Of the copies that are not ticked, the first that still has the group's content is the one
    /// that stays; without one, nothing of the group is touched. A ticked copy must still have that content as well, and
    /// be another file than the one that stays. Both are looked at once more right before the move, since reading them
    /// takes time. Cancelling the calling task stops between two copies; the rest are skipped.
    ///
    /// `trashedBytes` counts what emptying the Trash frees: copies that share their space with one that stays count for
    /// nothing. Throws like `clean`, without touching anything.
    public func removeDuplicates(
        _ removals: [DuplicateRemoval], onEvent: @Sendable (CleanEvent) -> Void = { _ in }
    ) throws -> CleanReport {
        try start()
        defer { isRunning = false }

        var report = CleanReport()
        for removal in removals {
            let group = removal.group
            let others = group.copies.filter { !removal.ids.contains($0.id) }
            let staying = others.lazy.compactMap { copy in
                self.intactFile(at: copy, of: group).map { (path: copy.url.path, identity: $0) }
            }.first

            let trashedBefore = report.trashedBytes
            var moved = Set<String>()
            for copy in group.copies where removal.ids.contains(copy.id) {
                let item = ScanItem(
                    ruleID: DuplicateRule.id, url: copy.url, displayName: copy.url.lastPathComponent,
                    size: SizeResult(bytes: copy.bytes, fileCount: 1), method: .trash
                )
                onEvent(.started(item))
                let outcome = trash(item, ofRule: DuplicateRule.id) {
                    if others.isEmpty { return "One copy has to stay" }
                    if Task.isCancelled { return "Cancelled" }
                    let verdict = safetyGuard.check(copy.url, method: .trash, isCatalogItem: false)
                    if case .denied(let reason) = verdict { return reason }
                    if DuplicateRule.isInMediaLibrary(copy.url, home: env.home) { return LockReason.protectedLocation.label }
                    let file = intactFile(at: copy, of: group)
                    if Task.isCancelled { return "Cancelled" }
                    guard let file else { return "Changed since the scan" }
                    guard let staying, !file.isSameFile(as: staying.identity), isStill(staying.identity, at: staying.path)
                    else { return "The copy that stays has changed, is gone or is only in iCloud" }
                    // An app may have saved a new file in the place of the one that was read.
                    return isStill(file, at: copy.url.path) ? nil : "Changed since the scan"
                }
                if case .done = outcome { moved.insert(copy.id) }
                record(outcome, of: item, in: &report, onEvent: onEvent)
            }
            report.trashedBytes = trashedBefore + group.freedBytes(removing: moved)
        }
        return report
    }

    /// The file at `copy` when it still has the content of `group`; read from the disk now.
    private func intactFile(at copy: DuplicateCopy, of group: DuplicateGroup) -> FileContent.Identity? {
        guard linkedAncestorReason(for: copy.url.path) == nil,
              let (hex, identity) = try? FileContent.digest(atPath: copy.url.path), hex == group.id else { return nil }
        return identity
    }

    /// Whether the file at `path` is `file`, untouched, and no folder on the way there is a link.
    private func isStill(_ file: FileContent.Identity, at path: String) -> Bool {
        linkedAncestorReason(for: path) == nil && FileContent.identity(atPath: path) == file
    }

    /// Claims the cleaner, or throws. Nothing is cleaned unless what is done can be written down.
    private func start() throws {
        guard !isRunning else { throw CleanerError.alreadyRunning }
        do {
            try log.prepare()
        } catch {
            throw CleanerError.logUnavailable(error.localizedDescription)
        }
        isRunning = true
    }

    /// Adds what happened to `item` to the report and the log, and tells the caller.
    private func record(
        _ outcome: Outcome, of item: ScanItem, in report: inout CleanReport, onEvent: @Sendable (CleanEvent) -> Void
    ) {
        switch outcome {
        case .done:
            switch item.method {
            case .delete: report.deletedBytes += item.size.bytes
            case .trash: report.trashedBytes += item.size.bytes
            case .simctl: report.simctlBytes += item.size.bytes
            }
            write(item, action: item.method.rawValue, result: "ok", message: nil, into: &report)
            onEvent(.finished(item, bytes: item.size.bytes))
        case .skipped(let reason, let logMessage):
            report.skipped[item.id] = reason
            write(item, action: "skip", result: "skipped", message: logMessage, into: &report)
            onEvent(.skipped(item, reason: reason))
        case .failed(let message, let isPermission):
            report.failed[item.id] = message
            if isPermission { report.permissionDenied.insert(item.id) }
            write(item, action: item.method.rawValue, result: "failed", message: message, into: &report)
            onEvent(.failed(item, message: message))
        }
    }

    // MARK: - One item

    private enum Outcome {
        case done
        /// `logMessage` is what goes into the log; it differs from `reason` for `SafetyGuard` denials.
        case skipped(reason: String, logMessage: String)
        case failed(String, isPermission: Bool)

        static func failure(_ error: any Error) -> Outcome {
            .failed(error.localizedDescription, isPermission: isPermissionError(error))
        }

        /// Whether `error`, or one it was made from, says that something is not permitted.
        private static func isPermissionError(_ error: any Error) -> Bool {
            let error = error as NSError
            let codes = switch error.domain {
            case NSCocoaErrorDomain: [NSFileReadNoPermissionError, NSFileWriteNoPermissionError]
            case NSPOSIXErrorDomain: [Int(EPERM), Int(EACCES)]
            case NSOSStatusErrorDomain: [-5000, -54] // afpAccessDenied, permErr
            default: [Int]()
            }
            return codes.contains(error.code) || error.underlyingErrors.contains(where: isPermissionError)
        }

        static func skip(_ reason: String) -> Outcome { .skipped(reason: reason, logMessage: reason) }
    }

    private func clean(_ item: ScanItem, rechecks: inout RecheckCache) async -> Outcome {
        let url = item.url
        let path = url.path

        // 1 and 2. A plain path, and still there.
        if let reason = Self.unusableReason(for: url) { return .skip(reason) }

        // 3. Rule and locks, evaluated now.
        let rule = rules.first { $0.id == item.ruleID }
        if let rule {
            guard rule.method == item.method else { return .skip("Clean method does not match its rule") }
            if let lock = currentLock(on: item, rule: rule) { return .skip(lock.label) }
        } else if !(item.method == .trash && item.ruleID == Self.largeFilesRuleID) {
            return .skip("Unknown rule")
        }

        switch item.method {
        case .simctl:
            guard let rule else { return .skip("Unknown rule") } // handled above; keeps the rule non-optional
            return await deleteSimulator(item, rule: rule, rechecks: &rechecks)
        case .delete, .trash:
            // 5. A permanent deletion must still be something its rule finds.
            var isCatalogItem = false
            if item.method == .delete {
                guard let rule else { return .skip("Unknown rule") } // handled above
                guard case .found(let paths, _) = await rechecks.result(of: rule, in: env) else {
                    return .skip("Could not re-check rule")
                }
                isCatalogItem = paths.contains(Self.lexicalComponents(of: path))
            }

            // 6. Locks again: one may have appeared while `discover` ran.
            if let rule, let lock = currentLock(on: item, rule: rule) { return .skip(lock.label) }

            // 7. Every folder from home down to the item's parent is a real folder.
            if let reason = linkedAncestorReason(for: path) { return .skip(reason) }

            // 8. SafetyGuard on exactly this URL, then act on it with no suspension point in between.
            if case .denied(let reason) = safetyGuard.check(url, method: item.method, isCatalogItem: isCatalogItem) {
                return .skipped(reason: reason, logMessage: "SafetyGuard: \(reason)")
            }
            return Self.attempt(on: path) {
                if item.method == .delete {
                    try Self.remove(url, unlockingFolders: rule?.unlocksReadOnlyFolders ?? false)
                } else {
                    try env.trasher.trash(url)
                }
            }
        }
    }

    /// Runs the action on the item at `path`, which has passed every check.
    private static func attempt(on path: String, _ action: () throws -> Void) -> Outcome {
        do {
            try action()
            return .done
        } catch let error as CocoaError where error.code == .fileNoSuchFile {
            // Gone as a whole: it vanished since step 2. Still there: only part of it went, which is a failure.
            if let reason = missingReason(at: path) { return .skip(reason) }
            return .failure(error)
        } catch {
            return .failure(error)
        }
    }

    /// One item of an uninstall (the app or a leftover) or one duplicate, whichever `ruleID` says it has to be. `refusal`
    /// is the last check, with nothing between it and the move.
    private func trash(_ item: ScanItem, ofRule ruleID: String, refusal: () -> String?) -> Outcome {
        if let reason = Self.unusableReason(for: item.url) { return .skip(reason) }
        guard item.ruleID == ruleID, item.method == .trash else { return .skip("Unknown rule") }
        let processes = env.processes
        if let lock = item.locks.lazy.compactMap({ $0.evaluate(processes) }).first { return .skip(lock.label) }
        if let reason = linkedAncestorReason(for: item.url.path) { return .skip(reason) }
        if let reason = refusal() { return .skip(reason) }
        return Self.attempt(on: item.url.path) { try env.trasher.trash(item.url) }
    }

    /// Step 4: a simulator is deleted by UDID, and only one that `simctl` still lists.
    private func deleteSimulator(_ item: ScanItem, rule: CleanupRule, rechecks: inout RecheckCache) async -> Outcome {
        guard let udid = item.simulatorUDID else { return .skip("Missing simulator UDID") }
        // Only a real UDID: `simctl delete` also accepts `all` and `unavailable`.
        guard UUID(uuidString: udid) != nil else { return .skip("Invalid simulator UDID") }
        guard case .found(_, let udids) = await rechecks.result(of: rule, in: env) else {
            return .skip("Could not re-check rule")
        }
        guard udids.contains(udid) else { return .skip("Not found by a cleanup rule") }
        if let lock = currentLock(on: item, rule: rule) { return .skip(lock.label) } // may have appeared during `discover`
        do {
            try await env.simulators.delete(udid: udid)
            return .done
        } catch {
            return .failure(error)
        }
    }

    // MARK: - Deleting

    /// Deletes the item at `url`. With `unlockingFolders`, a deletion that fails for lack of permission is tried once
    /// more after the folders of the item have been made writable for their owner.
    private static func remove(_ url: URL, unlockingFolders: Bool) throws {
        do {
            try FileManager.default.removeItem(at: url)
        } catch let error as CocoaError where unlockingFolders && error.code == .fileWriteNoPermission {
            makeFoldersWritable(at: url.path)
            try FileManager.default.removeItem(at: url)
        }
    }

    /// Gives the owner `rwx` on the folder at `path` and every folder below it, parents first. Links are neither
    /// followed nor changed. What cannot be changed is left as it is: the deletion that follows reports it.
    private static func makeFoldersWritable(at path: String) {
        var info = stat()
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return }
        if info.st_mode & S_IRWXU != S_IRWXU {
            fchmodat(AT_FDCWD, path, (info.st_mode & 0o7777) | S_IRWXU, AT_SYMLINK_NOFOLLOW)
        }
        for name in (try? FileManager.default.contentsOfDirectory(atPath: path)) ?? [] {
            makeFoldersWritable(at: path + "/" + name)
        }
    }

    // MARK: - Checks

    /// What locks `item` right now: one of its rule's locks, or one of its own.
    private func currentLock(on item: ScanItem, rule: CleanupRule) -> LockReason? {
        let processes = env.processes
        return (rule.locks + item.locks).lazy.compactMap { $0.evaluate(processes) }.first
    }

    /// Why the item cannot be acted on at all: its path is not a plain one, or nothing is there (steps 1 and 2).
    private static func unusableReason(for url: URL) -> String? {
        guard url.isFileURL, !url.path.split(separator: "/").contains("..") else { return "Outside home folder" }
        // Asked of the encoded path: `path` gives a NUL as it is or as a literal `%00`, depending on the macOS version.
        guard !url.path(percentEncoded: true).contains("%00") else { return "Invalid path" }
        return missingReason(at: url.path)
    }

    /// `"No longer exists"` when nothing is at `path` (not even a link), another reason when `lstat` fails for
    /// some other cause, and `nil` when something is there.
    private static func missingReason(at path: String) -> String? {
        var info = stat()
        guard lstat(path, &info) != 0 else { return nil }
        let code = errno
        if code == ENOENT || code == ENOTDIR { return "No longer exists" }
        return "Cannot inspect item: \(String(cString: strerror(code)))"
    }

    /// Why the item must be skipped when a folder between home and the item cannot be trusted, or `nil`.
    ///
    /// Only the folders strictly below home are looked at (Ruling R14): the item itself is `SafetyGuard`'s to
    /// judge, and a path outside home is denied by it.
    private func linkedAncestorReason(for path: String) -> String? {
        let parts = Self.lexicalComponents(of: path)
        guard !homeComponents.isEmpty, parts.count > homeComponents.count, parts.starts(with: homeComponents) else {
            return nil
        }
        var ancestor = "/" + homeComponents.joined(separator: "/")
        for part in parts[homeComponents.count ..< parts.count - 1] {
            ancestor += "/" + part
            var info = stat()
            guard lstat(ancestor, &info) == 0 else {
                let code = errno
                if code == ENOENT || code == ENOTDIR { return "No longer exists" }
                return "Cannot inspect folder: \(String(cString: strerror(code)))"
            }
            if info.st_mode & S_IFMT == S_IFLNK { return "Path goes through a symbolic link" }
        }
        return nil
    }

    // MARK: - Log

    /// Logs one item. A line that cannot be written does not change what happened to the item (the action is
    /// already done); the first such failure is kept in `report.logError`.
    private func write(
        _ item: ScanItem, action: String, result: String, message: String?, into report: inout CleanReport
    ) {
        let entry = CleanLogEntry(
            timestamp: env.now(), action: action, ruleID: item.ruleID, path: item.url.path,
            bytes: item.size.bytes, result: result, message: message
        )
        do {
            try log.append(entry)
        } catch {
            if report.logError == nil { report.logError = error.localizedDescription }
        }
    }

    /// A path split into components with `.` and empty components dropped. `..` is kept as it is: paths
    /// containing it are rejected before this is used on them.
    fileprivate static func lexicalComponents(of path: String) -> [String] {
        path.split(separator: "/").map(String.init).filter { $0 != "." }
    }
}

/// What a rule's `discover` finds when run again during a clean.
private enum Recheck {
    /// The items' paths (by component) and simulator UDIDs.
    case found(paths: Set<[String]>, udids: Set<String>)
    /// `discover` threw.
    case failed
}

/// Runs each rule's `discover` at most once per clean. A failure is remembered too.
private struct RecheckCache {
    private var results: [String: Recheck] = [:]

    mutating func result(of rule: CleanupRule, in env: CoreEnvironment) async -> Recheck {
        if let cached = results[rule.id] { return cached }
        let result: Recheck
        do {
            let found = try await rule.discover(env)
            result = .found(
                paths: Set(found.map { Cleaner.lexicalComponents(of: $0.url.path) }),
                udids: Set(found.compactMap(\.simulatorUDID))
            )
        } catch {
            result = .failed
        }
        results[rule.id] = result
        return result
    }
}
