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
        return try #require(try await DuplicateFinder(env: .test(home: home)).find().first)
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
    #expect(report.skipped == [f.item("Downloads/b"): "The copy that stays has changed or is gone"])
}

@Test func nothingMovesWhenTheFolderOfTheStayingCopyBecameALink() async throws {
    let f = try Fixture(); defer { f.home.cleanup() }
    let group = try await f.group("Movies/x/a", "Downloads/x/a")
    try FileManager.default.removeItem(at: f.url("Movies/x"))
    try FileManager.default.createSymbolicLink(at: f.url("Movies/x"), withDestinationURL: f.url("Downloads/x"))
    let report = try await f.remove(["Downloads/x/a"], of: group)
    #expect(f.trashed.isEmpty && report.skipped.count == 1)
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
    let group = try #require(try await DuplicateFinder(env: .test(home: f.home)).find().first)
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
