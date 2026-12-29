import Foundation
import Synchronization
import Testing
import CleanoriCore

private let mib = 1 << 20

private func scan(
    _ home: TempHome, running: Set<String> = [],
    ownership: @escaping @Sendable (URL) -> FileOwnership? = FileOwnership.of
) async throws -> [AppEntry] {
    let env = CoreEnvironment.test(home: home, processes: FakeProcessInspector(bundleIDs: running))
    return try await UninstallScanner(env: env, ownership: ownership).scan()
}

private func addBinary(_ mebibytes: Int, to rel: String, in home: TempHome) throws {
    try home.file("\(rel)/Contents/MacOS/bin", bytes: mebibytes * mib)
}

@Test func listsAppsLargestTotalFirst() async throws {
    let home = try TempHome(); defer { home.cleanup() }
    try home.app("Applications/Big.app", id: "com.x.Big", version: "2.0")
    try addBinary(3, to: "Applications/Big.app", in: home)
    // Smaller by itself, larger with what it leaves behind.
    try home.app("Applications/Small.app", id: "com.x.Small")
    try addBinary(1, to: "Applications/Small.app", in: home)
    try home.file("Library/Caches/com.x.Small/blob", bytes: 5 * mib)

    let entries = try await scan(home)

    #expect(entries.map(\.app.displayName) == ["Small", "Big"])
    let small = try #require(entries.first)
    #expect(small.leftoverBytes == Int64(5 * mib))
    #expect(small.totalBytes == small.item.size.bytes + Int64(5 * mib))
    #expect(small.item.ruleID == "uninstall.app")
    #expect(small.item.method == .trash)
    #expect(small.item.lock == nil)
    let locks: [LockCondition] = [
        .appRunning(bundleID: "com.x.Small", name: "Small"), .bundleRunning(url: small.app.url, name: "Small"),
    ]
    #expect(small.item.locks == locks)
    #expect(small.leftovers.map(\.locks) == [locks])
    #expect(small.leftovers.map(\.ruleID) == ["uninstall.leftover"])
    #expect(small.leftovers.map(\.method) == [.trash])
    #expect(small.leftovers.map(\.displayName) == ["Library/Caches/com.x.Small"])
    #expect(entries.last?.leftovers.isEmpty == true)
}

@Test func onlyCertainLeftoversStartTicked() async throws {
    let home = try TempHome(); defer { home.cleanup() }
    try home.app("Applications/App.app", id: "com.x.App")
    try home.file("Library/Caches/com.x.App/x", bytes: 16)
    try home.file("Library/Application Support/App/x", bytes: 16)
    let entry = try #require(try await scan(home).first)
    let ticked = Dictionary(uniqueKeysWithValues: entry.leftovers.map { ($0.displayName, $0.isSelectedByDefault) })
    #expect(ticked == ["Library/Caches/com.x.App": true, "Library/Application Support/App": false])
}

@Test func runningAppIsLocked() async throws {
    let home = try TempHome(); defer { home.cleanup() }
    try home.app("Applications/App.app", id: "com.x.App")
    #expect(try await scan(home, running: ["com.x.App"]).map(\.item.lock) == [.appRunning(name: "App")])
}

@Test func appOneFolderDownIsLocked() async throws {
    let home = try TempHome(); defer { home.cleanup() }
    try home.app("Applications/Suite/App.app", id: "com.x.App")
    #expect(try await scan(home).map(\.item.lock) == [.inSubfolder])
}

@Test func cleanoriItselfIsLocked() async throws {
    let home = try TempHome(); defer { home.cleanup() }
    try home.app("Applications/Cleanori.app", id: "dev.ori.Cleanori")
    #expect(try await scan(home, running: ["dev.ori.Cleanori"]).map(\.item.lock) == [.thisApp])
}

@Test func appOfAnotherOwnerNeedsAnAdministrator() async throws {
    let home = try TempHome(); defer { home.cleanup() }
    try home.app("Applications/App.app", id: "com.x.App")
    let entries = try await scan(home) { _ in FileOwnership(ownerID: 0, isRestricted: false) }
    #expect(entries.map(\.item.lock) == [.needsAdministrator])
    #expect(LockReason.needsAdministrator.label == "Needs an administrator")
}

@Test func restrictedAppIsPartOfMacOS() async throws {
    let home = try TempHome(); defer { home.cleanup() }
    try home.app("Applications/App.app", id: "com.x.App")
    let entries = try await scan(home) { _ in FileOwnership(ownerID: 0, isRestricted: true) }
    #expect(entries.map(\.item.lock) == [.partOfMacOS])
}

@Test func ownershipIsReadFromTheItemItself() throws {
    let home = try TempHome(); defer { home.cleanup() }
    let own = try home.dir("a")
    #expect(FileOwnership.of(own) == FileOwnership(ownerID: getuid(), isRestricted: false))
    #expect(FileOwnership.of(URL(filePath: "/System/Applications/Notes.app"))?.isRestricted == true)
    #expect(FileOwnership.of(home.url.appending(path: "missing")) == nil)
}

@Test func anAppGoneDuringTheScanIsLeftOut() async throws {
    let home = try TempHome(); defer { home.cleanup() }
    let gone = try home.app("Applications/Gone.app", id: "com.x.Gone")
    try home.app("Applications/Here.app", id: "com.x.Here")
    let entries = try await scan(home) { url in
        if url.path == gone.path { try? FileManager.default.removeItem(at: gone) }
        return FileOwnership.of(url)
    }
    #expect(entries.map(\.app.displayName) == ["Here"])
}

@Test func uninstallScanCancels() async throws {
    let home = try TempHome(); defer { home.cleanup() }
    try home.app("Applications/App.app", id: "com.x.App")
    let env = CoreEnvironment.test(home: home)
    let task = Task {
        withUnsafeCurrentTask { $0?.cancel() }
        return try await UninstallScanner(env: env).scan()
    }
    await #expect(throws: CancellationError.self) { try await task.value }
}

@Test func uninstallScanReportsProgress() async throws {
    let home = try TempHome(); defer { home.cleanup() }
    try home.app("Applications/App.app", id: "com.x.App")
    for index in 0..<2_100 { try home.file("Applications/App.app/Contents/Resources/\(index)", bytes: 0) }
    let counts = Mutex<[Int]>([])
    _ = try await UninstallScanner(env: .test(home: home)).scan { progress in
        counts.withLock { $0.append(progress.itemsScanned) }
    }
    #expect(counts.withLock { $0 } == [2_000])
}

@Test func appWhoseHelperRunsIsLocked() async throws {
    let home = try TempHome(); defer { home.cleanup() }
    let app = try home.app("Applications/App.app", id: "com.x.App")
    try home.app("Applications/App.app2/Helper.app", id: "com.y.Neighbour")
    func lock(running url: URL) async throws -> LockReason? {
        let env = CoreEnvironment.test(home: home, processes: FakeProcessInspector(bundleURLs: [url]))
        return try await UninstallScanner(env: env).scan().first { $0.app.bundleID == "com.x.App" }?.item.lock
    }
    // The ID of a helper need not begin with the app's.
    #expect(try await lock(running: app.appending(path: "Contents/Library/LoginItems/Menu.app")) == .appRunning(name: "App"))
    #expect(try await lock(running: app) == .appRunning(name: "App"))
    #expect(try await lock(running: home.url.appending(path: "Applications/App.app2/Helper.app")) == nil)
}

@Test func protectedLeftoversAreLocked() async throws {
    let home = try TempHome(); defer { home.cleanup() }
    // iPhone backups live in a folder with this name.
    try home.app("Applications/MobileSync.app", id: "com.x.Sync")
    try home.file("Library/Application Support/MobileSync/Backup/x", bytes: 16)
    let entry = try #require(try await scan(home).first)
    #expect(entry.leftovers.map(\.lock) == [.protectedLocation])
    #expect(entry.leftovers.map(\.isSelectedByDefault) == [false])
}

@Test func refreshSeesWhatChangedSinceTheScan() async throws {
    let home = try TempHome(); defer { home.cleanup() }
    try home.app("Applications/App.app", id: "com.x.App")
    try home.file("Library/Caches/com.x.App/x", bytes: mib)
    let old = try #require(try await scan(home).first)
    #expect(old.leftovers.map(\.isSelectedByDefault) == [true])

    // A second copy, and a new leftover.
    try home.app("Applications/Copy.app", id: "com.x.App")
    try home.file("Library/Logs/com.x.App/y", bytes: 2 * mib)
    let env = CoreEnvironment.test(home: home, processes: FakeProcessInspector(bundleIDs: ["com.x.App"]))
    let fresh = try #require(try await UninstallScanner(env: env).refresh(old))
    #expect(fresh.id == old.id)
    #expect(fresh.leftovers.map(\.displayName) == ["Library/Logs/com.x.App", "Library/Caches/com.x.App"])
    #expect(fresh.leftovers.map(\.size.bytes) == [Int64(2 * mib), Int64(mib)])
    #expect(fresh.leftovers.allSatisfy { !$0.isSelectedByDefault })
    #expect(fresh.item.lock == .appRunning(name: "App"))

    try FileManager.default.removeItem(at: old.app.url)
    #expect(try await UninstallScanner(env: .test(home: home)).refresh(old) == nil)
    try home.app("Applications/App.app", id: "com.y.Other")
    #expect(try await UninstallScanner(env: .test(home: home)).refresh(old) == nil)
}

@Test func locksCanBeReadAgain() async throws {
    let home = try TempHome(); defer { home.cleanup() }
    try home.app("Applications/App.app", id: "com.x.App")
    let running = try await scan(home, running: ["com.x.App"])
    let quit = UninstallScanner(env: .test(home: home)).withCurrentLocks(running)
    #expect(running.map(\.item.lock) == [.appRunning(name: "App")])
    #expect(quit.map(\.item.lock) == [nil])
}

@Test func sharedLeftoversCountOnceInTheTotal() async throws {
    let home = try TempHome(); defer { home.cleanup() }
    try home.app("Applications/One.app", id: "com.x.App")
    try home.app("Applications/Two.app", id: "com.x.App")
    try home.file("Library/Caches/com.x.App/x", bytes: 5 * mib)
    let entries = try await scan(home)
    let apps = entries.reduce(0) { $0 + $1.item.size.bytes }
    #expect(entries.map(\.leftoverBytes) == [Int64(5 * mib), Int64(5 * mib)])
    #expect(entries.uniqueLeftoverBytes == Int64(5 * mib))
    #expect(entries.uniqueTotalBytes == apps + Int64(5 * mib))
}
