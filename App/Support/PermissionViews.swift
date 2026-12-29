import AppKit
import CleanoriCore
import SwiftUI

extension PrivacySetting {
    /// Opens the page of this permission in System Settings.
    @MainActor func open() { NSWorkspace.shared.open(settingsURL) }

    /// "Open Full Disk Access", the title of every button that goes there.
    var openTitle: String { "Open \(name)" }
}

/// "Open Full Disk Access": takes the user straight to the page where a permission is given.
struct PermissionButton: View {
    let setting: PrivacySetting

    var body: some View {
        Button(setting.openTitle) { setting.open() }
            .help("Opens System Settings › Privacy & Security › \(setting.name)")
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
