import Foundation

/// A software project folder, found by `ProjectDiscovery`.
struct Project: Sendable {
    /// The project folder, spelled like the project root it was found under.
    let root: URL
    /// The newest change to one of the project's own files near its top (spec §5.4). Never a date in
    /// `node_modules` or `.git`, which change whenever a package is installed or a commit is made.
    let lastActivity: Date
    /// The project's path below the project root it was found under (`acme/uat/app_v2`).
    /// The last folder name alone repeats across projects; this does not. A project that is a project
    /// root itself is named after that root.
    let name: String

    /// Whether the project was worked on within the last `inactiveAfterDays` days (exactly that many still counts).
    func isActive(at now: Date, inactiveAfterDays: Int) -> Bool {
        now.timeIntervalSince(lastActivity) <= Double(inactiveAfterDays) * 86_400
    }
}

/// Finds the project folders under `CoreEnvironment.projectRoots` (spec §5.4).
///
/// Walking a project root must stay cheap and bounded, because it holds 50 GB of `node_modules`:
/// - `node_modules` is reported and never entered, and neither are `.git`, `Pods`, `DerivedData`, `build`
///   or a package (`.app`, `.xcarchive`, `.xcodeproj`...).
/// - `.next`, `.expo`, `.gradle`, `.cxx`, `.build`, `.dart_tool` and the `target` of a Cargo project are not entered
///   either. They are build output (all but `.cxx` are offered for deletion as a whole), and build output holds copies of
///   `node_modules` that would otherwise show up as extra, overlapping items: Next.js puts one in
///   `.next/standalone`, and Android's CMake output (`android/app/.cxx`) mirrors the absolute path of the
///   sources it compiles, `node_modules` included.
/// - Tool folders are not entered: `.nvm`, `.vscode`, `.vscode-insiders`, `.cursor`, `.yarn`, `.cache`, `.local`,
///   `.config`, `.npm`, `.pnpm-store`, `.bun`, `.android`, `.cargo` and `.rustup`. They hold `node_modules` that
///   belong to a tool, not to a project (npm itself and the global packages in `.nvm/versions/node/*/lib`, editor
///   extensions, Yarn PnP's `.yarn/unplugged`), and some are caches other rules already offer. Every other hidden
///   folder is walked, so projects in `.worktrees` are found.
/// - Neither is Go's module cache (`pkg/mod`, when `~/go` is a project folder). `cache.go` offers it as a whole.
/// - Neither is a folder named `Library`, at any depth below a project root. macOS uses that name for the support
///   folders of a home and of every app container (`~/Library`, `Containers/<id>/Data/Library`, a copied-over
///   old home), which hold app data and caches, never one's own projects; Unity's `Library` is a cache too. At
///   worst a project kept in a folder that happens to be called `Library` is not offered, which never deletes
///   anything by mistake. A project root that is itself called `Library` is walked, since the user chose it.
/// - Symbolic links are never followed: a link is neither entered nor reported, and a project root that is
///   itself a link is not walked.
/// - Unreadable folders are skipped; they never stop the walk.
enum ProjectDiscovery {
    /// Every `node_modules` below the project roots with the project that owns it (its parent folder).
    /// Projects nested in one another (a worktree, a monorepo package) are separate projects, each with
    /// its own `node_modules` and its own activity date. Sorted by path.
    static func nodeModules(in env: CoreEnvironment) throws -> [(project: Project, nodeModules: URL)] {
        let now = env.now()
        var found: [(project: Project, nodeModules: URL)] = []
        var seen = Set<String>()
        try walk(env.projectRoots, onFolder: { _ in }, onNodeModules: { location in
            guard seen.insert(location.url.path).inserted else { return }
            found.append((project(at: location.parent, now: now), location.url))
        })
        return found.sorted { $0.nodeModules.path < $1.nodeModules.path }
    }

    /// Every folder below the project roots (and every root) that `marker` accepts, as a project.
    /// `marker` is given the candidate project folder, for instance to look for `package.json` in it.
    /// Sorted by path.
    static func projects(in env: CoreEnvironment, marker: (URL) -> Bool) throws -> [Project] {
        let now = env.now()
        var found: [Project] = []
        var seen = Set<String>()
        try walk(env.projectRoots, onFolder: { location in
            guard seen.insert(location.url.path).inserted, marker(location.url) else { return }
            found.append(project(at: location, now: now))
        }, onNodeModules: { _ in })
        return found.sorted { $0.root.path < $1.root.path }
    }

    // MARK: - Project markers (spec §5.3)

    /// `android/settings.gradle` or `android/settings.gradle.kts`.
    static func hasAndroidSettings(_ project: URL) -> Bool {
        let android = project.appending(path: "android", directoryHint: .isDirectory)
        return children(of: android).contains {
            $0.hasPrefix("settings.gradle") && fileType(at: android.appending(path: $0, directoryHint: .notDirectory)) == S_IFREG
        }
    }

    /// An Xcode project folder (`ios/*.xcodeproj`).
    static func hasXcodeProject(_ project: URL) -> Bool {
        let ios = project.appending(path: "ios", directoryHint: .isDirectory)
        return children(of: ios).contains {
            $0.hasSuffix(".xcodeproj") && fileType(at: ios.appending(path: $0, directoryHint: .isDirectory)) == S_IFDIR
        }
    }

    /// `ios/Podfile`.
    static func hasPodfile(_ project: URL) -> Bool {
        hasFile("ios/Podfile", in: project)
    }

    /// `package.json`.
    static func hasPackageJSON(_ project: URL) -> Bool {
        hasFile("package.json", in: project)
    }

    /// A Cargo project whose `target` was made by cargo, which leaves `CACHEDIR.TAG` (or, before that existed, only
    /// `.rustc_info.json`) in it. `target` is too common a name to go by `Cargo.toml` alone.
    static func hasCargoTarget(_ project: URL) -> Bool {
        hasFile("Cargo.toml", in: project)
            && (hasFile("target/CACHEDIR.TAG", in: project) || hasFile("target/.rustc_info.json", in: project))
    }

    /// `pubspec.yaml`: any Dart package, Flutter or not.
    static func hasPubspec(_ project: URL) -> Bool { hasFile("pubspec.yaml", in: project) }

    /// A project that uses the Flutter SDK and whose `build` was made by its tools.
    ///
    /// Neither a pubspec nor the name `build` is enough: plain Dart packages keep source in a folder of that name (the
    /// `build` package of dart-lang/build is one). So `build` must hold something only Flutter's tools put there, and
    /// must not be a package itself.
    static func hasFlutterBuild(_ project: URL) -> Bool {
        let build = project.appending(path: "build", directoryHint: .isDirectory)
        return usesFlutter(project) && !hasPubspec(build)
            && flutterOutput.contains { fileType(at: build.appending(path: $0, directoryHint: .notDirectory)) != nil }
    }

    /// What Flutter's tools leave in `build`, by platform.
    private static let flutterOutput = [
        ".last_build_id", "flutter_assets",
        "app/intermediates", "app/outputs",
        "ios/iphoneos", "ios/iphonesimulator", "macos/Build",
        "web/main.dart.js", "web/flutter_bootstrap.js", "web/flutter_service_worker.js",
        "linux/x64", "linux/arm64", "windows/x64", "windows/arm64",
    ]

    /// Whether the pubspec depends on the Flutter SDK (`sdk: flutter`).
    private static func usesFlutter(_ project: URL) -> Bool {
        guard hasPubspec(project),
              let data = try? Data(contentsOf: project.appending(path: "pubspec.yaml", directoryHint: .notDirectory))
        else { return false }
        return String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline).contains { line in
            line.wholeMatch(of: /\s+sdk:\s*["']?flutter["']?\s*(#.*)?/) != nil
        }
    }

    /// `Package.swift`.
    static func hasSwiftPackage(_ project: URL) -> Bool { hasFile("Package.swift", in: project) }

    private static func hasFile(_ relPath: String, in project: URL) -> Bool {
        fileType(at: project.appending(path: relPath, directoryHint: .notDirectory)) == S_IFREG
    }

    /// Whether `relPath` (such as `android/app/build`) below `project` is a real folder: every component
    /// on the way must be a folder too, so a link in the middle cannot lead out of the project.
    static func containsRealFolder(_ relPath: String, in project: URL) -> Bool {
        var current = project
        for component in relPath.split(separator: "/") {
            current = current.appending(path: String(component), directoryHint: .isDirectory)
            guard fileType(at: current) == S_IFDIR else { return false }
        }
        return true
    }

    /// Whether `folder` is Go's module cache: a `pkg/mod` with the `cache/download` that Go keeps in it.
    private static func isGoModuleCache(_ folder: URL) -> Bool {
        folder.lastPathComponent == "mod" && folder.deletingLastPathComponent().lastPathComponent == "pkg"
            && containsRealFolder("cache/download", in: folder)
    }

    // MARK: - Walking

    private static let nodeModulesName = "node_modules"
    private static let cargoTargetName = "target"

    /// Folders that are never entered or considered as projects: version control, build output, and the folders
    /// tools and macOS keep their own files in (see the type's documentation).
    private static let skippedFolders: Set<String> = [
        ".git", "Pods", "DerivedData", "build", ".next", ".expo", ".gradle", ".cxx", ".build", ".dart_tool",
        "Library",
        ".nvm", ".vscode", ".vscode-insiders", ".cursor", ".yarn", ".cache", ".local", ".config", ".npm",
        ".pnpm-store", ".bun", ".android", ".cargo", ".rustup",
    ]

    /// Folders that are excluded when measuring a project's activity.
    private static let excludedFromActivity: Set<String> = [nodeModulesName, ".git"]

    /// Requested up front, so the enumerator reads them while it lists each folder rather than on every lookup.
    private static let walkKeys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .isPackageKey]
    private static let walkKeySet = Set(walkKeys)

    private static let activityKeys: [URLResourceKey] = [
        .isDirectoryKey, .isSymbolicLinkKey, .isRegularFileKey, .contentModificationDateKey,
    ]
    private static let activityKeySet = Set(activityKeys)

    /// A folder found below a project root.
    private struct Location {
        /// The project root being walked, exactly as given.
        let root: URL
        /// How many levels the folder is below `root` (0 is `root` itself).
        let level: Int
        /// The folder as the enumerator reported it. Foundation resolves symlinks in the ancestors of the
        /// root (`/tmp` becomes `/private/tmp`), so this is only good for reading, never for building paths.
        let reported: URL

        /// Path components of the folder below `root`.
        var components: [String] { Array(reported.pathComponents.suffix(level)) }

        /// The folder, spelled below `root` as given, so items stay lexically below the caller's own paths
        /// (`SafetyGuard` compares paths lexically).
        var url: URL {
            let components = components
            return components.isEmpty ? root : root.appending(path: components.joined(separator: "/"), directoryHint: .isDirectory)
        }

        /// The folder that contains this one.
        var parent: Location {
            Location(root: root, level: level - 1, reported: reported.deletingLastPathComponent())
        }

        /// `acme/uat/app_v2`; the root's own name for the root itself.
        var name: String {
            let components = components
            return components.isEmpty ? root.lastPathComponent : components.joined(separator: "/")
        }
    }

    /// Walks each of `roots` that is a real folder, calling `onFolder` for the root and for every folder
    /// below it that may hold a project, and `onNodeModules` for every `node_modules` folder (which is not entered).
    private static func walk(
        _ roots: [URL],
        onFolder: (Location) -> Void,
        onNodeModules: (Location) -> Void
    ) throws {
        for root in roots where fileType(at: root) == S_IFDIR {
            try Task.checkCancellation()
            onFolder(Location(root: root, level: 0, reported: root))
            guard let enumerator = FileManager.default.enumerator(
                at: root,
                includingPropertiesForKeys: walkKeys,
                options: [],
                errorHandler: { _, _ in true } // an unreadable folder is simply left out
            ) else { continue }

            /// Visits one entry; returns `false` when the walk is finished.
            func visitNext() throws -> Bool {
                guard let url = enumerator.nextObject() as? URL else { return false }
                try Task.checkCancellation()
                guard let values = try? url.resourceValues(forKeys: walkKeySet) else { return true }
                // A link is neither reported nor entered. The enumerator never follows one, so it needs no
                // `skipDescendants()`; called on anything but a folder, that call makes Foundation skip the next
                // folder it would have entered, silently dropping a whole project. It is only called on folders, below.
                if values.isSymbolicLink == true { return true }
                guard values.isDirectory == true else { return true }

                let location = Location(root: root, level: enumerator.level, reported: url)
                let name = url.lastPathComponent
                if name == nodeModulesName {
                    onNodeModules(location)
                    enumerator.skipDescendants()
                } else if skippedFolders.contains(name) || values.isPackage == true
                            || (name == cargoTargetName && hasCargoTarget(url.deletingLastPathComponent()))
                            || isGoModuleCache(url) {
                    enumerator.skipDescendants()
                } else {
                    onFolder(location)
                }
                return true
            }

            // Each step creates autoreleased URLs and resource-value dictionaries; without draining them per
            // entry, memory would grow with the number of entries in the tree (see `DirectorySizer`).
            while try autoreleasepool(invoking: visitNext) {}
        }
    }

    // MARK: - Projects

    private static func project(at location: Location, now: Date) -> Project {
        let lastActivity = autoreleasepool {
            newestChange(in: location.reported) ?? modificationDate(of: location.reported) ?? now
        }
        return Project(root: location.url, lastActivity: lastActivity, name: location.name)
    }

    /// The newest modification date among the regular files at most two levels below `root` (`root/a.json`,
    /// `root/src/a.ts`), leaving out `node_modules` and `.git`. `nil` when there is no such file.
    private static func newestChange(in root: URL) -> Date? {
        guard let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: activityKeys,
            options: [],
            errorHandler: { _, _ in true }
        ) else { return nil }

        var newest: Date?
        func visitNext() -> Bool {
            guard let url = enumerator.nextObject() as? URL else { return false }
            // `skipDescendants()` is only called on a folder. Called on anything else (in a git worktree `.git` is a
            // file) it makes Foundation skip the next folder it would have entered, which hides the files below
            // it. So an excluded name that is not a folder is just left out, without that call.
            guard let values = try? url.resourceValues(forKeys: activityKeySet) else { return true }
            let isExcluded = excludedFromActivity.contains(url.lastPathComponent)
            if values.isDirectory == true {
                // A folder at the second level is not entered: its files would be three levels down.
                if isExcluded || enumerator.level >= 2 { enumerator.skipDescendants() }
            } else if !isExcluded, values.isRegularFile == true, let date = values.contentModificationDate,
                      newest.map({ date > $0 }) ?? true {
                newest = date
            }
            return true
        }
        while autoreleasepool(invoking: visitNext) {}
        return newest
    }

    /// The newest modification date of `folder` itself and of everything at most three levels inside it, folders
    /// included. A build changes little near the top of its folder: an ordinary `cargo build` only leaves a new date on
    /// `target/debug` or on the `incremental` folder in it.
    static func newestChange(insideBuildFolder folder: URL) -> Date? {
        var newest = modificationDate(of: folder)
        guard let enumerator = FileManager.default.enumerator(
            at: folder, includingPropertiesForKeys: activityKeys, options: [], errorHandler: { _, _ in true }
        ) else { return newest }
        func visitNext() -> Bool {
            guard let url = enumerator.nextObject() as? URL else { return false }
            guard let values = try? url.resourceValues(forKeys: activityKeySet) else { return true }
            // Only called on a folder; see `newestChange(in:)`.
            if values.isDirectory == true, enumerator.level >= 3 { enumerator.skipDescendants() }
            if values.isSymbolicLink != true, let date = values.contentModificationDate, newest.map({ date > $0 }) ?? true {
                newest = date
            }
            return true
        }
        while autoreleasepool(invoking: visitNext) {}
        return newest
    }

    private static func modificationDate(of url: URL) -> Date? {
        try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }

    // MARK: - File system

    /// The type of the file itself (`S_IFDIR`, `S_IFREG`, `S_IFLNK`...), never of a link's target.
    /// `nil` when it does not exist or cannot be inspected.
    private static func fileType(at url: URL) -> mode_t? {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return nil }
        return info.st_mode & S_IFMT
    }

    /// The names inside `dir`; empty when it is missing, unreadable, or a link.
    private static func children(of dir: URL) -> [String] {
        guard fileType(at: dir) == S_IFDIR else { return [] }
        return (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
    }
}

// MARK: - Rules

extension Discovery {
    /// Every `node_modules` below the project roots, named after its project's path below its root
    /// (`acme/uat/app_v2`; the last folder name alone is ambiguous). The detail is how long ago the
    /// project was last worked on, and a project worked on within `inactiveAfterDays` carries the `active` badge.
    /// A `node_modules` whose folder has no `package.json` is not a project's own dependencies, so it carries the
    /// `noPackageJSON` badge, which keeps it from being ticked by default.
    static func nodeModules() -> Function {
        { env in
            let now = env.now()
            return try ProjectDiscovery.nodeModules(in: env).map { project, nodeModules in
                var badges: [Badge] = []
                if project.isActive(at: now, inactiveAfterDays: env.inactiveAfterDays) { badges.append(.active) }
                if !ProjectDiscovery.hasPackageJSON(project.root) { badges.append(.noPackageJSON) }
                return DiscoveredItem(
                    url: nodeModules,
                    displayName: project.name,
                    detail: relativeAge(of: project.lastActivity, now: now),
                    lastActivity: project.lastActivity,
                    badges: badges
                )
            }
        }
    }

    /// Each of `artifacts` (folders relative to a project, such as `android/app/build`) that exists in a
    /// project accepted by `marker`, named `<project path below its root>/<artifact>`
    /// (`kavitorihr/kavitorihr_mobile/android/app/build`). Each item carries its project's last activity.
    static func projectBuilds(artifacts: [String], marker: @escaping @Sendable (URL) -> Bool) -> Function {
        projectBuilds(artifacts.map { BuildFolder(path: $0, marker: marker) }, countsBuilding: false)
    }

    /// A build folder, relative to a project, and what the project must look like for it to be one.
    struct BuildFolder: Sendable {
        let path: String
        let marker: @Sendable (URL) -> Bool

        func exists(in project: URL) -> Bool {
            // A folder that is not there is the common case, so that is checked before the marker.
            ProjectDiscovery.containsRealFolder(path, in: project) && marker(project)
        }
    }

    /// Like `projectBuilds(artifacts:marker:)`, with a marker for each folder. With `countsBuilding`, for a rule that
    /// ticks only inactive projects, building a project counts as working on it, and each item says how long ago that
    /// was, like `nodeModules()` does.
    static func projectBuilds(_ folders: [BuildFolder], countsBuilding: Bool) -> Function {
        { env in
            let now = env.now()
            let projects = try ProjectDiscovery.projects(in: env) { project in
                folders.contains { $0.exists(in: project) }
            }
            return projects.flatMap { project -> [DiscoveredItem] in
                let present = folders.filter { $0.exists(in: project.root) }.map(\.path)
                func url(_ path: String) -> URL { project.root.appending(path: path, directoryHint: .isDirectory) }

                var lastActivity = project.lastActivity
                if countsBuilding {
                    let builds = present.compactMap { ProjectDiscovery.newestChange(insideBuildFolder: url($0)) }
                    lastActivity = builds.reduce(lastActivity, max)
                }
                let isActive = Project(root: project.root, lastActivity: lastActivity, name: project.name)
                    .isActive(at: now, inactiveAfterDays: env.inactiveAfterDays)
                return present.map { path in
                    DiscoveredItem(
                        url: url(path),
                        displayName: "\(project.name)/\(path)",
                        detail: countsBuilding ? relativeAge(of: lastActivity, now: now) : nil,
                        lastActivity: lastActivity,
                        badges: countsBuilding && isActive ? [.active] : []
                    )
                }
            }
        }
    }

    /// `"today"`, `"1 day"`, `"2 days"`: whole days since `date`. A date in the future counts as today.
    private static func relativeAge(of date: Date, now: Date) -> String {
        let days = Int(max(0, now.timeIntervalSince(date)) / 86_400)
        switch days {
        case 0: return "today"
        case 1: return "1 day"
        default: return "\(days) days"
        }
    }
}
