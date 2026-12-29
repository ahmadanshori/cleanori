import Foundation
import Synchronization
import Testing
import CleanoriCore

/// A home with `Applications/App.app` (`com.x.App`), two certain leftovers and one uncertain one.
private struct Sandbox {
    let home: TempHome
    let logs: TempHome

    init() throws {
        home = try TempHome()
        logs = try TempHome()
        try home.app("Applications/App.app", id: "com.x.App")
        try home.file("Applications/App.app/Contents/MacOS/bin", bytes: 3 << 20)
        try home.file("Library/Caches/com.x.App/blob", bytes: 2 << 20)
        try home.file("Library/Preferences/com.x.App.plist", bytes: 16)
        try home.file("Library/Application Support/App/data", bytes: 1 << 20)
    }

    var log: CleanLog { CleanLog(directory: logs.url, now: { Date.now }) }

    func env(running: Set<String> = [], trasher: any Trasher = FakeTrasher()) -> CoreEnvironment {
        .test(home: home, processes: FakeProcessInspector(bundleIDs: running), trasher: trasher)
    }

    func entry() async throws -> AppEntry {
        try #require(try await UninstallScanner(env: env()).scan().first)
    }

    func url(_ rel: String) -> URL { home.url.appending(path: rel) }

    /// `action result name` of every log line.
    func logLines() throws -> [String] {
        guard FileManager.default.fileExists(atPath: log.currentFileURL.path) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try String(contentsOf: log.currentFileURL, encoding: .utf8).split(separator: "\n").map {
            let entry = try decoder.decode(CleanLogEntry.self, from: Data($0.utf8))
            return "\(entry.action) \(entry.result) \(URL(filePath: entry.path).lastPathComponent)"
        }
    }

    func cleanup() {
        home.cleanup()
        logs.cleanup()
    }
}

private func names(_ trasher: FakeTrasher) -> [String] { trasher.trashed.map(\.lastPathComponent) }

@Test func uninstallMovesTheAppThenItsLeftovers() async throws {
    let s = try Sandbox(); defer { s.cleanup() }
    let entry = try await s.entry()
    let ticked = entry.leftovers.filter(\.isSelectedByDefault)
    let trasher = FakeTrasher()

    let report = try await Cleaner(env: s.env(trasher: trasher), log: s.log).uninstall(entry, leftovers: ticked)

    #expect(names(trasher) == ["App.app", "com.x.App", "com.x.App.plist"])
    #expect(report == CleanReport(trashedBytes: entry.item.size.bytes + ticked.reduce(0) { $0 + $1.size.bytes }))
    #expect(try s.logLines() == ["trash ok App.app", "trash ok com.x.App", "trash ok com.x.App.plist"])
}

@Test func leftoversStayWhenTheAppCannotBeMoved() async throws {
    let s = try Sandbox(); defer { s.cleanup() }
    let entry = try await s.entry()
    let trasher = FakeTrasher(failing: [entry.item.url])

    let report = try await Cleaner(env: s.env(trasher: trasher), log: s.log)
        .uninstall(entry, leftovers: entry.leftovers)

    #expect(trasher.trashed.isEmpty)
    #expect(report.failed == [entry.item.id: "Fake failure"])
    #expect(report.skipped == Dictionary(uniqueKeysWithValues: entry.leftovers.map { ($0.id, "The app was not removed") }))
    #expect(report.trashedBytes == 0)
    #expect(try s.logLines().count == 4)
}

@Test func leftoversStayWhenTheAppWasOpened() async throws {
    let s = try Sandbox(); defer { s.cleanup() }
    let entry = try await s.entry()
    let trasher = FakeTrasher()

    let report = try await Cleaner(env: s.env(running: ["com.x.App"], trasher: trasher), log: s.log)
        .uninstall(entry, leftovers: entry.leftovers)

    #expect(trasher.trashed.isEmpty)
    #expect(report.skipped[entry.item.id] == "App is running")
    #expect(report.skipped.count == 4)
}

@Test func uninstallSkipsLeftoversThatChanged() async throws {
    let s = try Sandbox(); defer { s.cleanup() }
    let entry = try await s.entry()
    // Since the sheet was shown, one leftover went away and another became a link.
    let keep = try s.home.file("Elsewhere/keep.txt", bytes: 16)
    try FileManager.default.removeItem(at: s.url("Library/Preferences/com.x.App.plist"))
    try FileManager.default.removeItem(at: s.url("Library/Caches/com.x.App"))
    try s.home.symlink("Library/Caches/com.x.App", to: s.url("Elsewhere"))
    let trasher = FakeTrasher()

    let report = try await Cleaner(env: s.env(trasher: trasher), log: s.log)
        .uninstall(entry, leftovers: entry.leftovers)

    #expect(names(trasher) == ["App.app", "App"])
    #expect(report.skipped.values.sorted() == ["Is a symbolic link", "No longer exists"])
    #expect(FileManager.default.fileExists(atPath: keep.path))
}

@Test func uninstallRefusesOtherItems() async throws {
    let s = try Sandbox(); defer { s.cleanup() }
    let entry = try await s.entry()
    let document = try s.home.file("Documents/thesis.txt", bytes: 16)
    let source = try s.home.file("Developer/app/main.swift", bytes: 16)
    func item(_ ruleID: String, _ url: URL, _ method: CleanMethod = .trash) -> ScanItem {
        ScanItem(ruleID: ruleID, url: url, displayName: url.lastPathComponent, size: .zero, method: method)
    }
    let cache = s.url("Library/Caches/com.x.App")
    let trasher = FakeTrasher()
    let cleaner = Cleaner(env: s.env(trasher: trasher), log: s.log)

    let report = try await cleaner.uninstall(entry, leftovers: [
        item("largeFiles", document),
        item("uninstall.leftover", cache, .delete),
        // The right rule, but nothing this app left behind.
        item("uninstall.leftover", source),
        item("uninstall.leftover", document),
    ])
    #expect(names(trasher) == ["App.app"])
    #expect(report.skipped == [
        "largeFiles|\(document.path)": "Unknown rule",
        "uninstall.leftover|\(cache.path)": "Unknown rule",
        "uninstall.leftover|\(source.path)": "Not a leftover of this app",
        "uninstall.leftover|\(document.path)": "Not a leftover of this app",
    ])

    // What is passed as the app has to be one.
    let notAnApp = try await cleaner.uninstall(AppEntry(app: entry.app, item: item("uninstall.app", cache), leftovers: []), leftovers: [])
    #expect(notAnApp.skipped.values.map { $0 } == ["Not an app in an Applications folder"])
    let wrongRule = try await cleaner.uninstall(
        AppEntry(app: entry.app, item: item("largeFiles", entry.item.url), leftovers: []), leftovers: []
    )
    #expect(wrongRule.skipped.values.map { $0 } == ["Unknown rule"])
    // And an ordinary clean does not take the Uninstaller's items.
    let clean = try await cleaner.clean([entry.item] + entry.leftovers)
    #expect(Set(clean.skipped.values) == ["Unknown rule"])
    #expect(names(trasher) == ["App.app"])
}

@Test func dataThatAnotherCopyUsesByNowStays() async throws {
    let s = try Sandbox(); defer { s.cleanup() }
    let entry = try await s.entry()
    // Since the scan, a second copy was installed. It uses the same data, so what was certain is not any more.
    try s.home.app("Applications/App Beta.app", id: "com.x.App")
    let trasher = FakeTrasher()

    let report = try await Cleaner(env: s.env(trasher: trasher), log: s.log)
        .uninstall(entry, leftovers: entry.leftovers.filter(\.isSelectedByDefault))

    #expect(names(trasher) == ["App.app"])
    #expect(report.skipped.count == 2)
    #expect(Set(report.skipped.values) == ["Another app uses it too"])
}

@Test func anAppThatWasReplacedStays() async throws {
    let s = try Sandbox(); defer { s.cleanup() }
    let entry = try await s.entry()
    try s.home.app("Applications/App.app", id: "com.y.Other")
    let trasher = FakeTrasher()
    let report = try await Cleaner(env: s.env(trasher: trasher), log: s.log).uninstall(entry, leftovers: entry.leftovers)
    #expect(trasher.trashed.isEmpty)
    #expect(report.skipped[entry.item.id] == "Replaced by another app since the scan")
}

@Test func anAppWhoseHelperRunsStays() async throws {
    let s = try Sandbox(); defer { s.cleanup() }
    let entry = try await s.entry()
    let trasher = FakeTrasher()
    var env = s.env(trasher: trasher)
    env.processes = FakeProcessInspector(
        bundleIDs: ["net.vendor.App-Helper"], bundleURLs: [s.url("Applications/App.app/Contents/Library/LoginItems/Helper.app")]
    )
    let report = try await Cleaner(env: env, log: s.log).uninstall(entry, leftovers: entry.leftovers)
    #expect(trasher.trashed.isEmpty)
    #expect(report.skipped[entry.item.id] == "App is running")
}

/// Starts an app when the first item is moved.
private final class StartingTrasher: Trasher, ProcessInspector {
    private let state = Mutex<(trashed: [URL], running: Set<String>)>(([], []))
    var trashed: [URL] { state.withLock { $0.trashed } }
    func trash(_ url: URL) { state.withLock { $0.trashed.append(url); $0.running = ["com.x.App"] } }
    func runningBundleIDs() -> Set<String> { state.withLock { $0.running } }
    func runningProcesses() -> [RunningProcess] { [] }
    func runningBundleURLs() -> [URL] { [] }
}

@Test func leftoversStayWhenAnotherCopyIsOpenedMeanwhile() async throws {
    let s = try Sandbox(); defer { s.cleanup() }
    let entry = try await s.entry()
    let trasher = StartingTrasher()
    var env = s.env(trasher: trasher)
    env.processes = trasher
    let report = try await Cleaner(env: env, log: s.log).uninstall(entry, leftovers: entry.leftovers)
    #expect(trasher.trashed == [entry.item.url])
    #expect(Set(report.skipped.values) == ["App is running"])
}

@Test func leftoversBehindANewLinkStay() async throws {
    let s = try Sandbox(); defer { s.cleanup() }
    let entry = try await s.entry()
    try FileManager.default.moveItem(at: s.url("Library/Caches"), to: s.url("Moved"))
    try s.home.symlink("Library/Caches", to: s.url("Moved"))
    let trasher = FakeTrasher()
    let report = try await Cleaner(env: s.env(trasher: trasher), log: s.log).uninstall(entry, leftovers: entry.leftovers)
    #expect(!names(trasher).contains("com.x.App"))
    #expect(Array(report.skipped.values) == ["Path goes through a symbolic link"])
}

@Test func aRepeatedLeftoverIsMovedOnce() async throws {
    let s = try Sandbox(); defer { s.cleanup() }
    let entry = try await s.entry()
    let trasher = FakeTrasher()
    _ = try await Cleaner(env: s.env(trasher: trasher), log: s.log)
        .uninstall(entry, leftovers: entry.leftovers + entry.leftovers)
    #expect(trasher.trashed.count == 4)
}

@Test func uninstallNeedsAWritableLog() async throws {
    let s = try Sandbox(); defer { s.cleanup() }
    let entry = try await s.entry()
    let trasher = FakeTrasher()
    let blocked = CleanLog(directory: try s.logs.file("file", bytes: 1).appending(path: "logs"), now: { Date.now })
    await #expect(throws: CleanerError.self) {
        _ = try await Cleaner(env: s.env(trasher: trasher), log: blocked).uninstall(entry, leftovers: [])
    }
    #expect(trasher.trashed.isEmpty)
}

// MARK: - SafetyGuard

@Test func allowsTrashingAnAppInAnApplicationsFolder() throws {
    // The applications folder is outside home, like /Applications.
    let home = try TempHome(); defer { home.cleanup() }
    let disk = try TempHome(); defer { disk.cleanup() }
    let folder = try disk.dir("Applications")
    let app = try disk.app("Applications/A.app", id: "com.x.A")
    let g = SafetyGuard(home: home.url, applicationFolders: [folder])
    let denied = SafetyVerdict.denied("Not an app in an Applications folder")

    #expect(g.checkApp(app) == .allowed)
    // The exception is only for `checkApp`: everything else still ends at the home folder.
    for method in [CleanMethod.trash, .delete, .simctl] {
        #expect(g.check(app, method: method, isCatalogItem: true) == .denied("Outside home folder"))
    }
    #expect(g.checkApp(folder) == denied)
    #expect(g.checkApp(app.appending(path: "Contents")) == denied)
    #expect(g.checkApp(try disk.app("Applications/Sub/B.app", id: "b")) == denied)
    #expect(g.checkApp(try disk.dir("Applications/notes")) == denied)
    #expect(g.checkApp(try disk.file("Applications/F.app", bytes: 1)) == denied)
    #expect(g.checkApp(try disk.symlink("Applications/L.app", to: app)) == denied)
    let elsewhere = try disk.app("Elsewhere/C.app", id: "c")
    #expect(g.checkApp(elsewhere) == denied)
    #expect(g.checkApp(folder.appending(path: "../Elsewhere/C.app")) == denied)
    #expect(g.checkApp(folder.appending(path: "../Applications/A.app")) == denied)
    #expect(SafetyGuard(home: home.url).checkApp(app) == denied)
}

@Test func anApplicationsFolderThatIsALinkIsRefused() throws {
    let home = try TempHome(); defer { home.cleanup() }
    let disk = try TempHome(); defer { disk.cleanup() }
    try disk.app("Real/A.app", id: "com.x.A")
    let link = try disk.symlink("Applications", to: disk.url.appending(path: "Real"))
    let g = SafetyGuard(home: home.url, applicationFolders: [link])
    #expect(g.checkApp(link.appending(path: "A.app"))
        == .denied("Not an app in an Applications folder"))
}
