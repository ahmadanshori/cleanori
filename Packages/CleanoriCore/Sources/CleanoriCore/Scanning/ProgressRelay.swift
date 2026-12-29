import Synchronization

/// Passes progress on to the caller and never lets the count go down, whoever reports it.
final class ProgressRelay: Sendable {
    private let forward: @Sendable (ScanProgress) -> Void
    private let highestReported = Mutex(0)

    init(_ forward: @escaping @Sendable (ScanProgress) -> Void) {
        self.forward = forward
    }

    /// The largest count reported so far.
    var highest: Int { highestReported.withLock { $0 } }

    func report(_ count: Int, path: String) {
        let isNew = highestReported.withLock { highest in
            guard count > highest else { return false }
            highest = count
            return true
        }
        if isNew { forward(ScanProgress(itemsScanned: count, currentPath: path)) }
    }
}
