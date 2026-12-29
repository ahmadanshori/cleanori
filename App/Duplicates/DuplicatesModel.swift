import AppKit
import CleanoriCore
import Foundation
import Observation

/// The state of the Duplicates screen: the groups of equal files the last scan found and which copies are ticked. It
/// never touches the disk itself: `DuplicateFinder` looks and `Cleaner.removeDuplicates` moves copies to the Trash.
@MainActor @Observable
final class DuplicatesModel {
    enum Phase {
        /// Nothing scanned yet.
        case idle
        case scanning(ScanProgress)
        /// The list of the last scan.
        case results
        /// Copies are being checked once more and moved to the Trash.
        case cleaning(done: Int, total: Int)
        /// The list again, with what the last move did above it.
        case report(CleanReport)
    }

    /// What the confirmation sheet shows, and exactly what is acted on if the user confirms.
    struct Request: Identifiable {
        let id = UUID()
        let removals: [DuplicateRemoval]

        var count: Int { removals.reduce(0) { $0 + $1.ids.count } }
        var freedBytes: Int64 { removals.reduce(0) { $0 + $1.freedBytes } }
    }

    private(set) var phase: Phase = .idle
    /// What the last scan found, the most to free first; `nil` until a scan has finished.
    private(set) var groups: [DuplicateGroup]?
    /// Folders the last scan could not look into.
    private(set) var unreadableFolders = 0
    private(set) var selection = DuplicateSelection()
    /// The size of each copy being moved, for the bubbles that pop as they are done.
    private(set) var cleaningSizes: [Int64] = []

    /// Set when a scan or a move could not run; the screen shows it as an alert.
    var problem: CleanProblem?
    private(set) var reportContext = CleanReportContext()
    private(set) var reportHeadline = ""

    let settings: AppSettings

    /// The environment of the last scan, so a move checks the same folders the user was shown.
    @ObservationIgnored private var environment: CoreEnvironment?
    @ObservationIgnored private var scanTask: Task<Void, Never>?
    @ObservationIgnored private var removeTask: Task<CleanReport, any Error>?

    init(settings: AppSettings) {
        self.settings = settings
    }

    // MARK: - State

    var isCleaning: Bool {
        if case .cleaning = phase { return true }
        return false
    }

    var reclaimableBytes: Int64 { (groups ?? []).reduce(0) { $0 + $1.reclaimableBytes } }

    /// What is ticked now, for the bottom bar and the sheet; `nil` when nothing is, or the list is not showing.
    var request: Request? {
        switch phase {
        case .results, .report: break
        case .idle, .scanning, .cleaning: return nil
        }
        let removals = selection.removals(in: groups ?? [])
        return removals.isEmpty ? nil : Request(removals: removals)
    }

    // MARK: - Scanning

    /// Looks for duplicates. A running scan is joined, and nothing starts while copies are being moved.
    func scan() async {
        if let scanTask {
            await scanTask.value
            return
        }
        guard !isCleaning else { return }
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
            let found = try await DuplicateFinder(env: env).find { relay.store($0) }
            environment = env
            groups = found.groups
            unreadableFolders = found.unreadableFolders
            selection.prune(to: found.groups)
            phase = .results
        } catch {
            phase = groups == nil ? .idle : .results
            if !(error is CancellationError) {
                problem = CleanProblem(title: "Couldn't look for duplicates", message: error.localizedDescription)
            }
        }
    }

    private func show(_ progress: ScanProgress) {
        if case .scanning = phase { phase = .scanning(progress) }
    }

    // MARK: - Selection

    func toggle(_ copy: DuplicateCopy, in group: DuplicateGroup) { selection.toggle(copy, in: group) }
    func selectAllButOldest() { selection.selectAllButOldest(in: groups ?? []) }
    func clearSelection() { selection.clear() }

    // MARK: - Finder

    func reveal(_ copy: DuplicateCopy) {
        NSWorkspace.shared.activateFileViewerSelecting([copy.url])
    }

    /// "~/Movies/Holiday.mov"
    func displayPath(of copy: DuplicateCopy) -> String {
        copy.url.path.abbreviatingHome(environment?.home.path ?? "")
    }

    // MARK: - Moving to the Trash

    /// Moves the copies of `request`, the ones the confirmation sheet showed, to the Trash. `Cleaner` reads the copy that
    /// stays, and each one that goes, once more before anything moves.
    func remove(_ request: Request) async {
        if let scanTask { await scanTask.value }
        let previous = phase
        switch previous {
        case .results, .report: break
        case .idle, .scanning, .cleaning: return
        }
        guard let env = environment else { return }

        let chosen = request.removals.flatMap { removal in removal.group.copies.filter { removal.ids.contains($0.id) } }
        let total = chosen.count
        cleaningSizes = chosen.map(\.bytes)
        phase = .cleaning(done: 0, total: total)
        let counter = EventCounter()
        let cleaner = Cleaner(env: env, log: settings.makeCleanLog())
        let onEvent: @Sendable (CleanEvent) -> Void = { [weak self] event in
            if case .started = event { return }
            let done = counter.next()
            Task { @MainActor in self?.noteMoved(done, of: total) }
        }
        let task = Task { try await cleaner.removeDuplicates(request.removals, onEvent: onEvent) }
        removeTask = task
        defer { removeTask = nil }
        let report: CleanReport
        do {
            report = try await task.value
        } catch CleanerError.logUnavailable(let message) {
            phase = previous
            problem = CleanProblem(title: "Can't write the cleanup log", message: "\(message)\n\nNothing was moved.")
            return
        } catch {
            phase = previous
            problem = CleanProblem(title: "Couldn't move to the Trash", message: error.localizedDescription)
            return
        }

        let moved = chosen.filter { report.skipped[$0.itemID] == nil && report.failed[$0.itemID] == nil }
        reportContext = CleanReportContext(
            names: Dictionary(chosen.map { ($0.itemID, displayPath(of: $0)) }, uniquingKeysWith: { first, _ in first }),
            isProblem: moved.isEmpty,
            permission: report.missingPermission(home: env.home)
        )
        reportHeadline = moved.isEmpty
            ? "Nothing was moved to Trash"
            : "\(moved.count.copiesText) moved to Trash · emptying it frees \(report.trashedBytes.fileSizeText)"
        updateList(after: request)
        phase = .report(report)
    }

    /// Stops moving. The copy being checked and those after it stay where they are, and the report says so.
    func cancelRemoval() {
        removeTask?.cancel()
    }

    private func noteMoved(_ done: Int, of total: Int) {
        if case .cleaning(let shown, _) = phase, done > shown { phase = .cleaning(done: done, total: total) }
    }

    /// Looks again at the files of every group that was in `request`: what was moved, is gone or has changed leaves the list,
    /// the copy that was to stay included, and so does a group with no copies any more.
    private func updateList(after request: Request) {
        let touched = Set(request.removals.map(\.group.id))
        groups = groups?.compactMap { touched.contains($0.id) ? $0.stillIntact() : $0 }
        selection.prune(to: groups ?? [])
    }

    func dismissReport() {
        if case .report = phase { phase = .results }
    }
}

extension Int {
    /// "1 copy", "3 copies"
    var copiesText: String { self == 1 ? "1 copy" : "\(self) copies" }
}
