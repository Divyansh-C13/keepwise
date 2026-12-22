import SwiftUI
import AppKit
import KeepwiseCore

/// What would move, where to, and one button: nothing else to know before a cleanup.
struct CleanupPreview: View {
    let split: LibraryActions.Partition
    /// The files, whether protected ones are among them, and the folder; or nil on Cancel.
    let finish: ((paths: [String], includeProtected: Bool, to: URL)?) -> Void
    @State private var includeProtected = false
    @State private var excluded: Set<String> = []
    @State private var destination: URL
    @State private var refusal: String?

    init(split: LibraryActions.Partition, finish: @escaping ((paths: [String], includeProtected: Bool, to: URL)?) -> Void) {
        self.split = split; self.finish = finish
        _destination = State(initialValue: LibraryActions.suggestedCleanupFolder(for: split.movable + split.protected, used: MoveService.destinations))
    }

    private var selectedMovable: [String] { split.movable.filter { !excluded.contains($0) } }
    private var selectedProtected: [String] { includeProtected ? split.protected.filter { !excluded.contains($0) } : [] }
    private var selectedTargets: [String] { selectedMovable + selectedProtected }

    var body: some View {
        let totalCount = selectedTargets.count
        let bytes = selectedTargets.reduce(Int64(0)) { $0 + (split.sizes[$1] ?? 0) }

        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Text(totalCount == 0 ? "Nothing chosen to move" : "Move \(totalCount.fileCountText) to Cleanup?").font(Theme.caption(23, weight: .bold))
                    .contentTransition(.numericText())
                Text(totalCount == 1 ? "\(bytes.bytesText). Nothing is deleted: it goes to the folder below, and Put Back returns it to where it was."
                     : "\(bytes.bytesText). Nothing is deleted: they go to the folder below, and Put Back returns them to where they were.")
                    .font(.system(size: Theme.sz(13))).foregroundStyle(.secondary).monospacedDigit()
                    .fixedSize(horizontal: false, vertical: true)
            }
            List {
                if split.protected.isEmpty && split.skipped.isEmpty {
                    ForEach(split.movable, id: \.self) { path in checkRow(path) }
                } else {
                    Section("Moving (\(selectedMovable.count.formatted()))") {
                        ForEach(split.movable, id: \.self) { path in checkRow(path) }
                    }
                }
                if !split.protected.isEmpty {
                    Section(includeProtected ? "Protected, moving too (\(selectedProtected.count.formatted()))" : "Protected, staying (\(split.protected.count.formatted()))") {
                        ForEach(split.protected, id: \.self) { path in
                            if includeProtected { checkRow(path) } else { staticRow(path) }
                        }
                    }
                }
                if !split.skipped.isEmpty {
                    Section("Staying where they are (\(split.skipped.count.formatted()))") {
                        ForEach(split.skipped, id: \.path) { item in
                            staticRow(item.path, item.reason)
                        }
                    }
                }
            }
            .listStyle(.inset)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.hairline))
            if !split.protected.isEmpty {
                Toggle(split.protected.count == 1 ? "Also move the protected file" : "Also move the \(split.protected.count.formatted()) protected files", isOn: $includeProtected)
            }
            place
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
        .frame(minWidth: 620, idealWidth: 700, minHeight: 500, idealHeight: 580)
    }

    private var place: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Image(systemName: "folder.fill").font(.system(size: Theme.sz(20))).foregroundStyle(Theme.indigo).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(destination.lastPathComponent).font(.system(size: Theme.sz(13), weight: .semibold))
                    Text(whereItIs).font(.system(size: Theme.sz(11.5))).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                .accessibilityElement(children: .combine)
                Spacer(minLength: 8)
                Button("Change…", action: choosePlace).scaledButton()
            }
            .help(destination.path)
            if let refusal { Label(refusal, systemImage: "exclamationmark.triangle").font(.system(size: Theme.sz(12))).foregroundStyle(Theme.marigold) }
        }
        .padding(12)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
    }

    private var whereItIs: String {
        let parent = destination.deletingLastPathComponent().path
        let new = FileManager.default.fileExists(atPath: destination.path) ? "" : "New folder "
        if parent == NSHomeDirectory() { return new.isEmpty ? "In your home folder" : new + "in your home folder" }
        if (parent as NSString).deletingLastPathComponent == "/Volumes" {
            let name = (parent as NSString).lastPathComponent
            return new.isEmpty ? "On “\(name)”" : new + "on “\(name)”"
        }
        return new + (new.isEmpty ? "In " : "in ") + (parent as NSString).abbreviatingWithTildeInPath
    }

    private func choosePlace() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = true
        p.message = "Choose the folder to move files to. A separate, empty folder is best."
        p.prompt = "Choose"
        p.directoryURL = destination.deletingLastPathComponent()
        guard p.runModal() == .OK, let url = p.url else { return }
        refusal = LibraryActions.destinationRejectionReason(url)
        if refusal == nil { destination = url }
    }

    @ViewBuilder private var selectAllButton: some View {
        if !excluded.isEmpty {
            Button("Select All") { excluded.removeAll() }
        }
    }

    @ViewBuilder private func actionButtons(totalCount: Int) -> some View {
        Button("Cancel") { finish(nil) }.keyboardShortcut(.cancelAction)
        Button(totalCount == 0 ? "Move" : "Move \(totalCount.fileCountText.replacingOccurrences(of: "file", with: "File"))") {
            finish((selectedTargets, includeProtected, destination))
        }
        .keyboardShortcut(.defaultAction).mainButton().disabled(totalCount == 0)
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

    /// The file, and why it stays (else where it is).
    private func staticRow(_ path: String, _ reason: String? = nil) -> some View {
        HStack(spacing: 10) {
            CleanupRowThumb(path: path)
            VStack(alignment: .leading, spacing: 1) {
                Text((path as NSString).lastPathComponent).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                Text(reason ?? ((path as NSString).deletingLastPathComponent as NSString).abbreviatingWithTildeInPath)
                    .font(.system(size: Theme.sz(11))).foregroundStyle(.secondary).lineLimit(reason == nil ? 1 : 3).truncationMode(.middle)
                    .fixedSize(horizontal: false, vertical: reason != nil)
            }
            .help(path)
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
                        Label("\(summary.movedCount == 1 ? "It still takes" : "They still take") up space. When you're sure, use Trash… in Activity & Recovery and then empty the Trash in Finder.", systemImage: "internaldrive")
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
                Label("Put Back", systemImage: "arrow.uturn.backward")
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
            .mainButton()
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
