import AppKit
import Foundation
import Observation
import CleanoriCore

/// The state of the Uninstaller screen: the installed apps with what each would leave behind, and the removal of one.
/// It never touches the disk itself: `UninstallScanner` looks and `Cleaner.uninstall` moves things to the Trash.
@MainActor @Observable
final class UninstallerModel {
    enum Phase {
        /// Nothing scanned yet.
        case idle
        case scanning(ScanProgress)
        /// The list of the last scan.
        case results
        /// An app is being moved to the Trash.
        case removing(name: String)
        /// The list again, with what the last removal did above it.
        case report(CleanReport)
    }

    private(set) var phase: Phase = .idle

    /// The apps of the last scan, the largest total first; `nil` until a scan has finished.
    private(set) var entries: [AppEntry]?
    /// Narrows the list by name or bundle ID.
    var search = ""

    /// Set when a removal could not start; the screen shows it as an alert.
    var problem: CleanProblem?
    private(set) var reportContext = CleanReportContext()
    private(set) var reportHeadline = ""

    let settings: AppSettings

    /// The environment of the last scan, so a removal checks the same folders the user was shown.
    @ObservationIgnored private var environment: CoreEnvironment?
    @ObservationIgnored private var scanTask: Task<Void, Never>?
    /// True while an app is looked at again before its sheet opens, so a second click does nothing.
    @ObservationIgnored private var isPreparing = false

    init(settings: AppSettings) {
        self.settings = settings
    }

    // MARK: - State

    var isScanning: Bool {
        if case .scanning = phase { return true }
        return false
    }

    var isRemoving: Bool {
        if case .removing = phase { return true }
        return false
    }

    /// The apps that match the search field; all of them when it is empty.
    var visibleEntries: [AppEntry] {
        let words = search.trimmingCharacters(in: .whitespaces)
        guard !words.isEmpty else { return entries ?? [] }
        return (entries ?? []).filter {
            $0.app.displayName.localizedCaseInsensitiveContains(words) || $0.app.bundleID.localizedCaseInsensitiveContains(words)
        }
    }

    // MARK: - Scanning

    /// Lists the apps again. A running scan is joined, and nothing starts while an app is being removed.
    func scan() async {
        if let scanTask {
            await scanTask.value
            return
        }
        guard !isRemoving else { return }
        phase = .scanning(ScanProgress(itemsScanned: 0, currentPath: ""))
        let task = Task { await self.performScan() }
        scanTask = task
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    /// Stops the running scan. The screen goes back to the earlier list, or to the start.
    func cancelScan() {
        scanTask?.cancel()
    }

    private func performScan() async {
        defer { scanTask = nil }
        let env = settings.makeEnvironment()
        let relay = ProgressRelay()
        let ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                guard let progress = relay.take() else { continue }
                self?.show(progress)
            }
        }
        defer { ticker.cancel() }

        do {
            entries = try await UninstallScanner(env: env).scan { relay.store($0) }
            environment = env
            phase = .results
        } catch {
            // Only cancelling ends a scan early.
            phase = entries == nil ? .idle : .results
        }
    }

    private func show(_ progress: ScanProgress) {
        if case .scanning = phase { phase = .scanning(progress) }
    }

    /// Reads again which apps are running, so quitting one makes its row usable. Called when Cleanori becomes active.
    func refreshLocks() {
        guard let environment, let entries, !isScanning, !isRemoving else { return }
        self.entries = UninstallScanner(env: environment).withCurrentLocks(entries)
    }

    // MARK: - Finder

    func reveal(_ urls: [URL]) {
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    // MARK: - Removing

    /// The entry the confirmation sheet should show for `entry`, looked at again now: the list can be hours old, and since
    /// then the app may have been opened or updated, or a second copy installed that uses the same data. The list gets
    /// the new entry too. `nil` when there is nothing to confirm: the app is gone (an alert says so) or cannot be removed
    /// (its row says why).
    func prepareRemoval(of entry: AppEntry) async -> AppEntry? {
        guard let environment, !isPreparing, !isScanning, !isRemoving else { return nil }
        isPreparing = true
        defer { isPreparing = false }
        guard let fresh = try? await UninstallScanner(env: environment).refresh(entry) else {
            entries?.removeAll { $0.id == entry.id }
            problem = CleanProblem(
                title: "\(entry.app.displayName) is already gone",
                message: "It is not in its Applications folder any more. What it left in your home folder is still there: put the app back to remove both together."
            )
            return nil
        }
        guard let index = entries?.firstIndex(where: { $0.id == entry.id }) else { return nil }
        entries?[index] = fresh
        return fresh.item.lock == nil ? fresh : nil
    }

    /// The leftovers macOS may not let Cleanori move, by ID, because it lacks Full Disk Access. Empty when it has it.
    func leftoversNeedingFullDiskAccess(of entry: AppEntry) -> Set<String> {
        guard let home = environment?.home, !FullDiskAccess.isGranted(home: home) else { return [] }
        return Set(entry.leftovers.filter { FullDiskAccess.isNeeded(toMove: $0.url, home: home) }.map(\.id))
    }

    /// Moves the app of `entry` and `leftovers`, the ones that were ticked in the sheet, to the Trash. What the sheet
    /// showed is what is passed on; `Cleaner` checks each item again and leaves the leftovers alone if the app stays.
    func remove(_ entry: AppEntry, leftovers: [ScanItem]) async {
        let previous = phase
        switch previous {
        case .results, .report: break
        case .idle, .scanning, .removing: return
        }
        // Not listed any more: it was removed already, and this is a second click.
        guard let env = environment, entries?.contains(where: { $0.id == entry.id }) == true else { return }

        phase = .removing(name: entry.app.displayName)
        let report: CleanReport
        do {
            report = try await Cleaner(env: env, log: settings.makeCleanLog()).uninstall(entry, leftovers: leftovers)
        } catch CleanerError.logUnavailable(let message) {
            phase = previous
            problem = CleanProblem(title: "Can't write the cleanup log", message: "\(message)\n\nNothing was removed.")
            return
        } catch {
            phase = previous
            problem = CleanProblem(title: "Couldn't remove \(entry.app.displayName)", message: error.localizedDescription)
            return
        }

        let appFailure = report.failed[entry.item.id], appSkip = report.skipped[entry.item.id]
        let isRemoved = appFailure == nil && appSkip == nil
        let stayed = leftovers.filter { report.failed[$0.id] != nil || report.skipped[$0.id] != nil }
        let moved = [entry.item] + leftovers.filter { item in !stayed.contains { $0.id == item.id } }
        let size = report.trashedBytes.sizeText(approximate: moved.contains { $0.size.isApproximate })
        reportHeadline = isRemoved
            ? "\(entry.app.displayName) · \(size) moved to Trash" : "\(entry.app.displayName) was not removed"
        let permission = report.missingPermission(home: env.home, app: entry.item.id)
        let note: String? = if permission == .appManagement {
            "macOS did not allow it. Turn Cleanori on under App Management, then try again."
        } else if let appFailure {
            appFailure
        } else if let appSkip {
            "\(appSkip). Its leftovers were left alone."
        } else if permission == .fullDiskAccess {
            "macOS protects what stayed from apps without Full Disk Access. You can still delete it in Finder."
        } else {
            nil
        }
        reportContext = CleanReportContext(
            names: Dictionary(([entry.item] + leftovers).map { ($0.id, $0.displayName) }, uniquingKeysWith: { first, _ in first }),
            note: note,
            isProblem: !isRemoved,
            // The app's row is gone after this, so this is where to get at what could not be moved.
            stayed: isRemoved ? stayed.map(\.url).filter { (try? $0.checkResourceIsReachable()) == true } : [],
            permission: permission
        )
        if isRemoved { entries?.removeAll { $0.id == entry.id } }
        phase = .report(report)
    }

    func dismissReport() {
        if case .report = phase { phase = .results }
    }
}
