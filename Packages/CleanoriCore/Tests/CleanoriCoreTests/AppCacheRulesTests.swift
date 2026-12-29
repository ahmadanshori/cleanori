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

// MARK: - App caches

@Test func appCachesListOnlyWhatCanBeNamed() async throws {
    let home = try TempHome(); defer { home.cleanup() }
    try home.app("Applications/App.app", id: "com.x.App")
    try home.app("Applications/Unity Hub.app", id: "com.unity3d.unityhub")
    for folder in [
        "com.x.App", "com.x.App.ShipIt", "UnityHub", "io.sentry", "electron",
        "com.apple.Music", "COM.APPLE.Safari", "GeoServices", "Homebrew", "Google", "something",
    ] {
        try home.file("Library/Caches/\(folder)/x", bytes: 16)
    }
    try home.file("Library/Caches/com.x.file", bytes: 16)
    try home.symlink("Library/Caches/com.x.Linked", to: try home.dir("Elsewhere"))

    let items = try await scan("cache.apps", in: home)

    #expect(names(items) == ["UnityHub", "com.x.App", "com.x.App.ShipIt", "electron", "io.sentry"])
    #expect(items.first { $0.displayName == "UnityHub" }?.detail == "Unity Hub")
    #expect(items.first { $0.displayName == "io.sentry" }?.detail == nil)
    #expect(items.allSatisfy { !$0.isSelectedByDefault && $0.method == .trash && $0.lock == nil })
}

@Test func appCacheIsLockedWhileItsAppRuns() async throws {
    let home = try TempHome(); defer { home.cleanup() }
    try home.app("Applications/App.app", id: "com.x.App")
    try home.file("Library/Caches/com.x.App.ShipIt/x", bytes: 16)
    // Runs from somewhere Cleanori does not look, so only the folder's name says whose it is.
    try home.file("Library/Caches/com.y.Portable/x", bytes: 16)
    try home.file("Library/Caches/electron/x", bytes: 16)

    let items = try await scan("cache.apps", in: home, running: ["com.x.App", "com.y.Portable"])

    #expect(items.first { $0.displayName == "com.x.App.ShipIt" }?.lock == .appRunning(name: "App"))
    #expect(items.first { $0.displayName == "com.y.Portable" }?.lock == .appRunning(name: "com.y.Portable"))
    #expect(items.first { $0.displayName == "electron" }.map { $0.lock == nil } == true)
}

@Test func appCacheOfAnAppInstalledElsewhereIsLockedWhileItRuns() async throws {
    let home = try TempHome(); defer { home.cleanup() }
    try home.file("Library/Caches/com.y.Portable.ShipIt/x", bytes: 16)
    // The Unity editor is `com.unity3d.UnityEditor5.x` and lives deep in /Applications/Unity.
    try home.file("Library/Caches/com.unity3d.UnityEditor/x", bytes: 16)
    try home.file("Library/Caches/com.z.Other/x", bytes: 16)

    let items = try await scan("cache.apps", in: home, running: ["com.y.Portable", "com.unity3d.UnityEditor5.x"])

    let locked = Dictionary(uniqueKeysWithValues: items.map { ($0.displayName, $0.lock != nil) })
    #expect(locked == ["com.y.Portable.ShipIt": true, "com.unity3d.UnityEditor": true, "com.z.Other": false])
}

@Test(arguments: ["org.mozilla.firefox", "org.mozilla.firefoxdeveloperedition", "org.mozilla.nightly"])
func everyFirefoxLocksTheFolderTheyShare(running: String) async throws {
    let home = try TempHome(); defer { home.cleanup() }
    try home.file("Library/Caches/Firefox/Profiles/x", bytes: 16)
    let items = try await scan("cache.browsers", in: home, running: [running])
    #expect(items.map(\.lock) == [.appRunning(name: "Firefox")])
}

// MARK: - AI models

@Test func huggingFaceOffersOnlyTheModels() async throws {
    let home = try TempHome(); defer { home.cleanup() }
    try home.file(".cache/huggingface/hub/models--a--b/blobs/x", bytes: 16)
    // The login sits right beside the models.
    try home.file(".cache/huggingface/token", bytes: 16)
    try home.file(".cache/huggingface/stored_tokens", bytes: 16)
    try home.file(".cache/huggingface/xet/x", bytes: 16)

    let items = try await scan("ai.huggingface", in: home)

    #expect(names(items) == [".cache/huggingface/hub"])
    #expect(items.allSatisfy { !$0.isSelectedByDefault && $0.method == .trash })
}

@Test func linkedHuggingFaceHubIsNotListed() async throws {
    let home = try TempHome(); defer { home.cleanup() }
    try home.dir(".cache/huggingface")
    try home.symlink(".cache/huggingface/hub", to: try home.dir("Elsewhere/hub"))
    #expect(try await scan("ai.huggingface", in: home).isEmpty)
}

// MARK: - All rules together

@Test func noTwoRulesOfferTheSameFolder() async throws {
    let home = try TempHome(); defer { home.cleanup() }
    try home.app("Applications/Google Chrome.app", id: "com.google.Chrome", name: "Chrome")
    try home.app("Applications/Firefox.app", id: "org.mozilla.firefox")
    try home.app("Applications/Code.app", id: "com.microsoft.VSCode")
    for file in [
        "Library/Developer/Xcode/DerivedData/A/x",
        ".npm/_cacache/x", ".npm/_npx/x", "Library/pnpm/store/x", ".bun/install/cache/x", ".gradle/caches/x",
        ".cargo/registry/x", ".cargo/git/x", "go/pkg/mod/x", ".cache/huggingface/hub/x",
        "Developer/web/package.json", "Developer/web/node_modules/a/x", "Developer/web/.next/x",
        "Developer/web/android/settings.gradle", "Developer/web/android/app/build/x", "Developer/web/android/.gradle/x",
        "Developer/r/Cargo.toml", "Developer/r/target/CACHEDIR.TAG",
        "Developer/f/build/app/outputs/x", "Developer/f/.dart_tool/x",
        "Developer/f/android/settings.gradle", "Developer/f/android/.gradle/x",
        "Developer/f/ios/Podfile", "Developer/f/ios/Pods/x",
        "Developer/s/Package.swift", "Developer/s/.build/x",
        "Library/Application Support/Code/Cache/x", "Library/Application Support/Code/GPUCache/x",
    ] {
        try home.file(file, bytes: 16)
    }
    try home.text("Developer/f/pubspec.yaml", "dependencies:\n  flutter:\n    sdk: flutter\n")
    let caches = [
        "pnpm", "Yarn", "go-build", "Homebrew", "org.swift.swiftpm", "CocoaPods", "ReactNative", "pip",
        "Google/Chrome", "Google/Chrome Canary", "Microsoft Edge", "BraveSoftware/Brave-Browser", "Firefox", "Vivaldi",
        "Chromium", "com.microsoft.VSCode", "electron",
    ]
    for cache in caches { try home.file("Library/Caches/\(cache)/x", bytes: 16) }

    let items = try await JunkScanner(env: .test(home: home)).scan().groups.flatMap(\.items)

    // Everything in `Library/Caches` above is offered by some rule, so the check below has something to find.
    let offered = Set(items.map(\.url.path))
    for cache in caches {
        #expect(offered.contains(home.url.appending(path: "Library/Caches/\(cache)").path), "\(cache)")
    }
    #expect(offered.count == items.count)
    for item in items {
        let inside = items.filter { $0.id != item.id && $0.url.path.hasPrefix(item.url.path + "/") }
        #expect(inside.isEmpty, "\(item.id) holds \(inside.map(\.id))")
    }
}
