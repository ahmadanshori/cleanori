import Foundation
import Synchronization
import Testing
@testable import CleanoriCore

private let mb = 1_000_000

private extension TempHome {
    /// A file of `bytes` bytes of `seed`, so equal seeds and sizes are equal files.
    @discardableResult
    func content(_ rel: String, _ seed: UInt8 = 1, bytes: Int = mb, created: Date? = nil) throws -> URL {
        let url = try file(rel, bytes: 0)
        try Data(repeating: seed, count: bytes).write(to: url)
        if let created { try FileManager.default.setAttributes([.creationDate: created], ofItemAtPath: url.path) }
        return url
    }

    /// The paths of each group below home, groups and copies in the order given.
    func paths(_ groups: [DuplicateGroup]) -> [[String]] {
        groups.map { $0.copies.map { String($0.url.path.dropFirst(url.path.count + 1)) } }
    }

    func duplicates() async throws -> [[String]] {
        paths(try await DuplicateFinder(env: .test(home: self)).find()).map { $0.sorted() }
    }
}

private func day(_ number: Int) -> Date { Date(timeIntervalSince1970: 1_700_000_000 + Double(number) * 86_400) }

// MARK: - Same content

@Test func filesWithTheSameContentAreOneGroup() async throws {
    let home = try TempHome(); defer { home.cleanup() }
    try home.content("Movies/Holiday.mov")
    try home.content("Downloads/Holiday.mov")
    try home.content("Desktop/other name.bin")
    try home.content("Downloads/same size.bin", 2)
    try home.content("Downloads/unique.bin", bytes: 2 * mb)
    let found = try await home.duplicates()
    #expect(found == [["Desktop/other name.bin", "Downloads/Holiday.mov", "Movies/Holiday.mov"]])
}

@Test func filesThatDifferOnlyInTheirLastByteAreNotDuplicates() async throws {
    let home = try TempHome(); defer { home.cleanup() }
    let a = try home.content("Downloads/a.bin"), b = try home.content("Downloads/b.bin")
    var data = try Data(contentsOf: b)
    data[data.count - 1] = 9
    try data.write(to: b)
    #expect(try await home.duplicates().isEmpty)
    let first = try FileContent.digest(atPath: a.path), second = try FileContent.digest(atPath: b.path)
    #expect(first != nil && second != nil && first?.hex != second?.hex)
}

@Test func smallDuplicatesAreLeftOut() async throws {
    let home = try TempHome(); defer { home.cleanup() }
    try home.content("Downloads/a.bin", bytes: mb - 1)
    try home.content("Downloads/b.bin", bytes: mb - 1)
    #expect(try await home.duplicates().isEmpty)
}

@Test func oldestCopyComesFirst() async throws {
    let home = try TempHome(); defer { home.cleanup() }
    try home.content("Downloads/a.bin", created: day(3))
    try home.content("Downloads/z.bin", created: day(1))
    try home.content("Movies/m.bin", created: day(2))
    let groups = try await DuplicateFinder(env: .test(home: home)).find()
    #expect(home.paths(groups) == [["Downloads/z.bin", "Movies/m.bin", "Downloads/a.bin"]])
    #expect(groups.first?.copies.first?.created == day(1))
}

@Test func groupsThatFreeTheMostComeFirst() async throws {
    let home = try TempHome(); defer { home.cleanup() }
    for name in ["a", "b"] { try home.content("Downloads/small-\(name)", 1) }
    for name in ["a", "b"] { try home.content("Downloads/large-\(name)", 2, bytes: 3 * mb) }
    #expect(try await home.duplicates() == [["Downloads/large-a", "Downloads/large-b"], ["Downloads/small-a", "Downloads/small-b"]])
}

// MARK: - Where it looks

@Test func libraryHiddenFoldersPackagesAndLinksAreLeftOut() async throws {
    let home = try TempHome(); defer { home.cleanup() }
    let original = try home.content("Downloads/a.bin")
    for path in ["Library/a.bin", ".Trash/a.bin", ".hidden/a.bin", "Downloads/.a.bin", "Downloads/App.app/a.bin",
                 "Downloads/node_modules/a.bin"] { try home.content(path) }
    try home.symlink("Downloads/link.bin", to: original)
    let elsewhere = try home.content(".store/folder/a.bin").deletingLastPathComponent()
    try home.symlink("Downloads/linked folder", to: elsewhere)
    #expect(try await home.duplicates().isEmpty)
    // Only the one directly in home is macOS's.
    try home.content("Backup/Library/a.bin")
    #expect(try await home.duplicates() == [["Backup/Library/a.bin", "Downloads/a.bin"]])
}

@Test(arguments: [
    ".git/HEAD", ".git", "package.json", "Package.swift", "Cargo.toml", "pubspec.yaml", "go.mod", "pyproject.toml",
    "composer.json", "Gemfile", "pom.xml", "CMakeLists.txt", "Makefile", "settings.gradle", "settings.gradle.kts",
    "build.gradle", "build.gradle.kts", "App.xcodeproj/project.pbxproj", "App.xcworkspace/contents", "App.sln", "Game.uproject",
])
func projectFoldersAreLeftOut(marker: String) async throws {
    let home = try TempHome(); defer { home.cleanup() }
    try home.content("Movies/a.bin")
    try home.text("Work/site/\(marker)", "x")
    try home.content("Work/site/assets/deep/a.bin")
    #expect(try await home.duplicates().isEmpty)
}

@Test func unityProjectsAndProjectRootsAreLeftOut() async throws {
    let home = try TempHome(); defer { home.cleanup() }
    try home.content("Movies/a.bin")
    try home.dir("Work/game/ProjectSettings")
    try home.content("Work/game/Assets/a.bin")
    try home.content("Developer/loose/a.bin") // `Developer` is the project root of `CoreEnvironment.test`
    #expect(try await home.duplicates().isEmpty)
}

@Test func strayProjectFileDoesNotHideDownloads() async throws {
    let home = try TempHome(); defer { home.cleanup() }
    try home.content("Downloads/a.bin")
    try home.content("Movies/a.bin")
    try home.text("Downloads/package.json", "{}")
    try home.text("Movies/Makefile", "")
    try home.text("package.json", "{}")
    try home.text(".git/HEAD", "x")
    #expect(try await home.duplicates() == [["Downloads/a.bin", "Movies/a.bin"]])
    // A repository is meant, wherever it is.
    try home.text("Movies/.git/HEAD", "x")
    #expect(try await home.duplicates().isEmpty)
}

@Test func whatIsOnlyInTheCloudIsNeverRead() async throws {
    let home = try TempHome(); defer { home.cleanup() }
    for path in ["Downloads/a.bin", "Movies/a.bin", "Movies/cloud.bin", "Documents/cloud folder/a.bin"] { try home.content(path) }
    let finder = DuplicateFinder(env: .test(home: home)) { $0.lastPathComponent.hasPrefix("cloud") }
    let asked = Mutex<[String]>([])
    let found = try await finder.find { progress in asked.withLock { $0.append(progress.currentPath) } }
    #expect(home.paths(found).map { $0.sorted() } == [["Downloads/a.bin", "Movies/a.bin"]])
    #expect(asked.withLock { paths in !paths.isEmpty && !paths.contains { $0.contains("cloud") } })
    #expect(!DuplicateFinder.isDataless(home.url.appending(path: "Movies/cloud.bin")))
}

@Test func readingNeverDownloads() {
    func policy() -> Int32 { getiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD) }
    let before = policy()
    #expect(FileContent.withoutDownloads(policy) == IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
    #expect(policy() == before)
}

@Test func unreadableFilesAreLeftOut() async throws {
    let home = try TempHome(); defer { home.cleanup() }
    try home.content("Downloads/a.bin")
    try home.content("Downloads/b.bin")
    let locked = try home.content("Downloads/c.bin")
    try home.content("Music/closed/a.bin")
    try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)
    try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: home.url.path + "/Music/closed")
    #expect(try await home.duplicates() == [["Downloads/a.bin", "Downloads/b.bin"]])
}

// MARK: - Space

@Test func hardLinksAreOneFile() async throws {
    let home = try TempHome(); defer { home.cleanup() }
    let a = try home.content("Downloads/a.bin", created: day(1))
    try FileManager.default.linkItem(at: a, to: home.url.appending(path: "Downloads/b.bin"))
    #expect(try await home.duplicates().isEmpty)

    try home.content("Movies/c.bin", created: day(2))
    let group = try #require(try await DuplicateFinder(env: .test(home: home)).find().first)
    #expect(home.paths([group]) == [["Downloads/a.bin", "Movies/c.bin"]])
    // The other link keeps the space of `a.bin` in use.
    #expect(group.freedBytes(removing: [a.path]) == 0)
    #expect(group.sharesSpace(group.copies[0]) && !group.sharesSpace(group.copies[1]))
    #expect(group.reclaimableBytes == group.copies[1].bytes)
}

@Test func clonesShareSpace() async throws {
    let home = try TempHome(); defer { home.cleanup() }
    let a = try home.content("Downloads/a.bin", created: day(1))
    let clone = home.url.appending(path: "Downloads/clone.bin")
    try #require(clonefile(a.path, clone.path, 0) == 0, "The temporary folder must be on APFS")
    let copy = try home.content("Movies/c.bin", created: day(2))
    let group = try #require(try await DuplicateFinder(env: .test(home: home)).find().first)
    #expect(group.copies.count == 3)
    let size = try #require(group.copies.first?.bytes)
    #expect(size >= Int64(mb))
    #expect(group.copies.filter(group.sharesSpace).map(\.id).sorted() == [a.path, clone.path])
    #expect(group.freedBytes(removing: [clone.path]) == 0)
    #expect(group.freedBytes(removing: [copy.path]) == size)
    #expect(group.freedBytes(removing: [a.path, clone.path]) == size)
    #expect(group.reclaimableBytes == size)
}

@Test func reclaimableKeepsOneCopy() {
    func copy(_ name: String, storage: String, lock: LockReason? = nil) -> DuplicateCopy {
        DuplicateCopy(url: URL(filePath: "/h/\(name)"), created: nil, bytes: 10, storageID: storage, hasOtherLinks: false, lock: lock)
    }
    #expect(DuplicateGroup(id: "x", copies: [copy("a", storage: "1"), copy("b", storage: "2"), copy("c", storage: "3")]).reclaimableBytes == 20)
    // A locked copy stays anyway, so the other two can both go.
    #expect(DuplicateGroup(id: "x", copies: [copy("a", storage: "1", lock: .protectedLocation), copy("b", storage: "2"), copy("c", storage: "3")])
        .reclaimableBytes == 20)
    #expect(DuplicateGroup(id: "x", copies: [copy("a", storage: "1"), copy("b", storage: "1")]).reclaimableBytes == 0)
    #expect(DuplicateGroup(id: "x", copies: [copy("a", storage: "1", lock: .protectedLocation), copy("b", storage: "2", lock: .protectedLocation)])
        .reclaimableBytes == 0)
}

@Test func copiesInPicturesAreLocked() async throws {
    let home = try TempHome(); defer { home.cleanup() }
    try home.content("Pictures/a.jpg")
    try home.content("Documents/a.jpg")
    let group = try #require(try await DuplicateFinder(env: .test(home: home)).find().first)
    let locks = Dictionary(uniqueKeysWithValues: group.copies.map { ($0.url.deletingLastPathComponent().lastPathComponent, $0.lock) })
    #expect(locks == ["Pictures": .protectedLocation, "Documents": nil])
}

// MARK: - Reading

@Test func aFileThatChangesWhileItIsReadHasNoDigest() throws {
    let home = try TempHome(); defer { home.cleanup() }
    let file = try home.content("Downloads/a.bin", bytes: 3 * mb)
    let digest = try FileContent.digest(atPath: file.path) {
        let handle = try? FileHandle(forWritingTo: file)
        _ = try? handle?.seekToEnd()
        try? handle?.write(contentsOf: Data([1]))
        try? handle?.close()
    }
    #expect(digest == nil)
}

@Test func onlyARealFileHasADigest() throws {
    let home = try TempHome(); defer { home.cleanup() }
    let file = try home.content("Downloads/a.bin")
    let link = try home.symlink("Downloads/link.bin", to: file)
    #expect(try FileContent.digest(atPath: link.path) == nil)
    #expect(try FileContent.digest(atPath: file.deletingLastPathComponent().path) == nil)
    #expect(try FileContent.digest(atPath: home.url.path + "/missing") == nil)
    let digest = try #require(try FileContent.digest(atPath: file.path))
    #expect(digest.hex.count == 64)
    #expect(digest.identity == FileContent.identity(atPath: file.path))
}

@Test func cancelledDuplicateScanThrows() async throws {
    let home = try TempHome(); defer { home.cleanup() }
    try home.content("Downloads/a.bin")
    try home.content("Downloads/b.bin")
    let env = CoreEnvironment.test(home: home)
    let task = Task {
        withUnsafeCurrentTask { $0?.cancel() }
        return try await DuplicateFinder(env: env).find()
    }
    await #expect(throws: CancellationError.self) { try await task.value }
}

@Test func duplicateScanReportsProgress() async throws {
    let home = try TempHome(); defer { home.cleanup() }
    try home.content("Downloads/a.bin")
    try home.content("Downloads/b.bin")
    let reports = Mutex<[ScanProgress]>([])
    _ = try await DuplicateFinder(env: .test(home: home)).find { progress in reports.withLock { $0.append(progress) } }
    let counts = reports.withLock { $0.map(\.itemsScanned) }
    // Each file that is read is named, so a scan that reads for long still shows what it is doing.
    #expect(counts.count >= 2 && counts == counts.sorted())
    #expect(reports.withLock { $0.contains { $0.currentPath.hasSuffix("a.bin") } })
}
