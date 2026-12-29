import Foundation
import Testing
import CleanoriCore

private func find(in home: TempHome) -> InstalledApps {
    InstalledApps.find(in: [home.url.appending(path: "Applications", directoryHint: .isDirectory)])
}

private func ids(_ apps: [InstalledApp]) -> [String] {
    apps.map(\.bundleID).sorted()
}

@Test func findsAppsAndOneFolderDown() throws {
    let home = try TempHome(); defer { home.cleanup() }
    try home.app("Applications/A.app", id: "com.x.A", name: "Short", displayName: "Long Name")
    try home.app("Applications/Vendor/B.app", id: "com.x.B")
    try home.app("Applications/Vendor/Deeper/C.app", id: "com.x.C")
    try home.app("Applications/A.app/Contents/Library/Helper.app", id: "com.x.Helper")
    let elsewhere = try home.app("Elsewhere/Linked.app", id: "com.x.Linked")
    try home.symlink("Applications/Linked.app", to: elsewhere)
    try home.file("Applications/Broken.app/Contents/Info.plist", bytes: 16)
    try home.app("Applications/NoID.app", id: nil)

    let apps = find(in: home).apps

    #expect(apps.map(\.bundleID) == ["com.x.A", "com.x.B"])
    let a = try #require(apps.first)
    #expect(a.url.path == home.url.appending(path: "Applications/A.app").path)
    #expect(a.displayName == "A")
    #expect(a.names == ["A", "Short", "Long Name"])
}

@Test func missingApplicationFoldersHoldNoApps() throws {
    let home = try TempHome(); defer { home.cleanup() }
    #expect(find(in: home).apps.isEmpty)
    #expect(InstalledApps.find(in: []).apps.isEmpty)
}

@Test func ownersByBundleID() throws {
    let home = try TempHome(); defer { home.cleanup() }
    try home.app("Applications/App.app", id: "com.x.App")
    #expect(ids(find(in: home).owners(ofFolderNamed: "com.x.App")) == ["com.x.App"])
    #expect(ids(find(in: home).owners(ofFolderNamed: "com.X.app")) == ["com.x.App"])
    #expect(ids(find(in: home).owners(ofFolderNamed: "com.x.App.ShipIt")) == ["com.x.App"])
    #expect(find(in: home).owners(ofFolderNamed: "com.x.Application").isEmpty)
    #expect(find(in: home).owners(ofFolderNamed: "com.x").isEmpty)

    try home.app("Applications/App Beta.app", id: "com.x.App.beta")
    #expect(ids(find(in: home).owners(ofFolderNamed: "com.x.App.beta.y")) == ["com.x.App.beta"])
    #expect(ids(find(in: home).owners(ofFolderNamed: "com.x.App.ShipIt")) == ["com.x.App"])
}

@Test func ownersByName() throws {
    let home = try TempHome(); defer { home.cleanup() }
    try home.app("Applications/Visual Studio Code.app", id: "com.microsoft.VSCode", name: "Code")
    try home.app("Applications/Obsidian.app", id: "md.obsidian")
    try home.app("Applications/Unity Hub.app", id: "com.unity3d.unityhub")
    try home.app("Applications/ChatGPT.app", id: "com.openai.codex")
    try home.app("Applications/Twin.app", id: "com.x.Twin")
    try home.app("Applications/Other/Twin.app", id: "com.y.Twin")
    let apps = find(in: home)
    #expect(ids(apps.owners(ofFolderNamed: "Code")) == ["com.microsoft.VSCode"])
    #expect(ids(apps.owners(ofFolderNamed: "obsidian")) == ["md.obsidian"])
    #expect(ids(apps.owners(ofFolderNamed: "UnityHub")) == ["com.unity3d.unityhub"])
    #expect(ids(apps.owners(ofFolderNamed: "Codex")) == ["com.openai.codex"])
    #expect(ids(apps.owners(ofFolderNamed: "Twin")) == ["com.x.Twin", "com.y.Twin"])
    #expect(apps.owners(ofFolderNamed: "Studio").isEmpty)
    #expect(apps.owners(ofFolderNamed: "").isEmpty)
}

@Test func liveEnvironmentLooksInBothApplicationsFolders() {
    let live = CoreEnvironment.live(projectRoots: [], inactiveAfterDays: 60)
    #expect(live.applicationFolders.map(\.path) == ["/Applications", live.home.appending(path: "Applications").path])
}
