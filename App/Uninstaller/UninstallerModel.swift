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

    // MARK: - Finder

    func reveal(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    // MARK: - Removing

    /// Moves the app of `entry` and `leftovers`, the ones that were ticked in the sheet, to the Trash. What the sheet
    /// showed is what is passed on; `Cleaner` checks each item again and leaves the leftovers alone if the app stays.
    func remove(_ entry: AppEntry, leftovers: [ScanItem]) async {
        let previous = phase
        switch previous {
        case .results, .report: break
        case .idle, .scanning, .removing: return
        }
        guard let env = environment else { return }

        phase = .removing(name: entry.app.displayName)
        let report: CleanReport
        do {
            report = try await Cleaner(env: env, log: settings.makeCleanLog()).uninstall(entry.item, leftovers: leftovers)
        } catch CleanerError.logUnavailable(let message) {
            phase = previous
            problem = CleanProblem(title: "Can't write the cleanup log", message: "\(message)\n\nNothing was removed.")
            return
        } catch {
            phase = previous
            problem = CleanProblem(title: "Couldn't remove \(entry.app.displayName)", message: error.localizedDescription)
            return
        }

        let isRemoved = report.failed[entry.item.id] == nil && report.skipped[entry.item.id] == nil
        let moved = [entry.item] + leftovers.filter { report.failed[$0.id] == nil && report.skipped[$0.id] == nil }
        let size = report.trashedBytes.sizeText(approximate: moved.contains { $0.size.isApproximate })
        reportHeadline = isRemoved
            ? "\(entry.app.displayName) · \(size) moved to Trash" : "\(entry.app.displayName) was not removed"
        reportContext = CleanReportContext(
            names: Dictionary(([entry.item] + leftovers).map { ($0.id, $0.displayName) }, uniquingKeysWith: { first, _ in first }),
            note: report.failed[entry.item.id] == nil
                ? nil : "If macOS did not allow it, look under Privacy & Security › App Management in System Settings."
        )
        if isRemoved { entries?.removeAll { $0.id == entry.id } }
        phase = .report(report)
    }

    func dismissReport() {
        if case .report = phase { phase = .results }
    }
}
