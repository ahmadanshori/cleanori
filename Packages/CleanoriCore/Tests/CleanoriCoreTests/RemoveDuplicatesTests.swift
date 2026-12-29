import Foundation
import Testing
@testable import CleanoriCore

private struct Fixture {
    let home: TempHome
    let trasher: FakeTrasher
    let cleaner: Cleaner
    let log: URL

    init(failing: [String] = []) throws {
        let home = try TempHome()
        self.home = home
        trasher = FakeTrasher(failing: failing.map { home.url.appending(path: $0) })
        log = home.url.appending(path: "Library/Logs/Cleanori", directoryHint: .isDirectory)
        cleaner = Cleaner(env: .test(home: home, trasher: trasher), log: CleanLog(directory: log, now: { .now }))
    }

    func url(_ path: String) -> URL { home.url.appending(path: path, directoryHint: .notDirectory) }

    /// Writes equal files, the first the oldest, and returns the group a scan finds.
    func group(_ paths: String...) async throws -> DuplicateGroup {
        for (index, path) in paths.enumerated() {
            let file = try home.file(path, bytes: 1 << 20)
            try FileManager.default.setAttributes([.creationDate: Date(timeIntervalSince1970: 1e9 + Double(index))], ofItemAtPath: file.path)
        }
        return try #require(try await DuplicateFinder(env: .test(home: home)).find().groups.first)
    }

    func remove(_ paths: [String], of group: DuplicateGroup) async throws -> CleanReport {
        try await cleaner.removeDuplicates([DuplicateRemoval(group: group, ids: Set(paths.map { url($0).path }))])
    }

    var trashed: [String] { trasher.trashed.map { String($0.path.dropFirst(home.url.path.count + 1)) } }
    func item(_ path: String) -> String { "duplicates|\(url(path).path)" }
}

@Test func tickedCopiesGoToTheTrashAndOneStays() async throws {
    let f = try Fixture(); defer { f.home.cleanup() }
    let group = try await f.group("Movies/a", "Downloads/b", "Desktop/c")
    let report = try await f.remove(["Downloads/b", "Desktop/c"], of: group)
    #expect(Set(f.trashed) == ["Downloads/b", "Desktop/c"])
    #expect(report == CleanReport(trashedBytes: 2 << 20))
    #expect(group.copies.map(\.itemID).contains(f.item("Movies/a")))
}

@Test func nothingMovesWhenEveryCopyIsNamed() async throws {
    let f = try Fixture(); defer { f.home.cleanup() }
    let group = try await f.group("Movies/a", "Downloads/b")
    let report = try await f.remove(["Movies/a", "Downloads/b"], of: group)
    #expect(f.trashed.isEmpty && report.trashedBytes == 0)
    #expect(report.skipped == [f.item("Movies/a"): "One copy has to stay", f.item("Downloads/b"): "One copy has to stay"])
}

/// What can happen to the copy that stays between the scan and the click.
@Test(arguments: ["changed", "gone", "link to the ticked copy", "other name of the ticked copy"])
func nothingMovesWhenTheStayingCopyIsNotIntact(what: String) async throws {
    let f = try Fixture(); defer { f.home.cleanup() }
    let group = try await f.group("Movies/a", "Downloads/b")
    let staying = f.url("Movies/a")
    try FileManager.default.removeItem(at: staying)
    switch what {
    case "changed": try Data(repeating: 1, count: 1 << 20).write(to: staying)
    case "link to the ticked copy": try FileManager.default.createSymbolicLink(at: staying, withDestinationURL: f.url("Downloads/b"))
    case "other name of the ticked copy": try FileManager.default.linkItem(at: f.url("Downloads/b"), to: staying)
    default: break
    }
    let report = try await f.remove(["Downloads/b"], of: group)
    #expect(f.trashed.isEmpty)
    #expect(report.skipped == [f.item("Downloads/b"): "The copy that stays has changed, is gone or is only in iCloud"])
}

@Test func nothingMovesWhenTheFolderOfTheStayingCopyBecameALink() async throws {
    let f = try Fixture(); defer { f.home.cleanup() }
    let group = try await f.group("Movies/x/a", "Downloads/x/a")
    try FileManager.default.removeItem(at: f.url("Movies/x"))
    try FileManager.default.createSymbolicLink(at: f.url("Movies/x"), withDestinationURL: f.url("Downloads/x"))
    let report = try await f.remove(["Downloads/x/a"], of: group)
    #expect(f.trashed.isEmpty && report.skipped.count == 1)
}

/// Changes a file as soon as something else has gone to the Trash.
private struct MeddlingTrasher: Trasher {
    let trasher = FakeTrasher()
    let changes: URL

    func trash(_ url: URL) throws {
        try trasher.trash(url)
        try Data(repeating: 1, count: 1 << 20).write(to: changes)
    }
}

@Test func nothingMoreMovesOnceTheStayingCopyChanges() async throws {
    let f = try Fixture(); defer { f.home.cleanup() }
    let group = try await f.group("Movies/a", "Downloads/b", "Desktop/c")
    let trasher = MeddlingTrasher(changes: f.url("Movies/a"))
    let cleaner = Cleaner(env: .test(home: f.home, trasher: trasher), log: CleanLog(directory: f.log, now: { .now }))
    let ids: Set = [f.url("Downloads/b").path, f.url("Desktop/c").path]
    let report = try await cleaner.removeDuplicates([DuplicateRemoval(group: group, ids: ids)])
    #expect(trasher.trasher.trashed.map(\.lastPathComponent) == ["b"])
    #expect(report.skipped == [f.item("Desktop/c"): "The copy that stays has changed, is gone or is only in iCloud"])
    #expect(report.trashedBytes == 1 << 20)
}

@Test func anotherIntactCopyCanBeTheOneThatStays() async throws {
    let f = try Fixture(); defer { f.home.cleanup() }
    let group = try await f.group("Movies/a", "Downloads/b", "Desktop/c")
    try FileManager.default.removeItem(at: f.url("Movies/a"))
    let report = try await f.remove(["Downloads/b"], of: group)
    #expect(f.trashed == ["Downloads/b"] && report.skipped.isEmpty)
}

@Test func changedCopyIsLeftAlone() async throws {
    let f = try Fixture(); defer { f.home.cleanup() }
    let group = try await f.group("Movies/a", "Downloads/b", "Desktop/c")
    try Data(repeating: 1, count: 1 << 20).write(to: f.url("Downloads/b"))
    try FileManager.default.removeItem(at: f.url("Desktop/c"))
    let report = try await f.remove(["Downloads/b", "Desktop/c"], of: group)
    #expect(f.trashed.isEmpty)
    #expect(report.skipped == [f.item("Downloads/b"): "Changed since the scan", f.item("Desktop/c"): "No longer exists"])
}

/// Many apps save by writing a new file and putting it in the place of the old one.
@Test func aCopySavedWhileItIsCheckedStays() async throws {
    let f = try Fixture(); defer { f.home.cleanup() }
    let group = try await f.group("Movies/a", "Downloads/b")
    let ticked = f.url("Downloads/b")
    let save: @Sendable (String) -> Void = { path in
        if path == ticked.path { try? Data("new work".utf8).write(to: ticked, options: .atomic) }
    }
    let report = try await FileContent.$whileReading.withValue(save) { try await f.remove(["Downloads/b"], of: group) }
    #expect(f.trashed.isEmpty)
    #expect(report.skipped == [f.item("Downloads/b"): "Changed since the scan"])
}

/// Written over in place, with the old modification date put back.
@Test func aStayingCopyRewrittenUnderItsOldDateIsNoticed() async throws {
    let f = try Fixture(); defer { f.home.cleanup() }
    let group = try await f.group("Movies/a", "Downloads/b")
    let staying = f.url("Movies/a"), ticked = f.url("Downloads/b")
    let rewrite: @Sendable (String) -> Void = { path in
        var info = stat()
        guard path == ticked.path, lstat(staying.path, &info) == 0,
              let handle = try? FileHandle(forWritingTo: staying) else { return }
        try? handle.write(contentsOf: Data([1]))
        // To the nanosecond, which `FileManager` cannot do.
        futimens(handle.fileDescriptor, [info.st_atimespec, info.st_mtimespec])
        try? handle.close()
    }
    let report = try await FileContent.$whileReading.withValue(rewrite) { try await f.remove(["Downloads/b"], of: group) }
    #expect(f.trashed.isEmpty)
    #expect(report.skipped == [f.item("Downloads/b"): "The copy that stays has changed, is gone or is only in iCloud"])
}

@Test func cancellingLeavesTheRestWhereItIs() async throws {
    let f = try Fixture(); defer { f.home.cleanup() }
    let group = try await f.group("Movies/a", "Downloads/b", "Desktop/c")
    let removal = DuplicateRemoval(group: group, ids: [f.url("Downloads/b").path, f.url("Desktop/c").path])
    let cleaner = f.cleaner
    let task = Task {
        try await cleaner.removeDuplicates([removal]) { event in
            if case .finished = event { withUnsafeCurrentTask { $0?.cancel() } }
        }
    }
    let report = try await task.value
    #expect(f.trashed == ["Downloads/b"])
    #expect(report.skipped == [f.item("Desktop/c"): "Cancelled"])
}

@Test func mediaLibrariesAreRefused() async throws {
    let f = try Fixture(); defer { f.home.cleanup() }
    let group = try await f.group("Downloads/a", "Music/Music/Media.localized/b")
    let report = try await f.remove(["Music/Music/Media.localized/b"], of: group)
    #expect(f.trashed.isEmpty && report.skipped == [f.item("Music/Music/Media.localized/b"): "Protected location"])
}

@Test func stillIntactDropsWhatChangedOrIsGone() async throws {
    let f = try Fixture(); defer { f.home.cleanup() }
    let group = try await f.group("Movies/a", "Downloads/b", "Desktop/c")
    #expect(group.stillIntact() == group)
    try FileManager.default.removeItem(at: f.url("Movies/a"))
    #expect(group.stillIntact()?.copies.map(\.id) == [f.url("Downloads/b").path, f.url("Desktop/c").path])
    try Data(repeating: 1, count: 1 << 20).write(to: f.url("Desktop/c"))
    #expect(group.stillIntact() == nil)
}

@Test func lockedLocationIsRefused() async throws {
    let f = try Fixture(); defer { f.home.cleanup() }
    let group = try await f.group("Movies/a", "Pictures/b")
    let report = try await f.remove(["Pictures/b"], of: group)
    #expect(f.trashed.isEmpty && report.skipped == [f.item("Pictures/b"): "Protected location"])
}

@Test func onlyCopiesOfTheGroupAreMoved() async throws {
    let f = try Fixture(); defer { f.home.cleanup() }
    let group = try await f.group("Movies/a", "Downloads/b")
    try f.home.file("Downloads/other", bytes: 1 << 20)
    let report = try await f.remove(["Downloads/other"], of: group)
    #expect(f.trashed.isEmpty && report == CleanReport())
}

@Test func clonesFreeNothingWhileOneStays() async throws {
    let f = try Fixture(); defer { f.home.cleanup() }
    let original = try f.home.file("Movies/a", bytes: 1 << 20)
    try f.home.dir("Downloads")
    try #require(clonefile(original.path, f.url("Downloads/b").path, 0) == 0)
    let group = try #require(try await DuplicateFinder(env: .test(home: f.home)).find().groups.first)
    let report = try await f.remove(["Downloads/b"], of: group)
    #expect(f.trashed == ["Downloads/b"] && report.trashedBytes == 0)
}

@Test func aFailureLeavesTheRestAlone() async throws {
    let f = try Fixture(failing: ["Downloads/b"]); defer { f.home.cleanup() }
    let group = try await f.group("Movies/a", "Downloads/b", "Desktop/c")
    let report = try await f.remove(["Downloads/b", "Desktop/c"], of: group)
    #expect(f.trashed == ["Desktop/c"])
    #expect(report == CleanReport(trashedBytes: 1 << 20, failed: [f.item("Downloads/b"): "Fake failure"]))
}

@Test func cleanRefusesDuplicateItems() async throws {
    let f = try Fixture(); defer { f.home.cleanup() }
    _ = try await f.group("Movies/a", "Downloads/b")
    let item = ScanItem(ruleID: DuplicateRule.id, url: f.url("Downloads/b"), displayName: "b", size: .zero, method: .trash)
    let report = try await f.cleaner.clean([item])
    #expect(f.trashed.isEmpty && report.skipped == [item.id: "Unknown rule"])
}

@Test func duplicateMovesAreLogged() async throws {
    let f = try Fixture(); defer { f.home.cleanup() }
    let group = try await f.group("Movies/a", "Downloads/b")
    _ = try await f.remove(["Downloads/b"], of: group)
    let files = try FileManager.default.contentsOfDirectory(at: f.log, includingPropertiesForKeys: nil)
    let line = try String(contentsOf: try #require(files.first), encoding: .utf8)
    for part in ["\"ruleID\":\"duplicates\"", "\"action\":\"trash\"", "\"result\":\"ok\"", "\"bytes\":1048576"] { #expect(line.contains(part)) }
}

/// Only what macOS refused for lack of permission is marked as such, however deep the reason sits in the error.
@Test(arguments: [
    (CocoaError(.fileWriteNoPermission) as any Error & Sendable, true),
    (CocoaError(.fileReadNoPermission), true),
    (CocoaError(.fileWriteUnknown, userInfo: [NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(EPERM))]), true),
    (CocoaError(.fileWriteUnknown, userInfo: [NSUnderlyingErrorKey: NSError(domain: NSOSStatusErrorDomain, code: -5000)]), true),
    (CocoaError(.fileWriteOutOfSpace), false),
    (FakeFailure(), false),
])
func aFailureForLackOfPermissionIsMarked(error: any Error & Sendable, isPermission: Bool) async throws {
    let f = try Fixture(); defer { f.home.cleanup() }
    let group = try await f.group("Movies/a", "Downloads/b")
    let trasher = FakeTrasher(failing: [f.url("Downloads/b")], error: error)
    let cleaner = Cleaner(env: .test(home: f.home, trasher: trasher), log: CleanLog(directory: f.log, now: { .now }))
    let report = try await cleaner.removeDuplicates([DuplicateRemoval(group: group, ids: [f.url("Downloads/b").path])])
    #expect(report.failed.count == 1)
    #expect(report.permissionDenied == (isPermission ? [f.item("Downloads/b")] : []))
}
