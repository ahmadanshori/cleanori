import CleanoriCore
import SwiftUI

/// The Uninstaller screen: the start page, the scan in progress, then the search field and the list of apps. An app only
/// ever leaves through `UninstallSheet` and `UninstallerModel.remove`.
struct UninstallerView: View {
    @Environment(AppModel.self) private var app
    /// The app the sheet is about, fixed when it opens.
    @State private var confirming: AppEntry?

    private var model: UninstallerModel { app.uninstaller }

    var body: some View {
        content
            .sheet(item: $confirming) { entry in
                UninstallSheet(entry: entry, needingAccess: model.leftoversNeedingFullDiskAccess(of: entry), onCancel: { confirming = nil }, onConfirm: { leftovers in
                    confirming = nil
                    Task {
                        await model.remove(entry, leftovers: leftovers)
                        app.refreshCapacity()
                    }
                })
            }
            .alert(model.problem?.title ?? "", isPresented: problemShown) {
                Button("OK") {}
            } message: {
                Text(model.problem?.message ?? "")
            }
    }

    @ViewBuilder private var content: some View {
        switch model.phase {
        case .idle:
            StartPage(
                module: .uninstaller,
                gradient: Theme.uninstallerPrimaryGradient,
                message: "Lists your apps with what each keeps in your home folder. Removing one moves the app, and the leftovers you choose, to the Trash."
            ) { Task { await model.scan() } }
        case .scanning(let progress):
            ScanningPage(module: .uninstaller, progress: progress) { model.cancelScan() }
        case .results, .removing, .report:
            ResultsPage(model: model) { entry in
                Task {
                    // The sheet shows how things are now, not when the list was made.
                    if let fresh = await model.prepareRemoval(of: entry) { confirming = fresh }
                }
            }
        }
    }

    private var problemShown: Binding<Bool> {
        Binding(get: { model.problem != nil }, set: { if !$0 { model.problem = nil } })
    }
}

// MARK: - Results

private struct ResultsPage: View {
    @Bindable var model: UninstallerModel
    let remove: (AppEntry) -> Void

    private var title: String {
        let entries = model.entries ?? []
        return "\(entries.count == 1 ? "1 app" : "\(entries.count) apps") · \(entries.uniqueTotalBytes.fileSizeText)"
    }

    private var subtitle: String {
        if case .removing(let name) = model.phase { return "Moving \(name) to the Trash…" }
        return "\((model.entries ?? []).uniqueLeftoverBytes.fileSizeText) of it in your home folder"
    }

    var body: some View {
        VStack(spacing: 10) {
            ModuleBanner(module: .uninstaller, title: title, subtitle: subtitle) {
                Button("Rescan") { Task { await model.scan() } }
                    .buttonStyle(BannerButtonStyle())
                    .disabled(model.isRemoving)
            }

            searchField

            if case .report(let report) = model.phase {
                CleanReportBanner(report: report, context: model.reportContext, headline: model.reportHeadline) {
                    model.dismissReport()
                }
            }

            list
                .disabled(model.isRemoving)
                .opacity(model.isRemoving ? 0.6 : 1)
        }
        // The window has no title bar, so the screen already starts 38 pt down, below the traffic lights.
        .padding(EdgeInsets(top: 0, leading: 16, bottom: 16, trailing: 16))
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField("Search apps", text: $model.search)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .accessibilityLabel("Search apps")
            if !model.search.isEmpty {
                Button { model.search = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 26)
        .background(Theme.cardBackground, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Theme.cardBorder))
    }

    private var list: some View {
        ScrollView {
            let visible = model.visibleEntries
            LazyVStack(spacing: 0) {
                ForEach(visible) { entry in
                    AppRow(entry: entry, reveal: { model.reveal([entry.app.url]) }, remove: { remove(entry) })
                        .overlay(alignment: .top) {
                            if entry.id != visible.first?.id { Rectangle().fill(Theme.rowDivider).frame(height: 1) }
                        }
                }
                if visible.isEmpty {
                    Text(model.search.isEmpty ? "No apps found" : "No app matches “\(model.search)”")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 40)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.cardBackground, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Theme.cardBorder))
    }
}

/// Icon, name, "v4.73.0 · com.docker.docker · 1 leftover", what the leftovers take, the total, Reveal and Remove. An app
/// that cannot be removed says why in place of Remove.
private struct AppRow: View {
    let entry: AppEntry
    let reveal: () -> Void
    let remove: () -> Void

    private var detail: String {
        var parts: [String] = []
        if let version = entry.app.version, !version.isEmpty { parts.append("v\(version)") }
        parts.append(entry.app.bundleID)
        let count = entry.leftovers.count
        if count > 0 { parts.append(count == 1 ? "1 leftover" : "\(count) leftovers") }
        return parts.joined(separator: " · ")
    }

    private var isApproximate: Bool { ([entry.item] + entry.leftovers).contains { $0.size.isApproximate } }

    var body: some View {
        HStack(spacing: 10) {
            AppIcon(url: entry.app.url, size: 30)
            VStack(alignment: .leading, spacing: 1) {
                Text(entry.app.displayName)
                    .font(.system(size: 12.5, weight: .semibold))
                    .lineLimit(1)
                Text(detail)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if entry.leftoverBytes > 0 {
                Text("+\(entry.leftoverBytes.fileSizeText)")
                    .font(.system(size: 10.5, weight: .medium))
                    .monospacedDigit()
                    .lineLimit(1)
                    .foregroundStyle(Color(light: Color(hex: 0x8A5A00), dark: Color(hex: 0xFFCC66)))
                    .padding(.horizontal, 6)
                    .frame(height: 18)
                    .background(Color(hex: 0xFEBC2E, opacity: 0.14), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                    .accessibilityLabel("\(entry.leftoverBytes.fileSizeText) in leftovers")
            }
            Text(entry.totalBytes.sizeText(approximate: isApproximate))
                .font(.system(size: 12.5, weight: .semibold))
                .monospacedDigit()
                .lineLimit(1)
                .frame(width: 74, alignment: .trailing)
            Button("Reveal", action: reveal)
                .buttonStyle(OutlineButtonStyle())
                .accessibilityLabel("Reveal \(entry.app.displayName) in Finder")
            Group {
                if let lock = entry.item.lock {
                    MethodTag(shortLock: lock)
                } else {
                    Button("Remove…", action: remove)
                        .buttonStyle(OutlineButtonStyle())
                        .accessibilityLabel("Remove \(entry.app.displayName)")
                }
            }
            .frame(width: 128, alignment: .trailing)
        }
        .padding(.horizontal, 12)
        .frame(height: 48)
        .help([entry.app.url.path, entry.item.lock?.label].compactMap(\.self).joined(separator: "\n"))
    }
}
