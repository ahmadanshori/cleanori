import CleanoriCore
import SwiftUI

/// The last question before an app is removed: the app, and each thing it leaves behind with a checkbox. Only what is
/// certainly the app's starts ticked. Cancel is the default button, as in `ConfirmCleanSheet`.
struct UninstallSheet: View {
    let entry: AppEntry
    /// The IDs of the leftovers that may stay unless Cleanori gets Full Disk Access.
    let needingAccess: Set<String>
    let onCancel: () -> Void
    /// Called with the ticked leftovers.
    let onConfirm: ([ScanItem]) -> Void

    @State private var ticked: Set<String>

    init(
        entry: AppEntry, needingAccess: Set<String> = [],
        onCancel: @escaping () -> Void, onConfirm: @escaping ([ScanItem]) -> Void
    ) {
        self.entry = entry
        self.needingAccess = needingAccess
        self.onCancel = onCancel
        self.onConfirm = onConfirm
        _ticked = State(initialValue: Set(entry.leftovers.filter(\.isSelectedByDefault).map(\.id)))
    }

    private var chosen: [ScanItem] { entry.leftovers.filter { ticked.contains($0.id) } }

    private var totalText: String {
        let items = [entry.item] + chosen
        return items.reduce(0) { $0 + $1.size.bytes }.sizeText(approximate: items.contains { $0.size.isApproximate })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Remove \(entry.app.displayName)?")
                .font(.system(size: 15, weight: .bold))

            HStack(spacing: 8) {
                AppIcon(url: entry.app.url, size: 22)
                Text(entry.app.url.path)
                    .font(.system(size: 12.5))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 8)
                size(of: entry.item)
            }

            if !entry.leftovers.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Left behind in your home folder")
                        .font(.system(size: 11.5, weight: .semibold))
                    leftoverList
                    if entry.leftovers.contains(where: { !$0.isSelectedByDefault && $0.lock == nil }) {
                        Text("What starts unticked may belong to another app too, or only has a similar name.")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                }
            }

            if !needingAccess.isDisjoint(with: ticked) {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "lock.shield.fill")
                        .foregroundStyle(.orange)
                        .accessibilityHidden(true)
                    Text("What is in Containers and Group Containers may stay: macOS protects it from apps without Full Disk Access. Turn that on first, then quit and reopen Cleanori.")
                        .fixedSize(horizontal: false, vertical: true)
                    PermissionButton(setting: .fullDiskAccess)
                        .controlSize(.small)
                }
                .font(.system(size: 11.5))
            }

            Text("Everything goes to the Trash. You can put it back until you empty it.\nLog: ~/Library/Logs/Cleanori")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)

            HStack(spacing: 10) {
                Text("Total \(Text(verbatim: totalText).fontWeight(.bold).foregroundStyle(.primary))")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Cancel", action: onCancel)
                    .buttonStyle(OutlineButtonStyle())
                    .keyboardShortcut(.defaultAction)
                Button("Move to Trash", role: .destructive) { onConfirm(chosen) }
                    .buttonStyle(PrimaryButtonStyle(gradient: Theme.uninstallerPrimaryGradient))
            }
        }
        .padding(20)
        .frame(width: 520)
        .onExitCommand(perform: onCancel)
    }

    /// As tall as its rows, up to about nine of them; then it scrolls.
    private var leftoverList: some View {
        ScrollView {
            VStack(spacing: 0) {
                ForEach(entry.leftovers) { row($0) }
            }
        }
        .frame(height: min(CGFloat(entry.leftovers.count), 9) * 26)
        .background(Theme.cardBackground, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.cardBorder))
    }

    private func row(_ item: ScanItem) -> some View {
        // Everything the row shows, for VoiceOver to read with the checkbox.
        let spokenLabel = ["~/\(item.displayName)", item.lock?.label, sizeText(of: item)].compactMap(\.self).joined(separator: ", ")
        return HStack(spacing: 8) {
            TriStateCheckbox(state: ticked.contains(item.id) ? .on : .off, label: spokenLabel, tint: Theme.uninstallerAccent) {
                if ticked.remove(item.id) == nil { ticked.insert(item.id) }
            }
            .disabled(item.lock != nil)
            HStack(spacing: 8) {
                Text("~/\(item.displayName)")
                    .font(.system(size: 12))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .opacity(item.lock == nil ? 1 : 0.45)
                Spacer(minLength: 8)
                if let lock = item.lock { MethodTag(lock: lock) }
                size(of: item)
            }
            .accessibilityHidden(true)
        }
        .padding(.horizontal, 10)
        .frame(height: 26)
        .help(item.url.path)
    }

    private func sizeText(of item: ScanItem) -> String {
        item.size.bytes.sizeText(approximate: item.size.isApproximate)
    }

    private func size(of item: ScanItem) -> some View {
        Text(sizeText(of: item))
            .font(.system(size: 12, weight: .semibold))
            .monospacedDigit()
            .lineLimit(1)
    }
}

/// An app's own icon, as Finder shows it.
struct AppIcon: View {
    let url: URL
    let size: CGFloat

    var body: some View {
        Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
            .resizable()
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}
