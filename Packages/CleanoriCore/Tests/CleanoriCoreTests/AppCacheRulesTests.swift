import Foundation
import Testing
import CleanoriCore

private func scan(
    _ ruleID: String, in home: TempHome, running: Set<String> = []
) async throws -> [ScanItem] {
    let rule = try #require(Catalog.rule(id: ruleID))
    let env = CoreEnvironment.test(home: home, processes: FakeProcessInspector(bundleIDs: running))
    return try await JunkScanner(env: env, rules: [rule]).scan().groups.flatMap(\.items)
}

private func names(_ items: [ScanItem]) -> [String] {
    items.map(\.displayName).sorted()
}

// MARK: - Browsers and Electron apps

@Test func findsBrowserCachesWithTheirOwnLock() async throws {
    let home = try TempHome(); defer { home.cleanup() }
    try home.file("Library/Caches/Google/Chrome/Default/Cache/x", bytes: 16)
    try home.file("Library/Caches/Firefox/Profiles/x", bytes: 16)

    let items = try await scan("cache.browsers", in: home, running: ["com.google.Chrome"])

    #expect(names(items) == ["Firefox", "Google/Chrome"])
    let chrome = try #require(items.first { $0.displayName == "Google/Chrome" })
    let firefox = try #require(items.first { $0.displayName == "Firefox" })
    #expect(chrome.url.path == home.url.appending(path: "Library/Caches/Google/Chrome").path)
    #expect(chrome.lock == .appRunning(name: "Google Chrome"))
    #expect(firefox.lock == nil)
    #expect(items.allSatisfy { !$0.isSelectedByDefault })
}

@Test func findsElectronCachesOfInstalledApps() async throws {
    let home = try TempHome(); defer { home.cleanup() }
    try home.app("Applications/Visual Studio Code.app", id: "com.microsoft.VSCode", name: "Code")
    for folder in ["Cache", "Code Cache", "GPUCache", "CachedData", "User", "Local Storage"] {
        try home.file("Library/Application Support/Code/\(folder)/x", bytes: 16)
    }

    let items = try await scan("cache.browsers", in: home)
    #expect(names(items) == ["Code/Cache", "Code/CachedData", "Code/Code Cache", "Code/GPUCache"])
    #expect(items.allSatisfy { $0.detail == "Visual Studio Code" && $0.lock == nil && !$0.isSelectedByDefault })

    let locked = try await scan("cache.browsers", in: home, running: ["com.microsoft.VSCode"])
    #expect(locked.count == 4)
    #expect(locked.allSatisfy { $0.lock == .appRunning(name: "Visual Studio Code") })
}

@Test func electronFolderWithoutAnInstalledAppIsNotListed() async throws {
    let home = try TempHome(); defer { home.cleanup() }
    try home.file("Library/Application Support/Gone/Cache/x", bytes: 16)
    try home.file("Library/Application Support/Gone/Code Cache/x", bytes: 16)
    #expect(try await scan("cache.browsers", in: home).isEmpty)
}

@Test func folderWithOnlyACacheFolderIsNotListed() async throws {
    let home = try TempHome(); defer { home.cleanup() }
    // Without Chromium's own folders beside it, nothing says that `Cache` is a cache of the kind meant here.
    try home.app("Applications/Notes Plus.app", id: "com.x.Notes")
    try home.file("Library/Application Support/Notes Plus/Cache/x", bytes: 16)
    #expect(try await scan("cache.browsers", in: home).isEmpty)
}

@Test func linkedCacheFoldersAreNotListed() async throws {
    let home = try TempHome(); defer { home.cleanup() }
    let elsewhere = try home.dir("Elsewhere/Chrome")
    try home.app("Applications/Code.app", id: "com.microsoft.VSCode")
    try home.file("Library/Application Support/Code/GPUCache/x", bytes: 16)
    try home.symlink("Library/Application Support/Code/Cache", to: elsewhere)
    try home.symlink("Library/Caches/Firefox", to: elsewhere)
    // The link can also be further up.
    try home.symlink("Library/Caches/Google", to: home.url.appending(path: "Elsewhere"))
    #expect(names(try await scan("cache.browsers", in: home)) == ["Code/GPUCache"])
}
