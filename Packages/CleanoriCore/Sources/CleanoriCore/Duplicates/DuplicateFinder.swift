import Foundation

/// What a scan for duplicates found.
public struct DuplicateScan: Sendable {
    /// The files with the same content, those that can free the most first.
    public let groups: [DuplicateGroup]
    /// Folders that could not be looked into, usually because macOS was not allowed to let Cleanori in.
    public let unreadableFolders: Int
}

/// Finds the files in the home folder that have exactly the same content.
///
/// - Files of the same size are compared by the SHA-256 of all of their content, so names play no part and a match is
///   a match. Most files of the same size already differ in their first bytes, so those are compared before anything is
///   read whole.
/// - Not looked at: `Library` directly in the home folder, hidden files and folders, `node_modules`, packages, links, and
///   project folders (`CoreEnvironment.projectRoots`, and any folder that looks like one, see `isProject`). Copies inside
///   a project are nearly always meant to be there. The same goes for folders that a tool or an app keeps in its own order
///   (Python and Conda environments, Zotero, Calibre), and for other volumes mounted in the home folder.
/// - Copies in the libraries of Music, iTunes and TV are listed but locked, and so is what `SafetyGuard` would refuse.
/// - A file or folder that is only in iCloud is neither read nor entered, so a scan never downloads anything.
/// - Two hard links to one file are one file.
/// - What cannot be read, or changes while it is read, is left out. It never stops the scan.
/// - Cancelling the task running `find` ends it with `CancellationError`.
public struct DuplicateFinder: Sendable {
    private let env: CoreEnvironment
    private let isOnlyInCloud: @Sendable (URL) -> Bool
    private let safety: SafetyGuard
    private let projectRoots: Set<String>
    /// The volume a folder is on. Tests set their own.
    var device: @Sendable (URL) -> dev_t? = { url in
        var info = stat()
        return lstat(url.path, &info) == 0 ? info.st_dev : nil
    }

    /// `isOnlyInCloud` tells whether a file or folder would have to be downloaded first. Tests pass their own, because
    /// only macOS can make such a file.
    public init(env: CoreEnvironment, isOnlyInCloud: @escaping @Sendable (URL) -> Bool = DuplicateFinder.isDataless) {
        self.env = env
        self.isOnlyInCloud = isOnlyInCloud
        safety = SafetyGuard(home: env.home)
        projectRoots = Set(env.projectRoots.map { Self.comparable($0) })
    }

    /// Whether macOS keeps only a placeholder of what is at `url`.
    public static let isDataless: @Sendable (URL) -> Bool = { url in
        var info = stat()
        return lstat(url.path, &info) == 0 && FileContent.isDataless(info)
    }

    /// Looks for files of at least `minBytes` that have the same content.
    ///
    /// `progress` is told how many entries have been visited, every 2,000 entries, and each file that is read.
    public func find(
        minBytes: Int64 = 1_000_000, progress: (@Sendable (ScanProgress) -> Void)? = nil
    ) async throws -> DuplicateScan {
        let counter = Counter(relay: progress.map(ProgressRelay.init))
        let walk = try walkHome(minBytes: minBytes, counter: counter)
        var sets = Array(Dictionary(grouping: walk.files, by: \.identity.size).values)
        for limit in [Self.firstBytes, .max] {
            sets = try await split(sets.filter { $0.count > 1 }, byFirst: limit, counter: counter)
        }
        let groups = sets.filter { $0.count > 1 }.map(makeGroup).sorted {
            $0.reclaimableBytes != $1.reclaimableBytes
                ? $0.reclaimableBytes > $1.reclaimableBytes : $0.copies[0].id < $1.copies[0].id
        }
        return DuplicateScan(groups: groups, unreadableFolders: walk.unreadableFolders)
    }

    // MARK: - Walking

    private static let firstBytes = 1 << 16
    private static let skippedAnywhere: Set<String> = ["node_modules"]
    /// Folders macOS makes in every home. A stray project file in one says nothing about the rest of what is in it.
    private static let standardFolders: Set<String> = [
        "Desktop", "Documents", "Downloads", "Movies", "Music", "Pictures", "Public",
    ]
    // The names below are in lower case; what is found is compared without regard to case.
    private static let repositories: Set<String> = [".git", ".hg", ".svn"]
    private static let projectFiles: Set<String> = [
        "package.json", "package.swift", "cargo.toml", "pubspec.yaml", "go.mod", "pyproject.toml", "requirements.txt",
        "setup.py", "composer.json", "gemfile", "pom.xml", "cmakelists.txt", "makefile",
        "settings.gradle", "settings.gradle.kts", "build.gradle", "build.gradle.kts",
        // Not projects, but kept in order by a tool or an app: Python, Conda, Zotero, Calibre.
        "pyvenv.cfg", "conda-meta", "zotero.sqlite", "metadata.db",
    ]
    /// Documents that are folders. macOS only calls them packages while an app that says so is installed.
    private static let packageExtensions: Set<String> = [
        "app", "bundle", "framework", "photoslibrary", "aplibrary", "lrdata", "lrlibrary", "musiclibrary", "tvlibrary",
        "imovielibrary", "fcpbundle", "logicx", "band", "garageband", "pvm", "utm", "vmwarevm", "vbox", "sparsebundle",
        "xcarchive", "docset", "scriv", "rtfd", "pages", "numbers", "key", "playground", "dsym",
    ]
    private static let projectExtensions: Set<String> = ["xcodeproj", "xcworkspace", "sln", "uproject"]

    private static let keys: Set<URLResourceKey> = [
        .isDirectoryKey, .isSymbolicLinkKey, .isRegularFileKey, .isPackageKey, .isHiddenKey, .fileSizeKey,
    ]

    private struct Candidate: Sendable {
        let url: URL
        let identity: FileContent.Identity
        /// Space used on disk.
        let bytes: Int64
        let links: Int
        /// What was read of it so far.
        var digest = ""
    }

    /// What was visited so far. Only `find` counts, one step after the other.
    private final class Counter {
        private let relay: ProgressRelay?
        private var count = 0

        init(relay: ProgressRelay?) { self.relay = relay }

        func visited(_ url: URL) {
            count += 1
            if count % DirectorySizer.progressInterval == 0 { relay?.report(count, path: url.path) }
        }

        func reads(_ url: URL) {
            count += 1
            relay?.report(count, path: url.path)
        }
    }

    /// Every file that could have a duplicate, one path for each file.
    private func walkHome(minBytes: Int64, counter: Counter) throws -> (files: [Candidate], unreadableFolders: Int) {
        let homeDevice = device(env.home)
        var unreadable = 0
        var found: [Candidate] = []
        var folders: [(url: URL, depth: Int)] = [(env.home, 0)]
        while let (folder, depth) = folders.popLast() {
            try Task.checkCancellation()
            // Listing a folder leaves autoreleased URLs and dictionaries behind; they must not pile up over a whole home.
            autoreleasepool {
                // Foundation spells the URLs its own way (links above the folder resolved), so only their names are used.
                guard let listed = FileContent.withoutDownloads({
                    try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(Self.keys))
                }) else {
                    unreadable += 1
                    return
                }
                guard !isProject(folder, depth: depth, names: Set(listed.map { $0.lastPathComponent.lowercased() })) else { return }
                for entry in listed {
                    counter.visited(entry)
                    guard let values = try? entry.resourceValues(forKeys: Self.keys),
                          values.isSymbolicLink != true, values.isHidden != true else { continue }
                    let name = entry.lastPathComponent
                    if values.isDirectory == true {
                        let url = folder.appending(path: name, directoryHint: .isDirectory)
                        guard values.isPackage != true, !Self.packageExtensions.contains(entry.pathExtension.lowercased()),
                              !Self.skippedAnywhere.contains(name), !(depth == 0 && name == "Library"),
                              !projectRoots.contains(Self.comparable(url)), device(url) == homeDevice, !isOnlyInCloud(url)
                        else { continue }
                        folders.append((url, depth + 1))
                    } else if values.isRegularFile == true, Int64(values.fileSize ?? 0) >= minBytes {
                        let url = folder.appending(path: name, directoryHint: .notDirectory)
                        if !isOnlyInCloud(url), let candidate = Self.candidate(at: url), candidate.bytes >= minBytes {
                            found.append(candidate)
                        }
                    }
                }
            }
        }
        // By path, so that which of two hard links is listed does not depend on the order of the walk.
        var seen = Set<[UInt64]>()
        let files = found.sorted { $0.url.path < $1.url.path }.filter {
            seen.insert([UInt64(bitPattern: Int64($0.identity.device)), $0.identity.inode]).inserted
        }
        return (files, unreadable)
    }

    private static func candidate(at url: URL) -> Candidate? {
        var info = stat()
        guard lstat(url.path, &info) == 0, let identity = FileContent.identity(atPath: url.path) else { return nil }
        return Candidate(url: url, identity: identity, bytes: Int64(info.st_blocks) * 512, links: Int(info.st_nlink))
    }

    /// Whether `folder`, which holds `names` (in lower case), is a project: it holds a repository, or something that build
    /// tools look for.
    /// The home folder is never one (people keep their settings in a repository there).
    private func isProject(_ folder: URL, depth: Int, names: Set<String>) -> Bool {
        guard depth > 0 else { return false }
        if !names.isDisjoint(with: Self.repositories) { return true }
        if depth == 1, Self.standardFolders.contains(folder.lastPathComponent) { return false }
        return !names.isDisjoint(with: Self.projectFiles)
            || names.isSuperset(of: ["assets", "projectsettings"]) // Unity
            || names.contains { Self.projectExtensions.contains(($0 as NSString).pathExtension) }
    }

    /// A path to compare with, the way the usual macOS volume does: without regard to case.
    private static func comparable(_ url: URL) -> String {
        "/" + url.path.split(separator: "/").joined(separator: "/").lowercased()
    }

    // MARK: - Comparing

    /// Reads the first `limit` bytes of every file and splits each set into those that are still equal.
    private func split(_ sets: [[Candidate]], byFirst limit: Int, counter: Counter) async throws -> [[Candidate]] {
        try Task.checkCancellation()
        let read = try await withThrowingTaskGroup(of: (Int, Candidate)?.self) { group in
            var waiting = sets.enumerated().flatMap { index, set in set.map { (index, $0) } }.makeIterator()
            var read: [(Int, Candidate)] = []
            func startNext() {
                guard let (index, file) = waiting.next() else { return }
                counter.reads(file.url)
                group.addTask {
                    // Not the file that was listed any more: left out.
                    guard let (hex, identity) = try FileContent.digest(atPath: file.url.path, upTo: limit),
                          identity.isSameVersion(as: file.identity) else { return nil }
                    var file = file
                    file.digest = hex
                    return (index, file)
                }
            }
            for _ in 0..<4 { startNext() } // enough to keep the disk busy without taking over the Mac
            while let result = try await group.next() {
                if let result { read.append(result) }
                startNext()
            }
            return read
        }
        return Dictionary(grouping: read) { "\($0.0) \($0.1.digest)" }.values.map { $0.map(\.1) }
    }

    // MARK: - Results

    private func makeGroup(_ files: [Candidate]) -> DuplicateGroup {
        let values = files.map {
            try? $0.url.resourceValues(forKeys: [.creationDateKey, .addedToDirectoryDateKey, .fileContentIdentifierKey])
        }
        let storages = zip(files, values).map { file, values in
            values?.fileContentIdentifier.map { "content \($0)" } ?? "inode \(file.identity.inode)"
        }
        let clonesHere = Dictionary(storages.map { ($0, 1) }, uniquingKeysWith: +)
        let dated = files.indices.map { index -> (copy: DuplicateCopy, added: Date?) in
            let file = files[index], storage = storages[index]
            let space = FileContent.space(atPath: file.url.path)
            let isLocked = safety.check(file.url, method: .trash, isCatalogItem: false) != .allowed
                || DuplicateRule.isInMediaLibrary(file.url, home: env.home)
            let copy = DuplicateCopy(
                url: file.url, created: values[index]?.creationDate, bytes: file.bytes,
                // Another name of the file (a hard link) keeps all of it in use.
                freesAlone: file.links > 1 ? 0 : min(space?.ownBytes ?? file.bytes, file.bytes),
                storageID: storage,
                isSharedOutside: file.links > 1 || (space?.clones ?? 1) > clonesHere[storage, default: 1],
                lock: isLocked ? .protectedLocation : nil, version: file.identity
            )
            return (copy, values[index]?.addedToDirectoryDate)
        }
        // A copy made in Finder keeps the creation date, so the day it was put in its folder decides between those.
        let sorted = dated.sorted { a, b in
            if a.copy.created != b.copy.created { return (a.copy.created ?? .distantFuture) < (b.copy.created ?? .distantFuture) }
            if a.added != b.added { return (a.added ?? .distantFuture) < (b.added ?? .distantFuture) }
            return a.copy.id < b.copy.id
        }
        return DuplicateGroup(id: files[0].digest, copies: sorted.map(\.copy))
    }
}
