import SwiftUI
import KeepwiseCore

/// Current job, cleanup batches you can put back, recent changes and the run log.
struct ActivityView: View {
    @Environment(BackgroundWork.self) private var work
    @Environment(LibraryStore.self) private var store
    @Environment(JobRunner.self) private var jobs
    @Environment(\.openWindow) private var openWindow
    @State private var batches: [MoveBatch] = []
    @State private var showAllBatches = false
    @State private var trashingBatch: MoveBatch?
    @State private var expandedBatches = Set<String>()

    var body: some View {
        @Bindable var store = store
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                if jobs.running || !jobs.title.isEmpty || work.running.isEmpty { job }
                if !work.running.isEmpty || !work.finished.isEmpty { BackgroundWorkSection() }
                sectionPicker
                if store.activityTab == "recent" {
                    RecentChanges()
                } else {
                    moves
                    if !store.config.localOnly { usageLink }
                    if !jobs.log.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Details of this session").font(Theme.caption(16))
                            Text(jobs.log.joined(separator: "\n"))
                                .font(.system(size: Theme.sz(11), design: .monospaced)).foregroundStyle(.secondary)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(12)
                                .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
                        }
                    }
                }
            }
            .padding(24)
        }
        .background(Theme.panel)
        .tint(Theme.indigo)
        .task(id: store.facetsVersion) {
            if !jobs.running { await refreshBatches() }
        }
        .task(id: jobs.running) {
            if !jobs.running { await refreshBatches() }
        }
        .confirmationDialog("Move \(trashingBatch?.trashCount.fileCountText ?? "") to the Trash?",
                            isPresented: Binding(get: { trashingBatch != nil }, set: { if !$0 { trashingBatch = nil } }),
                            presenting: trashingBatch) { b in
            Button("Move to Trash", role: .destructive) { recycleBatch(b) }
            Button("Cancel", role: .cancel) { trashingBatch = nil }
        } message: { b in
            Text("Keepwise will verify \(b.trashCount.fileCountText) and \(b.sidecarCount) companion files in \(b.destination.lastPathComponent) before moving them to Trash. Afterward, use Finder’s Trash to recover them. Space is freed when you empty Trash.")
        }
    }

    @ViewBuilder private var sectionPicker: some View {
        @Bindable var store = store
        if Theme.scale >= 1.5 {
            FlowLayout(spacing: 8) {
                tabButton("Recovery", id: "recovery")
                tabButton("Recently Changed", id: "recent")
            }
        } else {
            Picker("Section", selection: $store.activityTab) {
                Text("Recovery").tag("recovery")
                Text("Recently Changed").tag("recent")
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
        }
    }

    @ViewBuilder private func tabButton(_ label: String, id: String) -> some View {
        let selected = (id == "recent") ? (store.activityTab == "recent") : (store.activityTab != "recent")
        if selected {
            Button(label) { store.activityTab = id }
                .buttonStyle(.borderedProminent)
                .tint(Theme.indigo)
                .accessibilityAddTraits(.isSelected)
        } else {
            Button(label) { store.activityTab = id }
                .buttonStyle(.bordered)
        }
    }

    private var job: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 14) {
                jobStatusContent
                Spacer()
                if jobs.running {
                    Button(jobs.cancelling ? "Stopping…" : "Stop") { jobs.cancel() }.disabled(jobs.cancelling)
                }
            }
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 14) { jobStatusContent }
                if jobs.running {
                    Button(jobs.cancelling ? "Stopping…" : "Stop") { jobs.cancel() }.disabled(jobs.cancelling)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(14)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
    }

    @ViewBuilder private var jobStatusContent: some View {
        if jobs.running {
            if jobs.indeterminate {
                ProgressView().controlSize(.small)
            } else {
                ProgressView(value: jobs.fraction).progressViewStyle(.circular).controlSize(.small)
            }
            VStack(alignment: .leading, spacing: 3) {
                FlowLayout(spacing: 8) {
                    Text(jobs.cancelling ? "Stopping…" : jobs.title).font(.system(size: Theme.sz(13.5), weight: .semibold))
                    if let eta = jobs.etaText {
                        Text(eta).font(.system(size: Theme.sz(11.5))).foregroundStyle(.secondary)
                    }
                }
                let counts = jobs.indeterminate ? "" : "\(jobs.done.formatted()) of \(jobs.total.formatted())"
                let toks = jobs.tokens > 0 ? "\(counts.isEmpty ? "" : ", ")\(jobs.tokens.formatted()) tokens" : ""
                let summary = [counts + toks, jobs.detail].filter { !$0.isEmpty }.joined(separator: " · ")
                if !summary.isEmpty {
                    Text(summary)
                        .font(.system(size: Theme.sz(12))).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle)
                }
            }
        } else {
            Group {
                switch jobs.outcome {
                case .complete: Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.leaf).accessibilityLabel("Complete")
                case .stopped: Image(systemName: "stop.circle").foregroundStyle(.secondary).accessibilityLabel("Stopped")
                case .attention: Image(systemName: "exclamationmark.triangle").foregroundStyle(Theme.marigold).accessibilityLabel("Needs attention")
                case .failed: Image(systemName: "exclamationmark.circle").foregroundStyle(Theme.brick).accessibilityLabel("Failed")
                }
            }.font(.system(size: Theme.sz(18)))
            VStack(alignment: .leading, spacing: 3) {
                Text("Nothing running").font(.system(size: Theme.sz(13.5), weight: .semibold))
                Text(jobs.title.isEmpty ? "Folders being read and AI checks show up here." : "Last: \(jobs.title)")
                    .font(.system(size: Theme.sz(12))).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var usageLink: some View {
        Button { openWindow(id: "usage") } label: {
            HStack(spacing: 12) {
                Image(systemName: "chart.bar.xaxis").font(.system(size: Theme.sz(18))).foregroundStyle(Theme.indigo)
                VStack(alignment: .leading, spacing: 2) {
                    Text("AI Usage").font(.system(size: Theme.sz(13.5), weight: .semibold))
                    Text("Files checked, cost and limits for Claude and Gemini").font(.system(size: Theme.sz(12))).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(.tertiary)
            }
            .padding(14)
            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: moves you can put back

    private func refreshBatches() async {
        let updated = await store.side.moveBatches(destinations: MoveService.destinations)
        guard !Task.isCancelled, !jobs.running else { return }
        batches = updated
    }

    @ViewBuilder private var moves: some View {
        if batches.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text("Recovery").font(Theme.caption(20, weight: .bold))
                Text("Nothing has been moved yet. When you move files to a Cleanup folder, each batch is listed here and one click puts it back.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                chooseReceipt.padding(.top, 6)
                    .help("For files moved with another copy of Keepwise, or on a drive that was away")
            }
        } else {
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    ViewThatFits(in: .horizontal) {
                        HStack {
                            Text("Recovery").font(Theme.caption(20, weight: .bold))
                            Spacer()
                            chooseReceipt
                        }
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Recovery").font(Theme.caption(20, weight: .bold))
                            chooseReceipt
                        }
                    }
                    Text("Put Back checks the files before returning them to their original folders. Reconnect a drive to see its batches.")
                        .font(.system(size: Theme.sz(12))).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                VStack(spacing: 0) {
                    ForEach(showAllBatches ? batches : Array(batches.prefix(6))) { b in batchRow(b) }
                }
                .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 10))
                if batches.count > 6 {
                    Button(showAllBatches ? "Show fewer" : "Show all \(batches.count)") { showAllBatches.toggle() }.buttonStyle(.link)
                }
            }
        }
    }

    private var chooseReceipt: some View {
        Button("Find Cleanup Folder…") {
            let picker = NSOpenPanel()
            picker.canChooseFiles = false
            picker.canChooseDirectories = true
            picker.message = "Choose a Cleanup folder Keepwise moved files to. Its batches are only listed; nothing moves."
            guard picker.runModal() == .OK, let folder = picker.url else { return }
            MoveService.remember(folder)
            Task {
                await refreshBatches()
                if !batches.contains(where: { Keepwise.canonicalPath($0.destination.path) == Keepwise.canonicalPath(folder.path) }) {
                    let alert = NSAlert()
                    alert.messageText = "No Keepwise batches in that folder"
                    alert.informativeText = "Choose the folder you moved files to. It has a file in it whose name starts with “keepwise-moves”."
                    alert.runModal()
                }
            }
        }
        .disabled(jobs.running)
    }

    private func batchRow(_ b: MoveBatch) -> some View {
        let info = HStack(alignment: .top, spacing: 12) {
            Image(systemName: b.stillMoved > 0 ? "arrow.up.forward.square.fill" : "arrow.uturn.backward.square")
                .font(.system(size: Theme.sz(18))).foregroundStyle(b.stillMoved > 0 ? Theme.slate : Color.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text("\(b.count.fileCountText) to \(b.destination.lastPathComponent)")
                    .font(.system(size: Theme.sz(13), weight: .semibold))
                    .fixedSize(horizontal: false, vertical: true)
                if !b.manifest.issues.isEmpty {
                    DisclosureGroup(b.unavailable == 1 ? "Review 1 issue" : "Review \(b.unavailable) issues", isExpanded: Binding(
                        get: { expandedBatches.contains(b.id) },
                        set: { if $0 { expandedBatches.insert(b.id) } else { expandedBatches.remove(b.id) } }
                    )) {
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 6) {
                                ForEach(b.manifest.issues, id: \.path) { issue in
                                    Text("\((issue.path as NSString).lastPathComponent) · \(issue.reason)")
                                        .textSelection(.enabled).help(issue.path)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                        .frame(maxHeight: 140)
                    }
                    .font(.system(size: Theme.sz(12)))
                } else if b.trashCount < b.stillMoved {
                    Text("Some files can only be put back.").foregroundStyle(.secondary)
                }
                Text(b.date.formatted(date: .abbreviated, time: .shortened) + " · " + b.summary)
                    .font(.system(size: Theme.sz(11.5))).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                info
                Spacer(minLength: 10)
                batchActions(b)
            }
            VStack(alignment: .leading, spacing: 10) {
                info
                FlowLayout(spacing: 10) { batchActions(b) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.hairline).frame(height: 1) }
    }

    @ViewBuilder private func batchActions(_ b: MoveBatch) -> some View {
        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([b.log]) }.buttonStyle(.link)
        if b.trashCount > 0 {
            Button("Trash…") { trashingBatch = b }
                .disabled(jobs.running)
                .help("Verify these files and move them to Finder’s Trash")
        }
        Button("Put Back") { putBack(b.log, store: store, jobs: jobs) }
            .disabled(b.stillMoved == 0 || jobs.running)
            .help("Move these files back to where they were and point the library at them again")
    }

    private func recycleBatch(_ b: MoveBatch) {
        let logURL = b.log
        let expectedTrashable = b.manifest.trashable
        let destName = b.destination.lastPathComponent
        jobs.runWithOutcome(title: "Moving Cleanup files to Trash", store: store) { progress in
            progress(0, 0, "Verifying files and companion metadata")
            let batch = try LibraryActions.manifest(log: logURL, db: Database())
            try Task.checkCancellation()
            guard !batch.trashable.isEmpty, batch.trashable == expectedTrashable else {
                throw NSError(domain: "Keepwise.Recovery", code: 1, userInfo: [NSLocalizedDescriptionKey:
                    "An item or its original changed. Nothing was sent to Trash. Review the files in Finder."])
            }
            let urls = batch.trashable.flatMap { item in
                [item.to, item.sidecarTo].compactMap { $0 }.map { URL(fileURLWithPath: $0) }
            }
            progress(0, urls.count, destName)
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                NSWorkspace.shared.recycle(urls) { _, err in
                    if let err { cont.resume(throwing: err) } else { cont.resume() }
                }
            }
            do {
                try LibraryActions.MoveLog.noteTrashed(batch.trashable, in: logURL)
            } catch {
                let warn = "Couldn’t update the move log (\(logURL.lastPathComponent)): \(error.localizedDescription)"
                return ("Files moved to Finder’s Trash, but the move log couldn’t be updated.", .attention, [warn])
            }
            return ("Moved \(urls.count.fileCountText) to your Mac's Trash.", .complete, [])
        }
    }
}
