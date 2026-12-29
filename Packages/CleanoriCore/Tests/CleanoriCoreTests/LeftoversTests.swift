import Foundation
import Testing
import CleanoriCore

/// The leftovers of the app at `rel`, as path below `Library` → whether it is certain.
private func leftovers(of rel: String, in home: TempHome) throws -> [String: Bool] {
    let apps = InstalledApps.find(in: [
        home.url.appending(path: "Applications", directoryHint: .isDirectory),
        home.url.appending(path: "MoreApplications", directoryHint: .isDirectory),
    ])
    let path = home.url.appending(path: rel).path
    let app = try #require(apps.apps.first { $0.url.path == path })
    let library = home.url.appending(path: "Library").path + "/"
    let found = apps.leftovers(of: app, home: home.url)
    #expect(found.map(\.url.path) == found.map(\.url.path).sorted())
    return Dictionary(uniqueKeysWithValues: found.map { (String($0.url.path.dropFirst(library.count)), $0.isCertain) })
}

@Test func appsHaveAVersionAndTheirOwnExtensions() throws {
    let home = try TempHome(); defer { home.cleanup() }
    try home.app("Applications/App.app", id: "com.x.App", version: "4.2")
    try home.app("Applications/App.app/Contents/PlugIns/Share.appex", id: "com.x.App.Share")
    try home.app("Applications/App.app/Contents/XPCServices/Render.xpc", id: "com.x.App.Render")
    // Many apps carry this one, so it says nothing about whose its data is.
    try home.app("Applications/App.app/Contents/XPCServices/Updater.xpc", id: "org.sparkle-project.Updater")
    let app = try #require(InstalledApps.find(in: [home.url.appending(path: "Applications")]).apps.first)
    #expect(app.version == "4.2")
    #expect(app.extensionIDs == ["com.x.App.Share", "com.x.App.Render"])
}

@Test func certainLeftoversCarryTheBundleID() throws {
    let home = try TempHome(); defer { home.cleanup() }
    try home.app("Applications/App.app", id: "com.x.App")
    try home.app("Applications/App.app/Contents/PlugIns/Share.appex", id: "com.x.App.Share")
    for folder in [
        "Application Support/com.x.App", "Caches/com.x.App", "Saved Application State/com.x.App.savedState",
        "WebKit/com.x.App", "Logs/com.x.App", "Containers/com.x.App", "Containers/com.x.App.Share",
        "Application Scripts/com.x.App",
    ] { try home.dir("Library/\(folder)") }
    for file in [
        "Preferences/com.x.App.plist", "HTTPStorages/com.x.App.binarycookies", "Cookies/com.x.App.binarycookies",
        "LaunchAgents/com.x.App.plist",
    ] { try home.file("Library/\(file)", bytes: 16) }

    let found = try leftovers(of: "Applications/App.app", in: home)

    #expect(found.count == 12)
    #expect(found.values.allSatisfy { $0 }, "\(found)")
}

@Test func uncertainLeftoversAreListedButNotCertain() throws {
    let home = try TempHome(); defer { home.cleanup() }
    try home.app("Applications/Great App.app", id: "com.vendor.App", name: "App")
    for folder in [
        "Application Support/com.vendor.App.installer", "Application Support/App", "Logs/Great App", "Caches/GreatApp",
        "Group Containers/ABCDE12345.com.vendor.App", "Group Containers/group.com.vendor.App.shared",
        "Application Scripts/ABCDE12345.com.vendor.App", "Application Support/Vendor/App", "Caches/Vendor/GreatApp2026.2",
    ] { try home.dir("Library/\(folder)") }
    try home.file("Library/Preferences/ByHost/com.vendor.App.5E32C3A6-A302-5ECC-87AF-39A1BD563545.plist", bytes: 16)
    // The vendor's folder holds other things too, and is never offered as a whole.
    try home.dir("Library/Application Support/Vendor/Something Else")

    let found = try leftovers(of: "Applications/Great App.app", in: home)

    #expect(found.count == 10, "\(found.keys.sorted())")
    #expect(found.values.allSatisfy { !$0 }, "\(found)")
    #expect(found["Application Support/Vendor"] == nil)
    #expect(found["Application Support/Vendor/Something Else"] == nil)
}

@Test func sharedFoldersAreNeverCertain() throws {
    let home = try TempHome(); defer { home.cleanup() }
    try home.app("Applications/Twin.app", id: "com.x.Twin")
    try home.app("Applications/Other/Twin.app", id: "com.y.Twin")
    try home.dir("Library/Application Support/Twin")
    #expect(try leftovers(of: "Applications/Twin.app", in: home) == ["Application Support/Twin": false])

    // The same app installed twice: the copy that stays still needs its data.
    try home.app("Applications/Double.app", id: "com.x.Double")
    try home.app("MoreApplications/Double.app", id: "com.x.Double")
    try home.dir("Library/Application Support/com.x.Double")
    #expect(try leftovers(of: "Applications/Double.app", in: home) == ["Application Support/com.x.Double": false])
    #expect(try leftovers(of: "MoreApplications/Double.app", in: home) == ["Application Support/com.x.Double": false])
}

@Test func foldersOfOtherAppsAreNotLeftovers() throws {
    let home = try TempHome(); defer { home.cleanup() }
    try home.app("Applications/App.app", id: "com.x.App")
    try home.app("Applications/App.app/Contents/XPCServices/Updater.xpc", id: "org.sparkle-project.Updater")
    try home.app("Applications/App Beta.app", id: "com.x.App.beta")
    for folder in [
        "com.x.App.beta", "com.x.App.beta.helper", "com.x.Application", "com.x", "com.apple.Music",
        "org.sparkle-project.Updater", "Something",
    ] { try home.dir("Library/Caches/\(folder)") }
    #expect(try leftovers(of: "Applications/App.app", in: home).isEmpty)
    #expect(try leftovers(of: "Applications/App Beta.app", in: home) == [
        "Caches/com.x.App.beta": true, "Caches/com.x.App.beta.helper": false,
    ])
}

@Test func linkedLeftoversAreNotListed() throws {
    let home = try TempHome(); defer { home.cleanup() }
    try home.app("Applications/App.app", id: "com.x.App")
    try home.dir("Library")
    try home.dir("Elsewhere/com.x.App")
    try home.symlink("Library/Application Support", to: home.url.appending(path: "Elsewhere"))
    try home.dir("Library/Caches")
    try home.symlink("Library/Caches/com.x.App", to: home.url.appending(path: "Elsewhere/com.x.App"))
    #expect(try leftovers(of: "Applications/App.app", in: home).isEmpty)
}
