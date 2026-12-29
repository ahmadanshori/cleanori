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

    /// Opens the page of this permission.
    public var settingsURL: URL {
        let page = switch self {
        case .fullDiskAccess: "Privacy_AllFiles"
        case .appManagement: "Privacy_AppBundles"
        }
        return URL(string: "x-apple.systempreferences:com.apple.preference.security?\(page)")!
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
