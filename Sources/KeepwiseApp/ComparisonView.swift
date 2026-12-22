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
                Text((folders == 1 ? "" : "These \(records.count) files are in \(folders) folders. ") + "Zoom or drag one picture and the others follow, so you can check faces and focus.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                GeometryReader { geo in
                    // As many side by side as fit; the rest is a scroll away.
                    let columns = CGFloat(min(records.count, max(2, Int(geo.size.width / Theme.sz(280)))))
                    ScrollView([.horizontal, .vertical]) {
                        LazyHStack(alignment: .top, spacing: 14) {
                            ForEach(records.indices, id: \.self) { index in
                                card(index, eligible: eligible, showFolder: folders > 1, height: max(168, geo.size.height - Theme.sz(folders > 1 ? 205 : 168)))
                                    .frame(width: max(260, (geo.size.width - 14 * (columns - 1)) / columns))
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
            }
        }
        .padding(18)
        .frame(width: sheetSize.width, height: sheetSize.height)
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
            return Alert(title: Text("Keep “\(plan.winner.filename)” and mark the other \(plan.flagCount == 1 ? "one" : plan.flagCount.formatted()) for cleanup?"),
                         message: Text("Only labels will change. No files will move.\(skipped) You can undo this as one change."),
                         primaryButton: .default(Text("Keep Only This One")) {
                             VoiceOver.announce("Kept \(plan.winner.filename) and marked \(plan.flagCount.fileCountText) for cleanup")
                             store.applyComparison(plan.changes, winner: plan.winner, records: records)
                             dismiss()
                         }, secondaryButton: .cancel())
        }
    }

    /// Nearly as large as the window: the bigger the pictures, the easier the choice.
    private let sheetSize: CGSize = {
        let f = NSApp.libraryWindow?.contentLayoutRect.size ?? CGSize(width: 1200, height: 800)
        return CGSize(width: max(740, f.width - 60), height: max(480, f.height - 30))
    }()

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

    private func card(_ index: Int, eligible: Int, showFolder: Bool, height: CGFloat) -> some View {
        let r = records[index]
        let offline = DriveRecovery.volume(r.path).map(store.offlineDrives.contains) ?? false
        let count = eligible - (r.canFlagForCleanup && r.userVerdict == nil ? 1 : 0)
        return VStack(alignment: .leading, spacing: 8) {
            ComparisonImage(record: r, offline: offline, zoom: $zoom).frame(height: height)
                .overlay(alignment: .topLeading) {
                    if r.bestOfGroup == true {
                        Label("Suggested best", systemImage: "star.fill").font(.system(size: Theme.sz(11.5), weight: .semibold))
                            .foregroundStyle(.white).padding(.horizontal, 9).padding(.vertical, 5)
                            .solidBackground(Theme.indigo, in: Capsule()).padding(8)
                    }
                }
            VStack(alignment: .leading, spacing: 4) {
                Text(r.filename).fontWeight(.semibold).lineLimit(2).truncationMode(.middle).help(r.filename)
                if let verdict = r.effectiveVerdict { VerdictPill(verdict: verdict, chosen: r.userVerdict != nil) }
            }
            if showFolder {
                Label((r.folder as NSString).lastPathComponent, systemImage: "folder")
                    .font(.system(size: Theme.sz(12))).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle).help(r.path)
            }
            FlowLayout(spacing: 8) {
                if let d = r.bestDate {
                    Text(d.formatted(date: .abbreviated, time: .omitted))
                    Text(d.formatted(date: .omitted, time: .shortened))
                }
                if let w = r.width, let h = r.height { Text(verbatim: "\(w) × \(h)") }
                Text(r.sizeBytes.bytesText)
                if !simple, let sharp = r.vision.sharpness {
                    Text("Sharpness \(Double(sharp).formatted(.number.precision(.fractionLength(1))))")
                }
            }
            .font(.system(size: Theme.sz(12))).foregroundStyle(.secondary).monospacedDigit()
            FlowLayout(spacing: 8) {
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
                    Button("Keep Only This One…") {
                        plan = Plan(winner: r, changes: ComparisonDecisions.changes(keeping: r.path, in: records),
                                    flagCount: count, omitted: records.count - count - 1)
                    }
                    .scaledButton(14, weight: .semibold, prominent: r.bestOfGroup == true)
                    .help("Keep this one and mark the other \(count.formatted()) for cleanup. Asks first, and nothing moves yet.")
                    .accessibilityLabel("Keep \(r.filename) and mark \(count) other files for cleanup")
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                if offline { Label("Offline · saved preview", systemImage: "externaldrive.badge.questionmark").foregroundStyle(Theme.marigold) }
                else if !r.availableForReview { Label("Unavailable", systemImage: "questionmark.folder") }
                else if !r.canFlagForCleanup { Label("Protected or private", systemImage: "lock") }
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
