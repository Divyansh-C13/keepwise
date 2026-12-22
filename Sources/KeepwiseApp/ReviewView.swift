import SwiftUI
import KeepwiseCore

/// One file at a time. Together deliberately omits private information, sharing and cleanup.
struct ReviewView: View {
    @Environment(LibraryStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dismiss) private var dismiss
    @AppStorage("simpleControls") private var simple = false
    let queue: [String]
    let following: String?
    let together: Bool
    let nextBatchTitle: String
    let onNextBatch: (() -> Void)?

    init(queue: [String], start: Int, following: String?, together: Bool = false,
         nextBatchTitle: String = "Review Next 10", onNextBatch: (() -> Void)? = nil) {
        self.following = following
        self.queue = queue
        self.together = together
        self.nextBatchTitle = nextBatchTitle
        self.onNextBatch = onNextBatch
        _index = State(initialValue: start)
    }

    private struct InitialChoice {
        let verdict: Verdict?
    }

    @State private var index: Int
    @State private var image: NSImage?
    @State private var previewLoaded = false
    @State private var zoom = PreviewZoom()
    @State private var record: MediaRecord?
    @State private var trail = ReviewTrail()
    @State private var initialVerdicts: [String: InitialChoice] = [:]
    @State private var skipped = Set<String>()
    @State private var saving = false
    @State private var summary = false
    @State private var completed = false
    @State private var problem: String?
    @State private var confirmKeepChange = false
    /// The current photo and the others like it.
    @State private var similar: [MediaRecord] = []
    @State private var comparison: ComparisonRequest?
    /// Files that got their label in Compare: no need to ask about them again.
    @State private var settled = Set<String>()
    /// Comparisons made from here, each with how many choices came before it, so Undo goes back in order.
    @State private var compared: [(after: Int, index: Int, paths: Set<String>, undo: @MainActor () async -> Void)] = []

    private let sheetSize: CGSize = {
        let f = NSApp.libraryWindow?.contentLayoutRect.size ?? CGSize(width: 1200, height: 800)
        return CGSize(width: max(740, f.width - 24), height: max(480, f.height - 8))
    }()

    var body: some View {
        VStack(spacing: 0) {
            if summary {
                recap
            } else {
                topBar
                HStack(spacing: 0) {
                    photo
                    if let record, !together { caption(record).frame(width: min(340, sheetSize.width * 0.4)) }
                }
                keys
            }
        }
        .frame(width: sheetSize.width, height: sheetSize.height)
        .background(Color(white: 0.07))
        .environment(\.colorScheme, .dark)
        .disabled(saving)
        .interactiveDismissDisabled()
        .shortcutGuide(inReview: true, together: together)
        .task(id: index) { await load() }
        .sheet(item: $comparison, onDismiss: afterComparing) { ComparisonView(request: $0).environment(store).textSizeRoot() }
        .confirmationDialog("Change your Keep choice to Mark for Cleanup?", isPresented: $confirmKeepChange) {
            Button("Mark for Cleanup", role: .destructive) { decide(.junk) }
            Button("Leave as Keep", role: .cancel) {}
        } message: {
            Text("Only the label will change. This file will become eligible for cleanup.")
        }
        .alert("Couldn’t save this choice", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("OK") { problem = nil }
        } message: { Text(problem ?? "") }
    }

    private var topBar: some View {
        VStack(spacing: 0) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    sessionTitle
                    Spacer(minLength: 8)
                    sessionActions
                }
                VStack(alignment: .leading, spacing: 8) {
                    sessionTitle
                    FlowLayout(spacing: 10) { sessionActions }
                }
            }
            .padding(.horizontal, 18).padding(.vertical, 12)
            ProgressView(value: Double(index + 1), total: Double(max(1, queue.count)))
                .progressViewStyle(.linear).accessibilityLabel("Review progress")
        }
    }

    private var sessionTitle: some View {
        HStack(spacing: 12) {
            Text(together ? "Review Together" : "Review").font(Theme.caption(18, weight: .bold))
            Text("\(index + 1) of \(queue.count)").font(Theme.data).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var sessionActions: some View {
        if !together, let r = record, r.availableForReview {
            SafeShareButton(paths: [r.path])
            Button("Open") { open() }.keyboardShortcut("o", modifiers: []).scaledButton()
        }
        undoButton
        Button("Done") {
            if trail.last == nil && skipped.isEmpty { finishReview() }
            else {
                summary = true
                VoiceOver.announce("Review paused")
            }
        }
        .keyboardShortcut(.cancelAction)
        .scaledButton()
    }

    private var undoButton: some View {
        Button { undo() } label: { Label("Undo", systemImage: "arrow.uturn.backward") }
            .keyboardShortcut("z", modifiers: .command)
            .disabled(trail.last == nil && compared.isEmpty)
            .help("Undo the last decision (⌘Z)")
            .scaledButton()
    }

    private var photo: some View {
        ZStack {
            if let r = record, r.availableForReview, r.kind == .video || r.kind == .audio {
                MediaPane(url: URL(fileURLWithPath: r.path)).id(r.path).padding(16)
            } else if let image {
                ZoomablePreview(image: image, label: together ? "Photo \(index + 1)" : record?.filename ?? "File preview", zoom: $zoom)
                    .id(index)
                    .transition(reduceMotion ? .identity : .opacity)
                    .overlay(alignment: .topTrailing) {
                        ZoomControls(zoom: $zoom).padding(8)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10)).padding(10)
                    }
            } else if previewLoaded {
                ContentUnavailableView("Preview unavailable", systemImage: "photo.badge.exclamationmark",
                                       description: Text("Skip this item to continue."))
            } else { ProgressView() }
        }
        // Lets the picture give up space at large text sizes so the choice buttons always fit in the sheet.
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
        .clipped()
    }

    private func caption(_ r: MediaRecord) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(r.ai?.description?.title ?? r.filename).font(Theme.caption(21, weight: .bold))
                    .fixedSize(horizontal: false, vertical: true)
                FlowLayout(spacing: 8) {
                    if let v = r.effectiveVerdict { VerdictPill(verdict: v, chosen: r.userVerdict != nil) }
                    Text(r.reviewSource).font(.system(size: Theme.sz(13))).foregroundStyle(.secondary)
                }
                if !r.canFlagForCleanup {
                    Label("Cleanup is unavailable for protected, private or unavailable files.", systemImage: "lock")
                        .font(.system(size: Theme.sz(13))).foregroundStyle(.secondary)
                }
                if r.userVerdict == nil {
                    if r.effectiveVerdict == .duplicate {
                        Text("Keepwise will verify the original before moving this copy.")
                    } else if let why = r.verdictExplanation ?? r.autoReasons?.first {
                        Text(why).font(.system(size: Theme.sz(13))).foregroundStyle(.secondary)
                    }
                }
                if similar.count > 1 { similarShots(r) }
                if let d = r.ai?.description?.description {
                    Text(d).font(.system(size: Theme.sz(13.5))).lineSpacing(3)
                }
                if !simple, let d = r.ai?.decision {
                    DisclosureGroup("AI estimates") {
                        ProbBar(label: "Worth keeping", value: d.keep, color: Theme.leaf)
                        ProbBar(label: "Forwarded", value: d.forwarded, color: Theme.brick)
                    }
                    .opensFromTitle()
                }
                VStack(alignment: .leading, spacing: 5) {
                    if let d = r.bestDate { Label(d.formatted(date: .long, time: .shortened), systemImage: "calendar") }
                    if let p = r.place?.formatted { Label(p, systemImage: "mappin") }
                    if !simple, let m = r.camera.model { Label(OverviewData.cameraName(m), systemImage: "camera") }
                    if r.ai?.description?.title != nil { Label(r.filename, systemImage: "doc") }
                }
                .labelStyle(InspectorLabelStyle())
                .font(.system(size: Theme.sz(12.5))).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(18)
        }
        .background(Color.white.opacity(0.04))
    }

    /// "One of 4 similar shots": deciding on them side by side is quicker than one after another.
    private func similarShots(_ r: MediaRecord) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("One of \(similar.count.formatted()) similar shots").font(.system(size: Theme.sz(13), weight: .semibold))
            HStack(spacing: 4) {
                ForEach(similar.prefix(5), id: \.path) { s in
                    SimilarThumb(record: s, current: s.path == r.path)
                }
            }
            .accessibilityHidden(true)
            Button { comparison = ComparisonRequest(paths: [r.path], group: r.nearDuplicateGroup) } label: {
                Label("Compare Them…", systemImage: "rectangle.split.2x1")
            }
            .keyboardShortcut("c", modifiers: []).scaledButton()
            .help("See them side by side and keep the best (C)")
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
    }

    private func afterComparing() {
        let paths = similar.map(\.path), current = record?.path
        Task {
            await store.comparisonWork?.value
            let now = await store.reader.records(paths)
            let decided = Set(now.filter { $0.userVerdict != nil }.map(\.path))
            if let undo = store.undoComparison, !decided.isSubset(of: settled) {
                compared.append((after: trail.count, index: index, paths: decided.subtracting(settled), undo: undo))
            }
            settled.formUnion(decided)
            guard let current, record?.path == current, let fresh = now.first(where: { $0.path == current }) else { return }
            record = fresh
            similar = now
            if settled.contains(current) { advance() }
        }
    }

    private var keys: some View {
        VStack(spacing: 9) {
            Text(together ? "Keep your favorites. Skip leaves a photo unchanged." : "Choices are saved as labels. Nothing moves during review.")
                .font(.system(size: Theme.sz(12.5))).foregroundStyle(.secondary)
            HStack(spacing: 12) {
                arrow(previous: true)
                Spacer(minLength: 0)
                FlowLayout(spacing: 10) {
                    decision("Keep", key: "k", verdict: .keep)
                    if together || simple || record?.availableForReview != true || previewUnavailable {
                        decision("Skip", key: "s", verdict: nil)
                    } else {
                        decision("Decide Later", key: "r", verdict: .review)
                    }
                    if !together {
                        decision("Mark for Cleanup", key: "j", verdict: .junk)
                        if !simple { decision("Document", key: "d", verdict: .document) }
                    }
                }
                Spacer(minLength: 0)
                arrow(previous: false)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .background(Color.white.opacity(0.04))
    }

    private var previewUnavailable: Bool {
        previewLoaded && image == nil && record?.kind != .video && record?.kind != .audio
    }

    private func decision(_ title: String, key: KeyEquivalent, verdict: Verdict?) -> some View {
        let selected = verdict != nil && record?.userVerdict == verdict
        let unavailable = verdict != nil && (record?.availableForReview != true || !previewLoaded || previewUnavailable ||
            (verdict == .junk && record?.canFlagForCleanup != true) || (together && image == nil))
        return Button {
            if verdict == .junk && record?.userVerdict == .keep { confirmKeepChange = true }
            else if let verdict { decide(verdict) } else { skip() }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: verdict?.symbol ?? "forward.end")
                Text(title)
                if !simple && !together && Theme.scale <= 1.5 {
                    Text(String(key.character).uppercased()).font(.system(size: Theme.sz(11), weight: .bold).monospaced())
                        .padding(.horizontal, 5).padding(.vertical, 2)
                        .background(Color.white.opacity(0.15), in: RoundedRectangle(cornerRadius: 4))
                }
            }
            .font(.system(size: Theme.sz(14), weight: .semibold))
            .foregroundStyle(.white).padding(.horizontal, 12)
            .frame(minWidth: Theme.sz(108), minHeight: 44)
            .background(verdict?.buttonFill ?? Color(white: 0.27), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.white.opacity(selected ? 0.85 : 0.16), lineWidth: selected ? 2 : 1))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .keyboardShortcut(key, modifiers: [])
        .disabled(unavailable)
    }

    private func arrow(previous: Bool) -> some View {
        Button {
            if previous { go(to: index - 1) } else { skip() }
        } label: {
            Image(systemName: previous ? "chevron.left" : "chevron.right")
                .font(.system(size: Theme.sz(15), weight: .semibold)).foregroundStyle(.white)
                .frame(width: 44, height: 44).background(Color.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(previous ? "Previous" : "Next without changing")
        .help(previous ? "Previous (←)" : "Skip without changing (→)")
        .disabled(previous && index == 0)
        .keyboardShortcut(previous ? .leftArrow : .rightArrow, modifiers: [])
    }

    private var recap: some View {
        ScrollView {
            VStack(spacing: 20) {
                Text(completed ? "Review complete" : "Review paused").font(Theme.caption(27, weight: .bold))
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(Verdict.sortOrder, id: \.self) { choice in
                        let count = trail.choices.values.filter { $0 == choice }.count
                        if count > 0 {
                            Label("\(count.formatted()) · \(choice == .junk ? "Marked for cleanup" : choice.displayName)", systemImage: choice.symbol)
                        }
                    }
                    let unchanged = skipped.subtracting(trail.choices.keys).count
                    if unchanged > 0 { Label("\(unchanged.formatted()) skipped", systemImage: "forward.end") }
                }
                Text("Your choices are saved. No files moved.")
                if !together && (!completed || following != nil) {
                    Text("Continue Review will pick up where you left off.").foregroundStyle(.secondary)
                }
                let hasNextBatch = !together && completed && following != nil && onNextBatch != nil
                FlowLayout(spacing: 12) {
                    undoButton
                    Button("Back to Review") {
                        completed = false
                        summary = false
                        savePlace()
                        VoiceOver.announce("Back to review. Item \(index + 1) of \(queue.count)")
                    }
                    if hasNextBatch {
                        Button(nextBatchTitle) { finishReview(continueNextBatch: true) }
                            .mainButton()
                        Button("Done") { finishReview() }
                            .keyboardShortcut(.cancelAction)
                    } else {
                        Button("Done") { finishReview() }
                            .mainButton()
                            .keyboardShortcut(.cancelAction)
                    }
                }
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(24)
        }
        .defaultScrollAnchor(.center, for: .alignment)
    }

    private func savePlace() {
        guard !together, queue.indices.contains(index) else { return }
        store.reviewPath = completed ? following : queue[index]
        store.saveWorkspace(immediate: summary)
    }

    private func load() async {
        guard queue.indices.contains(index) else { return }
        let path = queue[index]
        savePlace()
        let records = await store.reader.records(Array(queue.dropFirst(index).prefix(3)))
        guard !Task.isCancelled else { return }
        guard let item = records.first, item.path == path, item.availableForReview, !together || (item.canReviewTogether && (item.userVerdict == nil || trail.choices[path] != nil)) else {
            previewLoaded = true
            return
        }
        record = item
        if !together, let group = item.nearDuplicateGroup {
            let found = (try? await store.reader.comparisonRecords(ComparisonRequest(paths: [path], group: group))) ?? []
            guard !Task.isCancelled else { return }
            similar = found
        }
        for next in records.dropFirst() where next.kind == .photo && next.availableForReview && next.unit == nil && (!together || next.canReviewTogether) {
            await ThumbnailStore.shared.prefetch(path: next.path, sha: next.sha256, kind: next.kind, size: 2000)
        }
        guard !Task.isCancelled else { return }
        if item.kind == .video || item.kind == .audio {
            previewLoaded = true
            return
        }
        let img = await ThumbnailStore.shared.thumbnail(path: path, sha: item.sha256, kind: item.kind, size: 2000)
        guard !Task.isCancelled else { return }
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) {
            image = img
            previewLoaded = true
        }
    }

    private func decide(_ verdict: Verdict) {
        guard !saving, let r = record, r.path == queue[index], previewLoaded, !previewUnavailable, r.availableForReview,
              !together || (verdict == .keep && r.canReviewTogether),
              verdict != .junk || r.canFlagForCleanup else { return }
        let choiceText = verdict == .junk ? "Marked for Cleanup" : "Marked as \(verdict.displayName)"
        guard r.userVerdict != verdict else { advance(announcementPrefix: choiceText); return }
        saving = true
        Task {
            defer { saving = false }
            do {
                guard try await store.writer.saveReview(path: r.path, digest: r.sha256, expected: r.userVerdict,
                                                        choice: verdict, together: together) else {
                    problem = "This item changed during review. Your choice was not applied. Skip it or reopen the review."
                    record = nil
                    image = nil
                    return
                }
                if initialVerdicts[r.path] == nil {
                    initialVerdicts[r.path] = InitialChoice(verdict: r.userVerdict)
                }
                trail.record(index: index, path: r.path, digest: r.sha256, previous: r.userVerdict, choice: verdict)
                record?.userVerdict = verdict
                advance(announcementPrefix: choiceText)
            } catch { problem = together ? "Please try again." : error.localizedDescription }
        }
    }

    private func undo() {
        guard !saving else { return }
        if let last = compared.last, last.after == trail.count {
            saving = true
            compared.removeLast()
            Task {
                defer { saving = false }
                await last.undo()
                settled.subtract(last.paths)
                summary = false
                completed = false
                VoiceOver.announce("Undid the comparison. Item \(last.index + 1) of \(queue.count)")
                if last.index == index { await load() } else { go(to: last.index, announce: false) }
            }
            return
        }
        guard let last = trail.last else { return }
        saving = true
        Task {
            defer { saving = false }
            do {
                guard try await store.writer.saveReview(path: last.path, digest: last.digest, expected: last.choice,
                                                        choice: last.previous, together: together) else {
                    problem = "This item changed since your last choice. Check its current status in the library."
                    return
                }
                trail.undo()
                if trail.choices[last.path] == nil {
                    initialVerdicts.removeValue(forKey: last.path)
                }
                summary = false
                completed = false
                VoiceOver.announce("Undid last choice. Item \(last.index + 1) of \(queue.count)")
                if last.index == index { record?.userVerdict = last.previous; savePlace() }
                else { go(to: last.index, announce: false) }
            } catch { problem = together ? "Please try again." : error.localizedDescription }
        }
    }

    private func finishReview(continueNextBatch: Bool = false) {
        if !together { savePlace(); store.saveWorkspace(immediate: true) }
        let changes: [(path: String, previous: Verdict?)] = trail.choices.keys.sorted().compactMap { path in
            guard let initial = initialVerdicts[path], initial.verdict != trail.choices[path] else { return nil }
            return (path: path, previous: initial.verdict)
        }
        if !changes.isEmpty {
            store.registerReviewUndo(changes: changes)
        }
        if continueNextBatch {
            onNextBatch?()
        } else {
            store.reload()
        }
        dismiss()
    }

    private func skip() {
        guard !saving, queue.indices.contains(index) else { return }
        skipped.insert(queue[index])
        advance(announcementPrefix: "Skipped")
    }

    private func advance(announcementPrefix: String? = nil) {
        if let next = (index + 1..<max(index + 1, queue.count)).first(where: { !settled.contains(queue[$0]) }) {
            if let prefix = announcementPrefix {
                VoiceOver.announce("\(prefix). Item \(next + 1) of \(queue.count)")
            }
            go(to: next, announce: announcementPrefix == nil)
        } else {
            completed = true
            summary = true
            savePlace()
            let doneText = announcementPrefix.map { "\($0). Review complete." } ?? "Review complete."
            VoiceOver.announce(doneText)
        }
    }

    private func go(to next: Int, announce: Bool = true) {
        guard queue.indices.contains(next) else { return }
        image = nil
        record = nil
        similar = []
        previewLoaded = false
        zoom = PreviewZoom()
        index = next
        savePlace()
        if announce {
            VoiceOver.announce("Item \(next + 1) of \(queue.count)")
        }
    }

    private func open() {
        guard !together, let record, record.availableForReview else { return }
        NSWorkspace.shared.open(URL(fileURLWithPath: record.path))
    }
}

private struct SimilarThumb: View {
    let record: MediaRecord
    let current: Bool
    @State private var image: NSImage?
    var body: some View {
        Color.white.opacity(0.08).frame(width: 48, height: 48)
            .overlay { if let image { Image(nsImage: image).resizable().scaledToFill() } }
            .clipShape(RoundedRectangle(cornerRadius: 5))
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(.white, lineWidth: current ? 2 : 0))
            .overlay(alignment: .topTrailing) {
                if record.bestOfGroup == true {
                    Image(systemName: "star.circle.fill").font(.system(size: 13)).foregroundStyle(.white, Theme.marigold).padding(2)
                }
            }
            .task(id: record.path) { image = await ThumbnailStore.shared.thumbnail(path: record.path, sha: record.sha256, kind: record.kind) }
    }
}

private extension LibraryWriter {
    func saveReview(path: String, digest: String, expected: Verdict?, choice: Verdict?, together: Bool) throws -> Bool {
        try db.saveReviewedChoice(path: path, digest: digest, expected: expected, choice: choice, together: together)
    }
}
