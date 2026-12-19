import SwiftUI
import KeepwiseCore

struct ComparisonRequest: Identifiable, Sendable {
    let id = UUID()
    let paths: [String]
    var group: Int?
}

struct ComparisonView: View {
    @Environment(LibraryStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @AppStorage("simpleControls") private var simple = false
    let request: ComparisonRequest
    @State private var records: [MediaRecord] = []
    @State private var message: String?
    @State private var zoom = PreviewZoom()
    @State private var plan: Plan?
    @State private var saving = false
    @State private var undoStack: [KeepChange] = []

    private struct KeepChange {
        let index: Int
        let path: String
        let filename: String
        let previous: Verdict?
    }

    private struct Plan: Identifiable {
        let id = UUID()
        let winner: MediaRecord
        let changes: [String: Verdict?]
        let flagCount: Int
        let omitted: Int
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    Text("Compare").font(Theme.caption(21, weight: .bold))
                    Spacer(minLength: 8)
                    headerActions
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text("Compare").font(Theme.caption(21, weight: .bold))
                    FlowLayout(spacing: 10) { headerActions }
                }
            }
            if let message { ContentUnavailableView(message, systemImage: "photo.stack") }
            else if records.isEmpty { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
            else {
                let eligible = records.filter { $0.canFlagForCleanup && $0.userVerdict == nil }.count
                let folders = Set(records.map(\.folder)).count
                Text("\(records.count.fileCountText) in \(folders == 1 ? "one folder" : "\(folders) folders"). Zoom and drag one preview to inspect them together.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                GeometryReader { geo in
                    ScrollView([.horizontal, .vertical]) {
                        LazyHStack(alignment: .top, spacing: 14) {
                            ForEach(records.indices, id: \.self) { index in
                                card(index, eligible: eligible, height: max(168, min(340, geo.size.height - Theme.sz(180))))
                                    .frame(width: max(300, (geo.size.width - 14) / 2))
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
            }
        }
        .padding(18)
        .frame(minWidth: Theme.scale > 1 ? idealSize.width : 740, idealWidth: idealSize.width, minHeight: 500, idealHeight: idealSize.height)
        .disabled(saving)
        .interactiveDismissDisabled(saving)
        .shortcutGuide(inReview: true, comparison: true)
        .task {
            do {
                var seen = Set<String>()
                records = try await store.reader.comparisonRecords(request).filter { seen.insert($0.path).inserted }
                if records.count < 2 { message = "No other matches available" }
            } catch { message = error.localizedDescription }
        }
        .alert(item: $plan) { plan in
            let skipped = plan.omitted == 0 ? "" : " \(plan.omitted.fileCountText) will stay unchanged because of earlier choices, protection, privacy or availability."
            return Alert(title: Text("Keep “\(plan.winner.filename)” and flag \(plan.flagCount.fileCountText) for cleanup?"),
                         message: Text("Only labels will change. No files will move.\(skipped) You can undo this as one change."),
                         primaryButton: .default(Text("Apply Labels")) {
                             VoiceOver.announce("Kept \(plan.winner.filename) and marked \(plan.flagCount.fileCountText) for cleanup")
                             store.applyComparison(plan.changes, winner: plan.winner, records: records)
                             dismiss()
                         }, secondaryButton: .cancel())
        }
    }

    /// Standard text: a comfortable fixed size. Bigger text: as large as the window, so the photos and the Keep
    /// buttons still fit.
    private var idealSize: CGSize {
        guard Theme.scale > 1, let f = (NSApp.mainWindow ?? NSApp.keyWindow)?.contentLayoutRect.size else {
            return CGSize(width: 920, height: 610)
        }
        return CGSize(width: max(920, f.width - 24), height: max(610, f.height - 8))
    }

    @ViewBuilder private var headerActions: some View {
        ZoomControls(zoom: $zoom)
        Button { undoLastKeep() } label: { Label("Undo", systemImage: "arrow.uturn.backward") }
            .keyboardShortcut("z", modifiers: .command)
            .disabled(undoStack.isEmpty || saving)
            .help(undoStack.last.map { "Undo keeping \($0.filename) (⌘Z)" } ?? "Undo last Keep choice (⌘Z)")
            .scaledButton()
        Button("Done") { dismiss() }.keyboardShortcut(.cancelAction).scaledButton()
    }

    private func undoLastKeep() {
        guard !saving, let last = undoStack.last else { return }
        saving = true
        Task {
            defer { saving = false }
            await store.restoreVerdicts([last.path: last.previous]).value
            store.reload()
            if let saved = await store.reader.record(path: last.path), records.indices.contains(last.index) {
                records[last.index] = saved
            }
            if !undoStack.isEmpty { undoStack.removeLast() }
            VoiceOver.announce("Undid Keep for \(last.filename)")
        }
    }

    private func card(_ index: Int, eligible: Int, height: CGFloat) -> some View {
        let r = records[index]
        let offline = DriveRecovery.volume(r.path).map(store.offlineDrives.contains) ?? false
        let count = eligible - (r.canFlagForCleanup && r.userVerdict == nil ? 1 : 0)
        return VStack(alignment: .leading, spacing: 8) {
            ComparisonImage(record: r, offline: offline, zoom: $zoom).frame(height: height)
            VStack(alignment: .leading, spacing: 4) {
                Text(r.filename).fontWeight(.semibold).lineLimit(2).truncationMode(.middle).help(r.filename)
                if let verdict = r.effectiveVerdict { VerdictPill(verdict: verdict) }
            }
            Text((r.folder as NSString).abbreviatingWithTildeInPath)
                .font(.system(size: Theme.sz(12))).foregroundStyle(.secondary)
                .lineLimit(2).truncationMode(.middle).help(r.path)
            FlowLayout(spacing: 8) {
                if let d = r.bestDate {
                    Text(d.formatted(date: .abbreviated, time: .omitted))
                    Text(d.formatted(date: .omitted, time: .shortened))
                }
                if let w = r.width, let h = r.height { Text("\(w)×\(h)") }
                Text(r.sizeBytes.bytesText)
                if !simple, let sharp = r.vision.sharpness {
                    Text("Sharpness \(Double(sharp).formatted(.number.precision(.fractionLength(1))))")
                }
            }
            .font(.system(size: Theme.sz(12))).foregroundStyle(.secondary).monospacedDigit()
            VStack(alignment: .leading, spacing: 8) {
                Button(r.userVerdict == .keep ? "Kept" : "Keep") {
                    let previous = r.userVerdict
                    saving = true
                    Task {
                        defer { saving = false }
                        // Quiet: Compare keeps its own Undo, so the window's Edit ▸ Undo stack stays untouched.
                        await store.setVerdict(.keep, for: [r.path], quiet: true)?.value
                        store.reload()
                        guard let saved = await store.reader.record(path: r.path), saved.sha256 == r.sha256,
                              saved.userVerdict == .keep, saved.availableForReview else {
                            message = "Couldn’t confirm this choice. Close comparison and check the file again."
                            return
                        }
                        records[index] = saved
                        undoStack.append(KeepChange(index: index, path: r.path, filename: r.filename, previous: previous))
                        VoiceOver.announce("Kept \(r.filename)")
                    }
                }
                .disabled(r.userVerdict == .keep || !r.availableForReview)
                .scaledButton(14, weight: .semibold)
                .accessibilityLabel("Keep \(r.filename) in \(r.folder)")
                if count > 0 && r.availableForReview {
                    Button("Keep and flag \(count) \(count == 1 ? "other" : "others")…") {
                        plan = Plan(winner: r, changes: ComparisonDecisions.changes(keeping: r.path, in: records),
                                    flagCount: count, omitted: records.count - count - 1)
                    }
                    .scaledButton()
                    .fixedSize(horizontal: false, vertical: true)
                    .help("Mark the other eligible files for cleanup. You will review the count first.")
                    .accessibilityLabel("Keep \(r.filename) and flag \(count) other files for cleanup")
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                if offline { Label("Offline · saved preview", systemImage: "externaldrive.badge.questionmark").foregroundStyle(Theme.marigold) }
                else if !r.availableForReview { Label("Unavailable", systemImage: "questionmark.folder") }
                else if !r.canFlagForCleanup { Label("Protected or private", systemImage: "lock") }
                if r.bestOfGroup == true { Label("Suggested best shot", systemImage: "star.fill").foregroundStyle(Theme.indigo) }
                if r.path == request.paths.first { Text("Selected").foregroundStyle(.secondary) }
            }
            .font(.system(size: Theme.sz(12)))
        }
    }
}

private struct ComparisonImage: View {
    let record: MediaRecord
    let offline: Bool
    @Binding var zoom: PreviewZoom
    @State private var image: NSImage?
    @State private var finished = false
    var body: some View {
        ZStack {
            Theme.lightbox
            if let image { ZoomablePreview(image: image, label: record.filename, zoom: $zoom) }
            else if finished { Text("Preview unavailable").foregroundStyle(.secondary) }
            else { ProgressView() }
        }
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .task(id: record.path + String(offline)) {
            image = nil
            finished = false
            if offline {
                image = await ThumbnailStore.shared.savedPreview(path: record.path, sha: record.sha256)
            } else if record.availableForReview {
                image = await ThumbnailStore.shared.thumbnail(path: record.path, sha: record.sha256, kind: record.kind, size: 2000)
            }
            finished = true
        }
    }
}
