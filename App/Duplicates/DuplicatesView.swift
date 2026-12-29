import CleanoriCore
import SwiftUI

/// The Duplicates screen: the start page, the scan in progress, then each file that exists more than once with its copies.
/// Copies only ever leave through the confirmation sheet and `DuplicatesModel.remove`, with what the sheet showed.
struct DuplicatesView: View {
    @Environment(AppModel.self) private var app
    /// What the sheet is about, fixed when it opens.
    @State private var confirming: DuplicatesModel.Request?

    private var model: DuplicatesModel { app.duplicates }

    var body: some View {
        content
            .sheet(item: $confirming) { request in
                ConfirmCleanSheet(
                    title: "Move \(request.count.copiesText) to Trash?",
                    lines: [
                        ConfirmCleanSheet.Line(
                            symbol: "trash", text: "Freed when you empty the Trash", size: request.freedBytes.fileSizeText
                        ),
                    ],
                    confirmTitle: "Move to Trash",
                    confirmGradient: Theme.duplicatesPrimaryGradient,
                    onCancel: { confirming = nil },
                    onConfirm: {
                        confirming = nil
                        Task { await model.remove(request) }
                    }
                )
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
                module: .duplicates,
                gradient: Theme.duplicatesPrimaryGradient,
                message: "Finds files of 1 MB or more with exactly the same content, outside Library, hidden folders and project folders. Nothing is selected until you choose it, and one copy always stays."
            ) { Task { await model.scan() } }
        case .scanning(let progress):
            ScanningPage(module: .duplicates, progress: progress) { model.cancelScan() }
        case .results, .cleaning, .report:
            ResultsPage(model: model) { confirming = model.request }
        }
    }

    private var problemShown: Binding<Bool> {
        Binding(get: { model.problem != nil }, set: { if !$0 { model.problem = nil } })
    }
}

// MARK: - Results

private struct ResultsPage: View {
    let model: DuplicatesModel
    let confirm: () -> Void

    private var title: String {
        let count = (model.groups ?? []).count
        if count == 0 { return "No duplicates" }
        return "\(count == 1 ? "1 file" : "\(count) files") with copies · \(model.reclaimableBytes.fileSizeText) can be freed"
    }

    var body: some View {
        VStack(spacing: 10) {
            ModuleBanner(
                module: .duplicates, title: title, subtitle: "Outside Library, hidden folders and project folders"
            ) {
                Button("Rescan") { Task { await model.scan() } }
                    .buttonStyle(BannerButtonStyle())
                    .disabled(model.isCleaning)
            }

            if case .report(let report) = model.phase {
                CleanReportBanner(report: report, context: model.reportContext, headline: model.reportHeadline) {
                    model.dismissReport()
                }
            }

            if case .cleaning(let done, let total) = model.phase {
                CleaningPage(
                    module: .duplicates, sizes: model.cleaningSizes, done: done, total: total,
                    status: "Moving \(done) of \(total) to Trash…",
                    detail: "Each copy is compared once more with the one that stays"
                )
            } else {
                list
            }

            SelectionBar(model: model, confirm: confirm)
        }
        // The window has no title bar, so the screen already starts 38 pt down, below the traffic lights.
        .padding(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
    }

    private var list: some View {
        ScrollView {
            let groups = model.groups ?? []
            LazyVStack(spacing: 0) {
                ForEach(groups) { group in
                    GroupHeader(group: group)
                    ForEach(group.copies) { copy in
                        CopyRow(model: model, group: group, copy: copy)
                    }
                }
                if groups.isEmpty {
                    Text("No two files of 1 MB or more have the same content.")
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

/// "Holiday.mov    3 copies · 2.4 GB can be freed", named after the oldest copy.
private struct GroupHeader: View {
    let group: DuplicateGroup

    private var summary: String {
        let copies = group.copies.count.copiesText
        if group.reclaimableBytes > 0 { return "\(copies) · \(group.reclaimableBytes.fileSizeText) can be freed" }
        return group.copies.allSatisfy { $0.lock != nil } ? "\(copies) · locked" : "\(copies) · nothing to free"
    }

    var body: some View {
        HStack(spacing: 8) {
            Text(group.copies.first?.url.lastPathComponent ?? "")
                .font(.system(size: 12.5, weight: .semibold))
                .truncationMode(.middle)
            Spacer(minLength: 8)
            Text(summary)
                .font(.system(size: 11.5))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .layoutPriority(1)
        }
        .lineLimit(1)
        .padding(.horizontal, 12)
        .frame(height: 30)
        .background(Color(light: Color(hex: 0x000000, opacity: 0.035), dark: Color(hex: 0xFFFFFF, opacity: 0.04)))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// One copy: checkbox, "~/Movies/Holiday.mov", what is special about it, when it was made and what it takes.
private struct CopyRow: View {
    let model: DuplicatesModel
    let group: DuplicateGroup
    let copy: DuplicateCopy

    var body: some View {
        let isTicked = model.selection.ids.contains(copy.id)
        let canToggle = model.selection.canToggle(copy, in: group)
        let sharesSpace = group.sharesSpace(copy)
        HStack(spacing: 8) {
            TriStateCheckbox(state: isTicked ? .on : .off, label: model.displayPath(of: copy), tint: Theme.duplicatesAccent) {
                model.toggle(copy, in: group)
            }
            .disabled(!canToggle)
            .help(canToggle || copy.lock != nil ? "" : "One copy always stays")

            Text(model.displayPath(of: copy))
                .font(.system(size: 12))
                .truncationMode(.middle)
                .opacity(copy.lock == nil ? 1 : 0.45)
            if copy.id == group.copies.first?.id { NoteTag(text: "oldest") }
            if sharesSpace {
                NoteTag(text: "shares space")
                    .help("Another file uses the same space on disk, so removing this one alone frees nothing")
            }
            if let lock = copy.lock { MethodTag(lock: lock) }
            Spacer(minLength: 8)
            Text(LargeFilesModel.lastOpenedText(copy.created))
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .frame(width: 84, alignment: .leading)
                .help("When this copy was created")
            Text((sharesSpace ? 0 : copy.bytes).fileSizeText)
                .font(.system(size: 12, weight: .semibold))
                .monospacedDigit()
                .minimumScaleFactor(0.8)
                .frame(width: 66, alignment: .trailing)
        }
        .lineLimit(1)
        .padding(.leading, 20)
        .padding(.trailing, 12)
        .frame(height: 28)
        .overlay(alignment: .top) { Rectangle().fill(Theme.rowDivider).frame(height: 1) }
        // Only the checkbox ticks a copy: a stray click on the row must never mark a file for the Trash.
        .help(copy.url.path)
        .contextMenu {
            Button("Reveal in Finder") { model.reveal(copy) }
        }
    }
}

/// A quiet pill for something worth knowing about a copy.
private struct NoteTag: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 10.5))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 7)
            .frame(height: 18)
            .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .fixedSize()
    }
}

// MARK: - Bottom bar

/// "Selected 2 copies · frees 2.4 GB", the two buttons that change the ticks, and Move to Trash.
private struct SelectionBar: View {
    let model: DuplicatesModel
    let confirm: () -> Void

    var body: some View {
        let request = model.request
        HStack(spacing: 10) {
            Group {
                if model.isCleaning {
                    EmptyView()
                } else if let request {
                    let size = Text(verbatim: request.freedBytes.fileSizeText)
                        .font(.system(size: 13.5, weight: .bold))
                        .foregroundStyle(.primary)
                    Text("Selected \(request.count.copiesText) · frees \(size)")
                } else {
                    Text("Nothing selected")
                }
            }
            .font(.system(size: 11.5))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            Spacer(minLength: 10)
            if request != nil {
                Button("Clear") { model.clearSelection() }
                    .buttonStyle(OutlineButtonStyle())
            }
            Button("Select all but oldest") { model.selectAllButOldest() }
                .buttonStyle(OutlineButtonStyle())
                .disabled(model.isCleaning || (model.groups ?? []).isEmpty)
            Button("Move to Trash", action: confirm)
                .buttonStyle(PrimaryButtonStyle(gradient: Theme.duplicatesPrimaryGradient))
                .disabled(request == nil)
        }
        .frame(height: 46)
    }
}
