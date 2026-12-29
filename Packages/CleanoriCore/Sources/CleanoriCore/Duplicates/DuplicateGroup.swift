import Foundation

/// One of the files that have the same content.
public struct DuplicateCopy: Sendable, Identifiable, Equatable {
    /// The path, which is unique within one result.
    public let id: String
    public let url: URL
    public let created: Date?
    /// Space used on disk.
    public let bytes: Int64
    /// The same for copies that share their space on disk (APFS clones), which is how Finder duplicates a file.
    public let storageID: String
    /// The file has another name somewhere (a hard link), so its space stays in use when this one goes.
    public let hasOtherLinks: Bool
    /// Set when `SafetyGuard` would refuse to move the copy to the Trash. It is still listed.
    public let lock: LockReason?

    public init(url: URL, created: Date?, bytes: Int64, storageID: String, hasOtherLinks: Bool, lock: LockReason?) {
        id = url.path
        self.url = url
        self.created = created
        self.bytes = bytes
        self.storageID = storageID
        self.hasOtherLinks = hasOtherLinks
        self.lock = lock
    }
}

/// Files with exactly the same content, whatever their names.
public struct DuplicateGroup: Sendable, Identifiable, Equatable {
    /// The SHA-256 of the content, in hex.
    public let id: String
    /// Oldest first. At least two in what a scan returns.
    public let copies: [DuplicateCopy]
    /// The most that can be freed while one copy stays.
    public let reclaimableBytes: Int64

    public init(id: String, copies: [DuplicateCopy]) {
        self.id = id
        self.copies = copies
        let movable = copies.filter { $0.lock == nil }
        let all = Self.freedBytes(removing: Set(movable.map(\.id)), from: copies)
        if movable.count < copies.count {
            reclaimableBytes = all // a locked copy stays in any case
        } else {
            // Keeping any copy keeps its whole storage, so the cheapest one to keep decides.
            let storages = Dictionary(grouping: copies, by: \.storageID).values
            reclaimableBytes = all - (storages.map(Self.bytesInUse).min() ?? 0)
        }
    }

    /// What removing the copies `ids` frees. Copies that share their space free it once, and only when all of them go.
    public func freedBytes(removing ids: Set<String>) -> Int64 {
        Self.freedBytes(removing: ids, from: copies)
    }

    /// Whether removing `copy` alone frees nothing, because another file uses the same space.
    public func sharesSpace(_ copy: DuplicateCopy) -> Bool {
        copy.hasOtherLinks || copies.contains { $0.id != copy.id && $0.storageID == copy.storageID }
    }

    private static func freedBytes(removing ids: Set<String>, from copies: [DuplicateCopy]) -> Int64 {
        Dictionary(grouping: copies, by: \.storageID).values
            .filter { storage in storage.allSatisfy { ids.contains($0.id) } }
            .reduce(0) { $0 + bytesInUse($1) }
    }

    /// What goes when every copy in one storage goes: nothing if a hard link elsewhere still holds it.
    private static func bytesInUse(_ storage: [DuplicateCopy]) -> Int64 {
        storage.contains(where: \.hasOtherLinks) ? 0 : storage.map(\.bytes).max() ?? 0
    }
}
