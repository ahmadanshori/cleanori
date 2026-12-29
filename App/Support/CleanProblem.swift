import CleanoriCore
import Foundation

/// Why a clean could not start, for an alert.
struct CleanProblem {
    let title: String
    let message: String
}

/// What the report banner needs besides the `CleanReport` itself.
struct CleanReportContext {
    /// Item ID to item name for the items of the last clean (for the skipped and failed lists).
    var names: [String: String] = [:]
    /// Whether the sizes behind "Freed" and "moved to Trash" may be off (ruling R11).
    var freedIsApproximate = false
    var trashedIsApproximate = false
    /// A line under the banner's title, for something the report itself does not say (Large Files: files that
    /// changed after the confirmation sheet was shown).
    var note: String?
    /// The headline tells of something that did not happen, so the banner must not show a checkmark.
    var isProblem = false
    /// What is still there although it was meant to go. The banner offers to show it in Finder.
    var stayed: [URL] = []
    /// The permission that was missing for what failed. The banner offers to open its page in System Settings.
    var permission: PrivacySetting?
}
