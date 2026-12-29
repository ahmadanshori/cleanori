import Foundation

/// The rule ID duplicates have in the clean log and in a `CleanReport`. It is not a catalog rule.
public enum DuplicateRule {
    public static let id = "duplicates"

    /// Whether `url` lies in the library of Music, iTunes or TV. Those apps lose track of a file that is taken away, so its
    /// copies there are locked like those in Pictures.
    static func isInMediaLibrary(_ url: URL, home: URL) -> Bool {
        func parts(_ url: URL) -> [String] { url.path.lowercased().split(separator: "/").map(String.init) }
        let path = parts(url)
        return [["music", "music"], ["music", "itunes"], ["movies", "tv"]].contains { path.starts(with: parts(home) + $0) }
    }
}

extension DuplicateCopy {
    /// The ID a `CleanReport` names the copy by (`ScanItem.id`).
    public var itemID: String { "\(DuplicateRule.id)|\(url.path)" }
}

/// Copies of one group that the user wants gone.
public struct DuplicateRemoval: Sendable, Equatable {
    public let group: DuplicateGroup
    /// The IDs of the copies to remove. `Cleaner` refuses when these are all of them.
    public let ids: Set<String>

    public init(group: DuplicateGroup, ids: Set<String>) {
        self.group = group
        self.ids = ids
    }

    public var freedBytes: Int64 { group.freedBytes(removing: ids) }
}

/// Which copies are ticked. At least one copy of every group always stays unticked, and a locked one is never ticked.
public struct DuplicateSelection: Sendable, Equatable {
    public private(set) var ids: Set<String> = []

    public init() {}

    /// A ticked copy can always be unticked. Another can be ticked while it is not the last one left.
    public func canToggle(_ copy: DuplicateCopy, in group: DuplicateGroup) -> Bool {
        if ids.contains(copy.id) { return true }
        return copy.lock == nil && group.copies.contains { $0.id != copy.id && !ids.contains($0.id) }
    }

    public mutating func toggle(_ copy: DuplicateCopy, in group: DuplicateGroup) {
        guard canToggle(copy, in: group) else { return }
        if ids.remove(copy.id) == nil { ids.insert(copy.id) }
    }

    /// Ticks every copy but the oldest of its group, instead of what was ticked before.
    public mutating func selectAllButOldest(in groups: [DuplicateGroup]) {
        ids = Set(groups.flatMap { $0.copies.dropFirst().filter { $0.lock == nil }.map(\.id) })
    }

    public mutating func clear() { ids = [] }

    /// Keeps the ticks that still make sense for `groups`. A group that lost its unticked copies loses its ticks: which
    /// copy should stay is for the user to say again.
    public mutating func prune(to groups: [DuplicateGroup]) {
        ids = Set(groups.flatMap { group -> [String] in
            let ticked = group.copies.filter { $0.lock == nil && ids.contains($0.id) }
            return ticked.count < group.copies.count ? ticked.map(\.id) : []
        })
    }

    /// What is ticked, group by group.
    public func removals(in groups: [DuplicateGroup]) -> [DuplicateRemoval] {
        groups.compactMap { group in
            let ticked = ids.intersection(group.copies.map(\.id))
            return ticked.isEmpty ? nil : DuplicateRemoval(group: group, ids: ticked)
        }
    }
}
