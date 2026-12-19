import SwiftUI
import AppKit
import KeepwiseCore

struct CleanupPreview: View {
    let split: LibraryActions.Partition
    /// Returns `(chosenPaths, includeProtected)` or `(nil, false)` on Cancel.
    let finish: ([String]?, Bool) -> Void
    @State private var includeProtected = false
    @State private var excluded: Set<String> = []

    private var selectedMovable: [String] { split.movable.filter { !excluded.contains($0) } }
    private var selectedProtected: [String] { includeProtected ? split.protected.filter { !excluded.contains($0) } : [] }
    private var selectedTargets: [String] { selectedMovable + selectedProtected }

    var body: some View {
        let totalCount = selectedTargets.count
        let approxBytes = selectedTargets.reduce(Int64(0)) { $0 + (split.sizes[$1] ?? 0) }

        VStack(alignment: .leading, spacing: 12) {
            Text("Review before moving to Cleanup").font(Theme.caption(23, weight: .bold))
            Text("\(totalCount.formatted()) \(totalCount == 1 ? "item" : "items") · \(approxBytes.bytesText) estimated")
                .font(.system(size: Theme.sz(14), weight: .semibold)).monospacedDigit()
            Text("Choose a separate Cleanup folder. Nothing goes to Trash. Keep the undo log with the files so you can use Put Back in Activity & Recovery. Moving files on the same drive won’t free space.")
                .font(.system(size: Theme.sz(12))).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            List {
                Section("Will move to Cleanup · \(selectedMovable.count) of \(split.movable.count)") {
                    ForEach(split.movable, id: \.self) { path in checkRow(path) }
                }
                if !split.protected.isEmpty {
                    Section(includeProtected ? "Protected items included · \(selectedProtected.count)" : "Protected (staying safe) · \(split.protected.count)") {
                        ForEach(split.protected, id: \.self) { path in
                            if includeProtected { checkRow(path) } else { staticRow(path) }
                        }
                    }
                }
                if !split.skipped.isEmpty {
                    Section("Staying in place · \(split.skipped.count)") {
                        ForEach(split.skipped, id: \.path) { item in
                            VStack(alignment: .leading, spacing: 2) {
                                staticRow(item.path)
                                Text(item.reason).font(.system(size: Theme.sz(11))).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            if !split.protected.isEmpty {
                Toggle("Also move \(split.protected.count) protected items", isOn: $includeProtected)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    selectAllButton
                    Spacer(minLength: 8)
                    actionButtons(totalCount: totalCount)
                }
                FlowLayout(spacing: 10) {
                    selectAllButton
                    actionButtons(totalCount: totalCount)
                }
            }
        }
        .padding(20)
        .frame(minWidth: 620, idealWidth: 680, minHeight: 500, idealHeight: 560)
    }

    @ViewBuilder private var selectAllButton: some View {
        if !excluded.isEmpty {
            Button("Select All") { excluded.removeAll() }
        }
    }

    @ViewBuilder private func actionButtons(totalCount: Int) -> some View {
        Button("Cancel") { finish(nil, false) }.keyboardShortcut(.cancelAction)
        Button("Choose Cleanup Folder…") { finish(selectedTargets, includeProtected) }
            .buttonStyle(.borderedProminent).disabled(totalCount == 0)
    }

    private func checkRow(_ path: String) -> some View {
        let on = !excluded.contains(path)
        return HStack(spacing: 10) {
            Toggle("", isOn: Binding(get: { on }, set: { checked in
                if checked { excluded.remove(path) } else { excluded.insert(path) }
            }))
            .labelsHidden()
            .accessibilityLabel("Include \((path as NSString).lastPathComponent)")
            CleanupRowThumb(path: path)
            VStack(alignment: .leading, spacing: 1) {
                Text((path as NSString).lastPathComponent).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                Text(((path as NSString).deletingLastPathComponent as NSString).abbreviatingWithTildeInPath)
                    .font(.system(size: Theme.sz(11))).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            .help(path)
            Spacer(minLength: 4)
            Text((split.sizes[path] ?? 0).bytesText).monospacedDigit().foregroundStyle(.secondary)
        }
    }

    private func staticRow(_ path: String) -> some View {
        HStack(spacing: 10) {
            CleanupRowThumb(path: path)
            Text(path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                .lineLimit(1).truncationMode(.middle).help(path).textSelection(.enabled)
        }
    }
}

/// Before-and-after results shown after moving files to a Cleanup folder.
struct CleanupSummary: Identifiable, Sendable {
    let id = UUID()
    let destination: URL
    let log: URL?
    let beforeCount: Int
    let beforeBytes: Int64
    let movedCount: Int
    let movedBytes: Int64
    let skippedCount: Int
    let failures: [String]
    let sameDrive: Bool
    let stopped: Bool

    var afterCount: Int { max(0, beforeCount - movedCount) }
    var afterBytes: Int64 { max(0, beforeBytes - movedBytes) }
    var hasIssues: Bool { skippedCount > 0 || !failures.isEmpty || stopped }
}

struct CleanupSummarySheet: View {
    @Environment(LibraryStore.self) private var store
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismiss) private var dismiss
    let summary: CleanupSummary
    let onUndo: (URL) -> Void

    private var heading: String {
        if summary.stopped { return "Cleanup stopped" }
        if summary.movedCount == 0 { return "Nothing moved to Cleanup" }
        if summary.hasIssues { return "Moved to Cleanup with notes" }
        return "Moved to Cleanup"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: summary.hasIssues ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .font(.system(size: Theme.sz(26)))
                    .foregroundStyle(summary.hasIssues ? Theme.marigold : Theme.leaf)
                VStack(alignment: .leading, spacing: 4) {
                    Text(heading).font(Theme.caption(22, weight: .bold))
                    Text("Your moved files are safe in the Cleanup folder. Nothing was deleted.")
                        .font(.system(size: Theme.sz(13)))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    // Before vs. After metrics
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .top, spacing: 12) {
                            metricCard(title: "Before", primary: summary.beforeCount.fileCountText, secondary: summary.beforeBytes.bytesText, tint: .secondary)
                            metricCard(title: "Moved to Cleanup", primary: summary.movedCount.fileCountText, secondary: summary.movedBytes.bytesText, tint: Theme.leaf)
                            metricCard(title: "Remaining in Library", primary: summary.afterCount.fileCountText, secondary: summary.afterBytes.bytesText, tint: Theme.indigo)
                        }
                        VStack(alignment: .leading, spacing: 10) {
                            metricCard(title: "Before", primary: summary.beforeCount.fileCountText, secondary: summary.beforeBytes.bytesText, tint: .secondary)
                            metricCard(title: "Moved to Cleanup", primary: summary.movedCount.fileCountText, secondary: summary.movedBytes.bytesText, tint: Theme.leaf)
                            metricCard(title: "Remaining in Library", primary: summary.afterCount.fileCountText, secondary: summary.afterBytes.bytesText, tint: Theme.indigo)
                        }
                    }

                    if summary.sameDrive && summary.movedCount > 0 {
                        Label("These files moved on the same drive, so disk space stays used until you later move them to Trash and empty Trash.", systemImage: "internaldrive")
                            .font(.system(size: Theme.sz(12)))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    // Destination folder row
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Cleanup folder").font(.system(size: Theme.sz(12), weight: .semibold)).foregroundStyle(.secondary)
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 10) {
                                destinationLabel
                                Spacer(minLength: 8)
                                showInFinderButton
                            }
                            VStack(alignment: .leading, spacing: 8) {
                                destinationLabel
                                showInFinderButton
                            }
                        }
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.hairline))

                    // Skipped / failed items
                    if summary.skippedCount > 0 || !summary.failures.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 6) {
                                Image(systemName: "exclamationmark.triangle").foregroundStyle(Theme.marigold)
                                Text(issueSummaryTitle)
                                    .font(.system(size: Theme.sz(13), weight: .semibold))
                            }
                            if summary.skippedCount > 0 {
                                Text("\(summary.skippedCount.fileCountText) stayed safely in place because they were missing, protected, marked Keep, or changed since preview.")
                                    .font(.system(size: Theme.sz(12)))
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            if !summary.failures.isEmpty {
                                VStack(alignment: .leading, spacing: 4) {
                                    ForEach(Array(summary.failures.prefix(15).enumerated()), id: \.offset) { _, reason in
                                        Text("• \(reason)")
                                            .font(.system(size: Theme.sz(12)))
                                            .foregroundStyle(Theme.brick)
                                            .fixedSize(horizontal: false, vertical: true)
                                            .textSelection(.enabled)
                                    }
                                    if summary.failures.count > 15 {
                                        Text("+ \((summary.failures.count - 15).formatted()) more — see Activity & Recovery for the full log.")
                                            .font(.system(size: Theme.sz(11.5)))
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Theme.marigold.opacity(0.09), in: RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.marigold.opacity(0.28)))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            Divider()

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    undoButton
                    activityButton
                    Spacer(minLength: 8)
                    doneButton
                }
                FlowLayout(spacing: 10) {
                    undoButton
                    activityButton
                    doneButton
                }
            }
        }
        .padding(22)
        .frame(minWidth: 520, idealWidth: 620, minHeight: 380, idealHeight: 500)
        .onAppear {
            VoiceOver.announce("\(heading). Moved \(summary.movedCount.fileCountText), \(summary.movedBytes.bytesText). Your moved files are safe in the Cleanup folder. Nothing was deleted.")
        }
    }

    private var issueSummaryTitle: String {
        var parts: [String] = []
        if summary.skippedCount > 0 { parts.append("\(summary.skippedCount.formatted()) skipped") }
        if !summary.failures.isEmpty { parts.append("\(summary.failures.count.formatted()) couldn’t be moved") }
        return parts.joined(separator: " · ")
    }

    private var destinationLabel: some View {
        HStack(spacing: 8) {
            Image(systemName: "folder.fill").foregroundStyle(Theme.indigo)
            Text((summary.destination.path as NSString).abbreviatingWithTildeInPath)
                .font(.system(size: Theme.sz(12.5)))
                .lineLimit(2)
                .truncationMode(.middle)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
        .help(summary.destination.path)
    }

    private var showInFinderButton: some View {
        Button("Show in Finder") {
            NSWorkspace.shared.activateFileViewerSelecting([summary.destination])
        }
    }

    @ViewBuilder private var undoButton: some View {
        if summary.movedCount > 0, let log = summary.log {
            Button {
                dismiss()
                onUndo(log)
            } label: {
                Label("Undo Move", systemImage: "arrow.uturn.backward")
            }
            .help("Put these moved files back in their original folders")
        }
    }

    private var activityButton: some View {
        Button("Open Activity & Recovery") {
            store.activityTab = "recovery"
            dismiss()
            openWindow(id: "activity")
        }
    }

    private var doneButton: some View {
        Button("Done") { dismiss() }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.cancelAction)
    }

    private func metricCard(title: String, primary: String, secondary: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: Theme.sz(11), weight: .semibold))
                .foregroundStyle(.secondary)
            Text(primary)
                .font(Theme.caption(18, weight: .bold))
                .foregroundStyle(tint == .secondary ? Color.primary : tint)
                .monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)
            Text(secondary)
                .font(.system(size: Theme.sz(12)))
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.hairline))
        .accessibilityElement(children: .combine)
    }
}

private struct CleanupRowThumb: View {
    let path: String
    @State private var image: NSImage?
    var body: some View {
        ZStack {
            Color.primary.opacity(0.06)
            if let image { Image(nsImage: image).resizable().scaledToFill() }
            else { Image(systemName: MediaKind.of(URL(fileURLWithPath: path)).symbol).font(.system(size: Theme.sz(13))).foregroundStyle(.secondary) }
        }
        .frame(width: 30, height: 30)
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .task(id: path) {
            let url = URL(fileURLWithPath: path)
            let kind = MediaKind.of(url)
            image = await ThumbnailStore.shared.thumbnail(path: path, sha: "", kind: kind, size: 120)
        }
    }
}
