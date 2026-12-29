import AppKit
import CleanoriCore
import SwiftUI

/// "Open App Management": takes the user to the page where a permission is given. Where macOS only opens the list that page
/// is in, `FullDiskAccessGuide` comes up beside System Settings and says how to go on.
struct PermissionButton: View {
    let setting: PrivacySetting
    /// Replaces "Open App Management", where the name already stands beside the button.
    var title: String?
    @Environment(\.openWindow) private var openWindow

    private var fullTitle: String { setting.opensItsOwnPage() ? "Open \(setting.name)" : "Turn On \(setting.name)…" }

    var body: some View {
        Button(title ?? fullTitle) {
            if !setting.opensItsOwnPage() { openWindow(id: FullDiskAccessGuide.windowID) }
            NSWorkspace.shared.open(setting.settingsURL())
        }
        .buttonStyle(OutlineButtonStyle())
        .accessibilityLabel(fullTitle)
        .help(
            setting.opensItsOwnPage()
                ? "Opens System Settings › Privacy & Security › \(setting.name)"
                : "Opens Privacy & Security in System Settings, and shows the steps from there"
        )
    }
}

/// The steps to Full Disk Access from the list in Privacy & Security, in a small window that stays in front of System
/// Settings. The names are the ones macOS 27.3 shows.
struct FullDiskAccessGuide: View {
    static let windowID = "full-disk-access-guide"

    private static let steps: [LocalizedStringKey] = [
        "Click **Full Disk Access** in the list.",
        "Turn on **Cleanori**. If it is not there, click **+** and choose it in Applications.",
        "Click **Bypass System Protections**, confirm each line, then **Turn On Full Disk Access**.",
        "Click **Quit & Reopen**.",
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Turn on Full Disk Access")
                .font(.system(size: 15, weight: .bold))
            Text("macOS no longer lets an app open that page itself. From Privacy & Security:")
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 9) {
                ForEach(Array(Self.steps.enumerated()), id: \.offset) { index, step in
                    HStack(alignment: .firstTextBaseline, spacing: 9) {
                        Text("\(index + 1)")
                            .font(.system(size: 11, weight: .bold))
                            .monospacedDigit()
                            .foregroundStyle(.white)
                            .frame(width: 18, height: 18)
                            .background(Theme.accent, in: Circle())
                        Text(step)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            Text("This lets Cleanori read, change and delete all files on this Mac. If you would rather not, click **Choose Folders** in step 3: Cleanori works with those and skips what else macOS protects.")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            Button("Open Privacy & Security") {
                NSWorkspace.shared.open(PrivacySetting.fullDiskAccess.settingsURL())
            }
            .buttonStyle(OutlineButtonStyle())
            .controlSize(.small)
        }
        .font(.system(size: 12.5))
        .fixedSize(horizontal: false, vertical: true)
        .padding(16)
        .frame(width: 330, alignment: .leading)
    }
}

/// A notice that a permission is missing: what the user is without, and the button to give it. The app works without it.
struct PermissionBanner: View {
    let setting: PrivacySetting
    let title: String
    let detail: String
    /// Shows a close button. Without it the notice stays until the permission is there.
    var dismiss: (() -> Void)?

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "lock.shield.fill")
                .font(.system(size: 18))
                .foregroundStyle(Self.amber)
                .frame(width: 24)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                Text(detail)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            PermissionButton(setting: setting)
                .controlSize(.small)

            if let dismiss {
                Button(action: dismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 18, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss")
                .help("Dismiss until the next launch")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Self.amber.opacity(0.12), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Self.amber.opacity(0.4)))
        .accessibilityElement(children: .contain)
    }

    /// The amber of the Move to Trash tag.
    private static let amber = Color(light: Color(hex: 0xB86E00), dark: Color(hex: 0xFFCC66))
}
