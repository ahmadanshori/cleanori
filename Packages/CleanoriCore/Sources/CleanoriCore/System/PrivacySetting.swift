import Foundation

/// A permission that only the user can give Cleanori, in System Settings › Privacy & Security.
public enum PrivacySetting: Sendable, CaseIterable, Identifiable {
    /// Protected folders: exact sizes, and moving what sandboxed apps keep.
    case fullDiskAccess
    /// Moving an app that another developer made.
    case appManagement

    public var id: Self { self }

    /// The name System Settings gives it.
    public var name: String {
        switch self {
        case .fullDiskAccess: "Full Disk Access"
        case .appManagement: "App Management"
        }
    }

    /// Whether a link can open the page of this permission. Since macOS 27.3 no link opens Full Disk Access (Apple's release
    /// notes, 194595765): it ends at the list in Privacy & Security, and the user has to go on from there.
    public func opensItsOwnPage(on version: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion) -> Bool {
        self != .fullDiskAccess || (version.majorVersion, version.minorVersion) < (27, 3)
    }

    /// Opens the page of this permission, or the list it is in when that is as far as a link goes.
    public func settingsURL(on version: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion) -> URL {
        let page = switch self {
        case .fullDiskAccess: "Privacy_AllFiles"
        case .appManagement: "Privacy_AppBundles"
        }
        // The old name of the pane is the one Apple dropped for Full Disk Access. The new one still brings its row into view.
        let pane = opensItsOwnPage(on: version)
            ? "com.apple.preference.security" : "com.apple.settings.PrivacySecurity.extension"
        return URL(string: "x-apple.systempreferences:\(pane)?\(page)")!
    }
}

extension CleanReport {
    /// The permission that would let through what macOS refused, or `nil` when nothing failed for lack of one that can be
    /// given. `app` is the ID of the app an uninstall was about.
    public func missingPermission(home: URL, app: String? = nil) -> PrivacySetting? {
        if let app, permissionDenied.contains(app) { return .appManagement }
        return permissionDenied.isEmpty || FullDiskAccess.isGranted(home: home) ? nil : .fullDiskAccess
    }
}
