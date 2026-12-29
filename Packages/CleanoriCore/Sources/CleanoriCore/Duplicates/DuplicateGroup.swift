import Foundation

/// One of the files that have the same content.
public struct DuplicateCopy: Sendable, Identifiable, Equatable {
    /// The path, which is unique within one result.
    public let id: String
    public let url: URL
    public let created: Date?
    /// Space used on disk.
    public let bytes: Int64
    /// What removing only this copy frees: less than `bytes`, usually nothing, when any other file uses the same space.
    public let freesAlone: Int64
    /// The same for copies that share their space on disk (APFS clones), which is how Finder duplicates a file.
    public let storageID: String
    /// A file that is not in the group shares the space too, so it stays in use even when all copies here go.
    public let isSharedOutside: Bool
    /// Set when the copy must not be moved to the Trash. It is still listed.
    public let lock: LockReason?
    /// The file the scan read; `nil` for a copy that no scan made.
    let version: FileContent.Identity?

    public init(
        url: URL, created: Date?, bytes: Int64, freesAlone: Int64? = nil, storageID: String, isSharedOutside: Bool = false,
        lock: LockReason? = nil
    ) {
        self.init(
            url: url, created: created, bytes: bytes, freesAlone: freesAlone ?? bytes, storageID: storageID,
            isSharedOutside: isSharedOutside, lock: lock, version: nil
        )
    }

    init(
        url: URL, created: Date?, bytes: Int64, freesAlone: Int64, storageID: String, isSharedOutside: Bool,
        lock: LockReason?, version: FileContent.Identity?
    ) {
        id = url.path
        self.url = url
        self.created = created
        self.bytes = bytes
        self.freesAlone = freesAlone
        self.storageID = storageID
        self.isSharedOutside = isSharedOutside
        self.lock = lock
        self.version = version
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

    /// Whether another file, in this group or not, uses the same space as `copy`.
    public func sharesSpace(_ copy: DuplicateCopy) -> Bool {
        copy.isSharedOutside || copy.freesAlone < copy.bytes
            || copies.contains { $0.id != copy.id && $0.storageID == copy.storageID }
    }

    /// The group with only the copies that are still the files the scan read; `nil` when fewer than two are. It looks at
    /// the files' dates and sizes and reads nothing.
    public func stillIntact() -> DuplicateGroup? {
        let left = copies.filter { copy in
            guard let version = copy.version else { return true }
            return FileContent.identity(atPath: copy.url.path)?.isSameVersion(as: version) == true
        }
        if left.count == copies.count { return self }
        return left.count > 1 ? DuplicateGroup(id: id, copies: left) : nil
    }

    private static func freedBytes(removing ids: Set<String>, from copies: [DuplicateCopy]) -> Int64 {
        Dictionary(grouping: copies, by: \.storageID).values
            .filter { storage in storage.allSatisfy { ids.contains($0.id) } }
            .reduce(0) { $0 + bytesInUse($1) }
    }

    /// What goes when every copy in one storage goes: only what is each one's own if a file elsewhere holds the rest.
    private static func bytesInUse(_ storage: [DuplicateCopy]) -> Int64 {
        storage.count == 1 || storage.contains(where: \.isSharedOutside)
            ? storage.reduce(0) { $0 + $1.freesAlone } : storage.map(\.bytes).max() ?? 0
    }
}
