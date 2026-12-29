import Foundation

/// A section of the Developer Junk screen, declared in display order.
public enum RuleGroup: String, CaseIterable, Sendable {
    case xcodeDerivedData
    case nodeModules
    case packageCaches
    case projectBuilds
    case rustTargets
    case flutterBuilds
    case swiftBuilds
    case gradle
    case toolCaches
    case browserCaches
    case appCaches
    case aiModels
    case simulators
    case androidSDK
    case deviceSupport
    case archives
    case androidEmulators

    public var title: String {
        switch self {
        case .xcodeDerivedData: "Xcode DerivedData"
        case .nodeModules: "node_modules"
        case .packageCaches: "Package caches"
        case .projectBuilds: "Project builds"
        case .rustTargets: "Rust target"
        case .flutterBuilds: "Flutter builds"
        case .swiftBuilds: "Swift .build"
        case .gradle: "Gradle caches"
        case .toolCaches: "Other tool caches"
        case .browserCaches: "Browser & Electron caches"
        case .appCaches: "App caches"
        case .aiModels: "AI models"
        case .simulators: "iOS Simulators"
        case .androidSDK: "Old Android SDKs"
        case .deviceSupport: "iOS DeviceSupport"
        case .archives: "Xcode Archives"
        case .androidEmulators: "Android emulators"
        }
    }
}

/// Whether the items of a rule start out ticked.
public enum DefaultSelection: Sendable {
    case always
    case never
    /// Ticked when the item's last activity is older than `inactiveAfterDays`.
    case ifInactive
    /// Ticked when the item is unavailable (e.g. a simulator whose runtime was removed).
    case ifUnavailable
}

/// Something that makes an item unsafe to clean while it is happening.
public enum LockCondition: Sendable, Equatable {
    /// A GUI app with this bundle identifier is running.
    case appRunning(bundleID: String, name: String)
    /// An app whose bundle identifier goes with this folder name is running: the same, the start of the folder name
    /// (`com.x.App` for `com.x.App.ShipIt`), or an ID that begins with it (`com.unity3d.UnityEditor5.x` for
    /// `com.unity3d.UnityEditor`). For cache folders whose app is not known to be installed.
    case appOfFolderRunning(folder: String)
    /// The app at `url` is running, or a helper inside it is, whatever that calls itself.
    case bundleRunning(url: URL, name: String)
    /// A process with this executable name is running, optionally with an argument containing a substring.
    case processRunning(executable: String, argumentContains: String?, name: String)

    public static let xcode = LockCondition.appRunning(bundleID: "com.apple.dt.Xcode", name: "Xcode")
    public static let androidStudio = LockCondition.appRunning(
        bundleID: "com.google.android.studio", name: "Android Studio"
    )
    public static let simulator = LockCondition.appRunning(bundleID: "com.apple.iphonesimulator", name: "Simulator")
    public static let gradleDaemon = LockCondition.processRunning(
        executable: "java", argumentContains: "GradleDaemon", name: "Gradle daemon"
    )
    public static let emulator = LockCondition.processRunning(
        executable: "qemu-system-aarch64", argumentContains: nil, name: "Android emulator"
    )
    public static let cargo = LockCondition.processRunning(executable: "cargo", argumentContains: nil, name: "Cargo")
    public static let go = LockCondition.processRunning(executable: "go", argumentContains: nil, name: "Go")
    public static let swiftBuild = LockCondition.processRunning(
        executable: "swift-build", argumentContains: nil, name: "Swift build"
    )
    /// `swift test` and `swift run` build too, under their own names.
    public static let swiftTest = LockCondition.processRunning(
        executable: "swift-test", argumentContains: nil, name: "Swift test"
    )
    public static let swiftRun = LockCondition.processRunning(
        executable: "swift-run", argumentContains: nil, name: "Swift run"
    )

    /// The reason to lock an item right now, or `nil` when the condition does not hold.
    public func evaluate(_ p: any ProcessInspector) -> LockReason? {
        switch self {
        case .appRunning(let bundleID, let name):
            return p.runningBundleIDs().contains(bundleID) ? .appRunning(name: name) : nil
        case .bundleRunning(let url, let name):
            let path = url.path
            let isRunning = p.runningBundleURLs().contains { $0.path == path || $0.path.hasPrefix(path + "/") }
            return isRunning ? .appRunning(name: name) : nil
        case .appOfFolderRunning(let folder):
            let name = folder.lowercased()
            let isRunning = p.runningBundleIDs().contains {
                let id = $0.lowercased()
                return id.hasPrefix(name) || name.hasPrefix(id + ".")
            }
            return isRunning ? .appRunning(name: folder) : nil
        case .processRunning(let executable, let argumentContains, let name):
            let isRunning = p.runningProcesses().contains { process in
                // `executable` may be a bare name or a full path; match on the program name.
                guard process.executable.split(separator: "/").last.map(String.init) == executable else {
                    return false
                }
                guard let argumentContains else { return true }
                return process.arguments.contains { $0.contains(argumentContains) }
            }
            return isRunning ? .processRunning(name: name) : nil
        }
    }
}

/// What a rule's `discover` found, before it is sized and locked.
public struct DiscoveredItem: Sendable {
    public var url: URL
    public var displayName: String
    public var detail: String?
    public var lastActivity: Date?
    public var badges: [Badge]
    public var simulatorUDID: String?
    public var isUnavailable: Bool
    /// What locks this item alone, on top of its rule's locks (the app a cache folder belongs to).
    public var locks: [LockCondition]

    public init(
        url: URL,
        displayName: String,
        detail: String? = nil,
        lastActivity: Date? = nil,
        badges: [Badge] = [],
        simulatorUDID: String? = nil,
        isUnavailable: Bool = false,
        locks: [LockCondition] = []
    ) {
        self.url = url
        self.displayName = displayName
        self.detail = detail
        self.lastActivity = lastActivity
        self.badges = badges
        self.simulatorUDID = simulatorUDID
        self.isUnavailable = isUnavailable
        self.locks = locks
    }
}

/// One kind of cleanable thing: how to find it, how to remove it, and when it is locked (spec §5.3).
public struct CleanupRule: Sendable, Identifiable {
    public let id: String
    public let title: String
    public let group: RuleGroup
    public let method: CleanMethod
    public let defaultSelection: DefaultSelection
    public let locks: [LockCondition]
    /// The tool stores its folders read-only (Go's module cache), so `Cleaner` makes the folders inside an item
    /// writable when that is what keeps it from deleting the item.
    public let unlocksReadOnlyFolders: Bool
    public let regenerateHint: String
    /// Finds the items of this rule on disk. `Cleaner` calls it again to revalidate before removing anything.
    public let discover: @Sendable (CoreEnvironment) async throws -> [DiscoveredItem]

    public init(
        id: String,
        title: String,
        group: RuleGroup,
        method: CleanMethod,
        defaultSelection: DefaultSelection,
        locks: [LockCondition] = [],
        unlocksReadOnlyFolders: Bool = false,
        regenerateHint: String,
        discover: @escaping @Sendable (CoreEnvironment) async throws -> [DiscoveredItem]
    ) {
        self.id = id
        self.title = title
        self.group = group
        self.method = method
        self.defaultSelection = defaultSelection
        self.locks = locks
        self.unlocksReadOnlyFolders = unlocksReadOnlyFolders
        self.regenerateHint = regenerateHint
        self.discover = discover
    }
}
