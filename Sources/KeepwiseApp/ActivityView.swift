import SwiftUI
import KeepwiseCore

/// Current job, today's free-tier usage per model and account, and the run log.
struct ActivityView: View {
    @Environment(BackgroundWork.self) private var work
    @Environment(LibraryStore.self) private var store
    @Environment(JobRunner.self) private var jobs
    @State private var rows: [QuotaRow] = []
    @State private var claudeSpentToday: Double = 0
    @State private var history: [UsageDay] = []
    @State private var showClaudeLog = false
    @State private var showGeminiLog = false
    @State private var batches: [MoveBatch] = []
    @State private var showAllBatches = false
    @State private var trashingBatch: MoveBatch?
    @State private var expandedBatches = Set<String>()
    let timer = Timer.publish(every: 2, on: .main, in: .common).autoconnect()

    var body: some View {
        @Bindable var store = store
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                if !(work.running.isEmpty == false && !jobs.running) { job }
                BackgroundWorkSection()
                sectionPicker
                if store.activityTab == "recent" {
                    RecentChanges()
                } else {
                    moves
                    if !store.config.localOnly { aiUsage }
                    if !jobs.log.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Log").font(Theme.caption(16))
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
            await refreshUsage()
            if !jobs.running { await refreshBatches() }
        }
        .task(id: jobs.running) {
            await refreshUsage()
            if !jobs.running { await refreshBatches() }
        }
        .onReceive(timer) { _ in
            if jobs.running { Task { await refreshUsage() } }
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
            .frame(maxWidth: 320)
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
                Text(jobs.title.isEmpty ? "Add a folder or start a review from the main window." : "Last: \(jobs.title)")
                    .font(.system(size: Theme.sz(12))).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder private var aiUsage: some View {
        if store.config.aiProvider == .claude { claudeUsage }
        if store.config.aiProvider != .claude || !store.config.accounts.filter(\.enabled).isEmpty { geminiUsage }
        usageHistoryTable
    }

    @ViewBuilder private var claudeUsage: some View {
        Group {
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Claude spending since \(QuotaDay.lastReset.formatted(date: .abbreviated, time: .shortened))").font(Theme.caption(20, weight: .bold))
                    Text("Model: \(ClaudeModels.catalog.first { $0.id == store.config.claudeModel }?.name ?? store.config.claudeModel). Resets daily at midnight Pacific time (\(QuotaDay.nextReset.formatted(date: .omitted, time: .shortened)) on this Mac).")
                        .font(.system(size: Theme.sz(12))).foregroundStyle(.secondary)
                }
                let budget = store.config.claudeDailyBudget
                VStack(alignment: .leading, spacing: 8) {
                    ViewThatFits(in: .horizontal) {
                        HStack {
                            Text(String(format: "$%.2f spent since the last reset", claudeSpentToday))
                                .font(.system(size: Theme.sz(13.5), weight: .semibold)).monospacedDigit()
                            Spacer()
                            Text(budget > 0 ? String(format: "Daily budget: $%.2f", budget) : "No daily limit")
                                .font(.system(size: Theme.sz(12))).foregroundStyle(.secondary).monospacedDigit()
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            Text(String(format: "$%.2f spent since the last reset", claudeSpentToday))
                                .font(.system(size: Theme.sz(13.5), weight: .semibold)).monospacedDigit()
                            Text(budget > 0 ? String(format: "Daily budget: $%.2f", budget) : "No daily limit")
                                .font(.system(size: Theme.sz(12))).foregroundStyle(.secondary).monospacedDigit()
                        }
                    }
                    if budget > 0 {
                        ProgressView(value: min(1, claudeSpentToday / budget))
                            .tint(claudeSpentToday >= budget ? Theme.brick : Theme.indigo)
                    }
                }
                .padding(14)
                .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 10))
            }
        }
    }

    @ViewBuilder private var geminiUsage: some View {
        Group {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(store.config.aiProvider == .claude ? "Free Gemini quota since \(QuotaDay.lastReset.formatted(date: .abbreviated, time: .shortened)) (not in use — Claude is selected)" : "Free Gemini quota since \(QuotaDay.lastReset.formatted(date: .abbreviated, time: .shortened))")
                        .font(Theme.caption(20, weight: .bold))
                    Text("Resets at midnight Pacific time, \(QuotaDay.nextReset.formatted(date: .omitted, time: .shortened)) on this Mac. Each request goes to the account with the most room left.")
                        .font(.system(size: Theme.sz(12))).foregroundStyle(.secondary)
                }
                VStack(spacing: 14) {
                    ForEach(models, id: \.id) { m in modelRow(m) }
                }
            }
        }
    }

    /// Last two weeks of AI use from both providers.
    private var usageHistoryTable: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Recent AI use").font(Theme.caption(20, weight: .bold))
            Text("Each row is one quota day, shown in your Mac's time (it restarts at \(QuotaDay.nextReset.formatted(date: .omitted, time: .shortened)), which is midnight in California). Gemini is free within its daily quota; Claude is paid.")
                .font(.system(size: Theme.sz(12))).foregroundStyle(.secondary)
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 6) {
                GridRow {
                    Text("Day"); Text("Gemini checks"); Text("Gemini tokens"); Text("Claude checks"); Text("Claude cost")
                }
                .font(.system(size: Theme.sz(11.5), weight: .semibold)).foregroundStyle(.secondary)
                ForEach(history, id: \.day) { d in
                    GridRow {
                        Text(QuotaDay.localSpan(d.day))
                        Text(d.geminiRequests.formatted()).gridColumnAlignment(.trailing)
                        Text(d.geminiTokens.formatted()).gridColumnAlignment(.trailing)
                        Text(d.claudeRequests.formatted()).gridColumnAlignment(.trailing)
                        Text(String(format: "$%.2f", d.claudeUSD)).gridColumnAlignment(.trailing)
                    }
                    .font(.system(size: Theme.sz(12.5))).monospacedDigit()
                }
                Divider().gridCellUnsizedAxes(.horizontal)
                GridRow {
                    Text("Total")
                    Text(history.reduce(0) { $0 + $1.geminiRequests }.formatted())
                    Text(history.reduce(0) { $0 + $1.geminiTokens }.formatted())
                    Text(history.reduce(0) { $0 + $1.claudeRequests }.formatted())
                    Text(String(format: "$%.2f", history.reduce(0) { $0 + $1.claudeUSD }))
                }
                .font(.system(size: Theme.sz(12.5), weight: .semibold)).monospacedDigit()
            }
            .padding(14)
            .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 10))
            Toggle("Show Claude log", isOn: $showClaudeLog).toggleStyle(.switch)
            if showClaudeLog { AIProviderLog(provider: "claude") }
            Toggle("Show Gemini log", isOn: $showGeminiLog).toggleStyle(.switch)
            if showGeminiLog { AIProviderLog(provider: "gemini") }
        }
        .task { history = await store.side.usageHistory() }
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
                Text("No cleanup batches found. Reconnect the drive or choose a folder containing a Keepwise move log.")
                    .foregroundStyle(.secondary)
                chooseReceipt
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
            picker.message = "Choose the cleanup folder with your keepwise-moves log. This only lists its batches."
            guard picker.runModal() == .OK, let folder = picker.url else { return }
            MoveService.remember(folder)
            Task {
                await refreshBatches()
                if !batches.contains(where: { Keepwise.canonicalPath($0.destination.path) == Keepwise.canonicalPath(folder.path) }) {
                    let alert = NSAlert()
                    alert.messageText = "No readable cleanup logs found"
                    alert.informativeText = "Choose the folder with the keepwise-moves file and reconnect its drive if necessary."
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

    // MARK: quota

    struct ModelUsage { let id: String; let name: String; let role: String; let limit: ModelLimit; let accounts: [(String, Int, Int, Int, Bool)] }

    private var models: [ModelUsage] {
        let cfg = store.config
        let ids = cfg.accounts.filter(\.enabled).map(\.id)
        var list: [(String, String)] = [(cfg.decisionModel, "Suggestions")]
        list += cfg.describeChain.enumerated().map { ($1, $0 == 0 ? "Descriptions" : "Descriptions, fallback \($0)") }
        list.append((cfg.embeddingModel, "Search embeddings"))
        return list.compactMap { m, role in
            guard let lim = cfg.limit(m) else { return nil }
            let acc = ids.map { a -> (String, Int, Int, Int, Bool) in
                let r = rows.first { $0.account == a && $0.model == m }
                let req = r?.requests ?? 0
                return (a, req, r?.tokens ?? 0, r?.errors ?? 0, (r?.exhausted ?? false) || req >= lim.rpd)
            }
            return ModelUsage(id: m, name: lim.name, role: role, limit: lim, accounts: acc)
        }
    }

    private func modelRow(_ m: ModelUsage) -> some View {
        let heading = VStack(alignment: .leading, spacing: 2) {
            Text(m.name).font(.system(size: Theme.sz(13), weight: .semibold))
            Text(m.role).font(.system(size: Theme.sz(11.5))).foregroundStyle(.secondary)
            Text("\(m.limit.rpm) a minute, \(m.limit.rpd.formatted()) a day each")
                .font(.system(size: Theme.sz(11))).foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        let accountBars = VStack(alignment: .leading, spacing: 8) {
            ForEach(m.accounts, id: \.0) { a, req, _, errors, exhausted in
                if Theme.scale >= 1.5 {
                    VStack(alignment: .leading, spacing: 4) {
                        FlowLayout(spacing: 10) {
                            Text(a).font(.system(size: Theme.sz(11.5), weight: .medium)).foregroundStyle(.secondary)
                            Text("\(req.formatted()) of \(m.limit.rpd.formatted())").font(Theme.data)
                            if errors > 0 {
                                Text("\(errors) retried").font(.system(size: Theme.sz(11))).foregroundStyle(Theme.marigold)
                                    .help("Requests turned away (busy or rate-limited); Keepwise retried or used the next model.")
                            }
                        }
                        ProgressView(value: min(1, Double(req) / Double(max(1, m.limit.rpd))))
                            .tint(exhausted ? Theme.brick : Theme.indigo)
                    }
                } else {
                    HStack(spacing: 10) {
                        Text(a).font(.system(size: Theme.sz(11.5))).foregroundStyle(.secondary)
                            .frame(minWidth: Theme.sz(48), alignment: .leading)
                        ProgressView(value: min(1, Double(req) / Double(max(1, m.limit.rpd))))
                            .tint(exhausted ? Theme.brick : Theme.indigo)
                        Text("\(req.formatted()) of \(m.limit.rpd.formatted())").font(Theme.data).fixedSize()
                        if errors > 0 {
                            Text("\(errors) retried").font(.system(size: Theme.sz(11))).foregroundStyle(Theme.marigold).fixedSize()
                                .help("Requests turned away (busy or rate-limited); Keepwise retried or used the next model.")
                        }
                    }
                }
            }
        }
        return Group {
            if Theme.scale >= 1.5 {
                VStack(alignment: .leading, spacing: 10) {
                    heading
                    accountBars
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                HStack(alignment: .top, spacing: 18) {
                    heading.frame(minWidth: 160, idealWidth: 190, maxWidth: 220, alignment: .leading)
                    accountBars
                }
            }
        }
        .padding(.bottom, 12)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.hairline).frame(height: 1) }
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

    private func refreshUsage() async {
        let day = QuotaDay.today
        if store.config.aiProvider == .claude {
            claudeSpentToday = await store.side.spendUSD(day: day, provider: "claude")
        }
        let latest = await store.side.quotaRows(day: day)
        if latest != rows { rows = latest }
        let h = await store.side.usageHistory()
        if h != history { history = h }
    }
}

/// One provider's log: use per day and model (and account), then the latest files it checked.
private struct AIProviderLog: View {
    @Environment(LibraryStore.self) private var store
    let provider: String
    @State private var daily: [Database.AIDailyLine] = []
    @State private var checks: [Database.AICheckLine] = []
    @State private var loaded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(provider == "claude" ? "Claude: use per day and model" : "Gemini: use per day, model and account")
                .font(.system(size: Theme.sz(13), weight: .semibold))
            if !loaded {
                ProgressView().controlSize(.small)
            } else if daily.isEmpty {
                Text("No use recorded.").foregroundStyle(.secondary)
            } else {
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 4) {
                    GridRow {
                        Text("Day"); Text("Model")
                        if provider == "gemini" { Text("Account") }
                        Text("Checks"); Text("Tokens")
                        Text(provider == "claude" ? "Cost" : "Errors")
                    }
                    .font(.system(size: Theme.sz(11.5), weight: .semibold)).foregroundStyle(.secondary)
                    ForEach(Array(daily.enumerated()), id: \.offset) { _, d in
                        GridRow {
                            Text(QuotaDay.localSpan(d.day)); Text(d.model)
                            if provider == "gemini" { Text(d.account ?? "") }
                            Text(d.requests.formatted()); Text(d.tokens.formatted())
                            Text(provider == "claude" ? String(format: "$%.2f", d.usd ?? 0) : d.errors.formatted())
                        }
                        .font(.system(size: Theme.sz(12))).monospacedDigit()
                    }
                }
            }
            Text("Latest files checked (\(checks.count))").font(.system(size: Theme.sz(13), weight: .semibold)).padding(.top, 6)
            LazyVStack(alignment: .leading, spacing: 3) {
                ForEach(Array(checks.enumerated()), id: \.offset) { _, c in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(Self.when(c.at)).monospacedDigit().foregroundStyle(.secondary).frame(width: 120, alignment: .leading)
                        Text(c.verdict ?? "—").frame(width: 70, alignment: .leading)
                        Text(c.filename).lineLimit(1).truncationMode(.middle).help(c.folder)
                        Spacer(minLength: 8)
                        Text(c.steps.joined(separator: " · ")).lineLimit(1).truncationMode(.tail).foregroundStyle(.secondary)
                    }
                    .font(.system(size: Theme.sz(11.5)))
                }
            }
        }
        .padding(14)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 10))
        .task {
            let r = store.side, p = provider
            async let d = r.aiDailyLog(provider: p)
            async let c = r.recentAIChecks(provider: p)
            (daily, checks) = await (d, c)
            loaded = true
        }
    }

    static func when(_ iso: String) -> String {
        guard let d = ISO8601DateFormatter().date(from: iso) else { return iso }
        return d.formatted(date: .abbreviated, time: .shortened)
    }
}
