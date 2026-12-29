/// Why an item cannot be selected for cleaning.
public enum LockReason: Sendable, Equatable {
    case appRunning(name: String)
    case processRunning(name: String)
    case managedByDeveloperJunk
    /// `SafetyGuard` would refuse to touch the item (a package in `~/Pictures`, a folder in `~/Documents`...).
    case protectedLocation
    // Why the Uninstaller leaves an app alone.
    /// It belongs to another user, usually root: macOS would ask for an administrator's password.
    case needsAdministrator
    /// It sits in a folder of its own in Applications, often with other parts beside it.
    case inSubfolder
    case partOfMacOS
    case thisApp

    public var label: String {
        switch self {
        case .appRunning(let name), .processRunning(let name):
            "\(name) is running"
        case .managedByDeveloperJunk:
            "Managed in Developer Junk"
        case .protectedLocation:
            "Protected location"
        case .needsAdministrator:
            "Needs an administrator"
        case .inSubfolder:
            "Remove it in Finder"
        case .partOfMacOS:
            "Part of macOS"
        case .thisApp:
            "This app"
        }
    }
}
