import Foundation
import AppKit
import Observation
import KeepwiseCore

/// Handed to a job's work: report progress, check for Stop.
struct JobContext: Sendable {
    let progress: @Sendable (_ done: Int, _ total: Int, _ detail: String) -> Void
    var isCancelled: Bool { Task.isCancelled }
    func checkCancelled() throws { try Task.checkCancellation() }
}

/// Outcome reported when a background job finishes.
enum JobOutcome: Sendable, Equatable {
    case complete, stopped, attention, failed
}

/// Runs scans, AI analysis and long library operations (moves, exports, bulk edits) off the main thread
/// (each job gets its own SQLite connection) and publishes progress. Thumbnails outrank job work.
@MainActor @Observable
final class JobRunner {
    typealias Outcome = JobOutcome
    weak var store: LibraryStore?
    var outcome: JobOutcome = .complete
    var scanWarnings: [String] = []
    private var retryFolders: [URL] = []
    private var retryJournal = false
    @ObservationIgnored private var retryRecheck = false
    private var networkJob = false
    var canRetry: Bool { !retryFolders.isEmpty && outcome != .complete && !running }
    func retryScan(store: LibraryStore) { scanFolders(retryFolders, store: store, keepJournal: retryJournal, recheck: retryRecheck) }
    func cancelNetworkJob() { if networkJob { cancel() } }
    var running = false
    /// Reading the very first folder: Home shows the scan itself until it is done.
    private(set) var firstScan = false
    var cancelling = false
    var title = ""
    var done = 0
    var total = 0
    var detail = ""
    var tokens = 0
    /// Total unknown: show a spinner rather than a bar.
    var indeterminate: Bool { total == 0 }
    var log: [String] = []
    private var task: Task<Void, Never>?
    private var startedAt: Date?

    private static let timeFmt: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    var fraction: Double { total == 0 ? 0 : min(1, Double(done) / Double(total)) }

    /// Plain-English time remaining once enough items have finished to estimate reliably.
    var etaText: String? {
        guard running, !cancelling, let startedAt, total > 0, done >= 5, done < total else { return nil }
        let elapsed = Date().timeIntervalSince(startedAt)
        guard elapsed >= 3 else { return nil }
        let rate = Double(done) / elapsed
        guard rate > 0 else { return nil }
        let secs = Int((Double(total - done) / rate).rounded())
        if secs < 10 { return "a few seconds left" }
        if secs < 60 { return "~\(secs) sec left" }
        let mins = (secs + 30) / 60
        if mins < 60 { return "~\(mins) min left" }
        let hrs = mins / 60
        let remMins = mins % 60
        return remMins > 0 ? "~\(hrs)h \(remMins)m left" : "~\(hrs)h left"
    }

    private func note(_ s: String) {
        log.append("\(Self.timeFmt.string(from: Date()))  \(s)")
        if log.count > 400 { log.removeFirst(log.count - 400) }
    }

    /// Looks through one folder already in the library for anything new, changed or gone.
    func checkForNewFiles(in folder: String, store: LibraryStore) {
        scanFolders([URL(fileURLWithPath: folder, isDirectory: true)], store: store, recheck: true)
    }

    /// Looks through the folders you added (those that are connected) for anything new, changed or gone.
    func checkForNewFiles(store: LibraryStore) {
        guard !running else { return }
        let added = store.watchedFolders, here = added.filter { FileManager.default.fileExists(atPath: $0) }
        guard !here.isEmpty else {
            store.showToast(added.isEmpty ? "Add a folder first." : "Your folders aren’t connected. Plug in the drive and try again.")
            return
        }
        scanFolders(here.map { URL(fileURLWithPath: $0, isDirectory: true) }, store: store, recheck: true)
    }

    func scanFolders(_ folders: [URL], store: LibraryStore, keepJournal: Bool = false, recheck: Bool = false) {
        self.store = store
        guard !running, !folders.isEmpty else { return }
        let label = folders.count == 1 ? "“\(folders[0].lastPathComponent)”" : "\(folders.count) folders"
        let first = store.folderStats.isEmpty && store.totalCount == 0
        start(recheck ? "Checking \(label) for new files" : "Scanning \(label)")
        firstScan = first
        let locate = store.config.lookupPlaces
        retryFolders = folders
        retryJournal = keepJournal
        retryRecheck = recheck
        networkJob = locate
        let throttle = ProgressThrottle()
        task = Task.detached(priority: .utility) { [weak self] in
            do {
                let db = try Database()
                var totalNew = 0, totalSkipped = 0, totalFailed = 0, totalReused = 0, totalRestored = 0
                var movedFolders: [(from: String, to: String)] = [], copies: [String] = []
                var totalJournalAI = 0, journalOn: [String] = [], journalFailed: [String] = []
                var renamed: [(from: String, to: String)] = []
                var stopped = false
                var warnings: [String] = []
                var options = LocalPipeline.Options()
                options.geocode = locate
                options.recheck = recheck
                for (idx, folder) in folders.enumerated() {
                    if Task.isCancelled { stopped = true; break }
                    let prefix = folders.count > 1 ? "[\(idx + 1)/\(folders.count) \(folder.lastPathComponent)] " : ""
                    let p = try await LocalPipeline(db: db, options: options).scan(folder) { p in
                        guard throttle.shouldEmit(force: p.total > 0 && p.done + p.skipped >= p.total) else { return }
                        let doneCount = p.done + p.skipped, totalCount = p.total, cur = prefix + p.current
                        Task { @MainActor [weak self] in
                            guard let self, self.running else { return }
                            self.done = doneCount; self.total = totalCount; self.detail = cur
                        }
                    }
                    warnings.append(contentsOf: p.warnings)
                    totalNew += p.done; totalSkipped += p.skipped; totalFailed += p.failed; totalReused += p.reused; totalRestored += p.restoredChoices
                    if let r = p.remappedDrive { renamed.append(r) }
                    if let m = p.movedFolder { movedFolders.append(m) }
                    if let c = p.copiedFrom { copies.append(c) }
                    totalJournalAI += p.journalAI
                    // You asked for a copy on the drive when adding this folder.
                    if keepJournal, p.stoppedReason == nil {
                        do {
                            try DriveJournal.setEnabled(true, db: db, root: folder.path)
                            try DriveJournal.sync(db: db)
                            journalOn.append(folder.lastPathComponent)
                        } catch { journalFailed.append("Couldn't keep a copy on the drive for “\(folder.lastPathComponent)”: \(error)") }
                    }
                    if p.stoppedReason != nil { stopped = true; break }
                }
                let empty = !stopped && totalNew + totalSkipped + totalFailed == 0
                let msg = empty ? "Nothing to add from \(label): it has no files, or only kinds you left out in Settings."
                    : stopped
                    ? "Stopped scanning \(label) after \(totalNew.fileCountText)."
                    : (totalNew == 0 ? "No new files in \(label)" : totalSkipped == 0 ? "Added \(totalNew.fileCountText) from \(label)" : "Found \(totalNew == 1 ? "1 new or changed file" : "\(totalNew.formatted()) new or changed files") in \(label)")
                        + (totalFailed > 0 ? ", \(totalFailed.formatted()) couldn't be read." : ".")
                // Plain words: the drive was recognised, nothing was lost, nothing was paid for twice.
                let notes = renamed.map { r in
                    "Recognised the drive “\((r.from as NSString).lastPathComponent)” as “\((r.to as NSString).lastPathComponent)”: your choices and AI results were kept."
                } + movedFolders.map { m in
                    "Recognised “\((m.to as NSString).lastPathComponent)” as the folder you added at “\(m.from)”: your choices and AI results moved with it."
                } + copies.map { c in
                    "This looks like a copy of “\((c as NSString).lastPathComponent)”, so it is listed as a separate folder."
                } + (totalReused > 0 ? ["Reused earlier AI results for \(totalReused.fileCountText) (no new AI cost)."] : [])
                  + (totalJournalAI > 0 ? ["Took back \(totalJournalAI) AI results saved on the drive (no new AI cost)."] : [])
                  + (totalRestored > 0 ? ["Brought back your earlier choices for \(totalRestored.fileCountText)."] : [])
                  + (journalOn.isEmpty ? [] : ["A copy of AI results and your choices is now kept on the drive for “\(journalOn.joined(separator: "”, “"))”."])
                  + journalFailed
                let full = ([msg] + notes).joined(separator: " ")
                let issues = warnings + journalFailed
                let status: Outcome = stopped ? .stopped : (empty || !issues.isEmpty || totalFailed > 0 ? .attention : .complete)
                let moves = renamed
                await MainActor.run { [weak self] in
                    for r in moves {
                        if let f = store.scopeFolder, f == r.from || f.hasPrefix(r.from + "/") {
                            store.scopeFolder = r.to + f.dropFirst(r.from.count)
                        }
                    }
                    self?.scanWarnings = issues
                    for issue in issues.prefix(50) { self?.note(issue) }
                    self?.finish(full, store, status)
                }
            } catch is CancellationError {
                await MainActor.run { [weak self] in self?.finish("Stopped scanning \(label).", store, .stopped) }
            } catch {
                let err = "\(error)"
                await MainActor.run { [weak self] in self?.finish("Scan failed: \(err)", store, .failed) }
            }
        }
    }

    func analyze(store: LibraryStore, paths: [String]? = nil, whole: Bool = false, describe: Bool = true) {
        self.store = store
        guard !running else { return }
        let config = store.config
        guard !config.localOnly else { store.showToast("Local Only is on. Change it in Settings → General to use AI."); return }
        let hidden = store.hiddenFolders
        let provider = config.aiProvider == .claude ? "Claude" : "Gemini"
        let folder = store.scopeFolder, query = store.currentQuery
        let scope = paths != nil ? "Selected files (check again)" : whole ? "All ticked folders" :
            "\(query.filter.title) · \(folder ?? (store.hiddenFolders.isEmpty ? "All folders" : "All ticked folders"))" + (query.search.isEmpty ? "" : " · \(query.search)")
        start("Checking AI setup & eligible files")
        networkJob = true
        task = Task {
            do {
                // Verify an API key exists BEFORE scanning thousands of rows for eligibility.
                let hasKey = await Task.detached(priority: .userInitiated) {
                    if config.aiProvider == .claude { return !config.readyClaudeKeys().isEmpty }
                    return config.accounts.contains { $0.enabled && KeyStore.key(for: $0.id) != nil }
                }.value
                try Task.checkCancellation()
                guard hasKey else {
                    running = false; networkJob = false; title = ""; detail = ""; startedAt = nil
                    // Keys are there but switched off, or gone from the Keychain: Settings shows which. Otherwise, the guide.
                    let listed = config.aiProvider == .claude ? config.claudeKeysSetting?.isEmpty == false : !config.accounts.isEmpty
                    NotificationCenter.default.post(name: listed ? .openAISettings : .setUpAI, object: nil)
                    return
                }
                let (eligible, excluded) = try await store.reader.aiSelection(query: query, folder: folder, selected: paths, whole: whole, hidden: hidden)
                try Task.checkCancellation()
                guard hidden == store.hiddenFolders, folder == store.scopeFolder, query == store.currentQuery, !store.config.localOnly else { throw CancellationError() }
                guard !eligible.isEmpty else { finish("Nothing to check in \(scope): every file there is already checked, private or a copy.", store); return }
                let alert = NSAlert()
                alert.messageText = "Send \(eligible.count.fileCountText) to \(provider)?"
                let costLine = config.aiProvider == .claude
                    ? (config.claudeDailyBudget > 0
                        ? String(format: "Uses your paid Claude account (daily limit $%.2f).", config.claudeDailyBudget)
                        : "Uses your paid Claude account (no daily limit set).")
                    : "Uses your Gemini keys (free keys are never charged). With a free key, Google may use what you send to improve its products, and people there may see it."
                alert.informativeText = "\(scope)\n\nEach file is sent as a small preview or its text, with its name, date, camera and place, names from Google Photos, and what you wrote about its folder. Previews can show faces and writing; masking of text is limited. Private files are never sent.\n\n\(costLine)"
                    + (excluded > 0 ? "\n\n\(excluded.fileCountText) left out: already checked, private or copies." : "")
                alert.addButton(withTitle: "Cancel")
                alert.addButton(withTitle: "Send to \(provider)")
                guard await alert.answer() == .alertSecondButtonReturn else { finish("Cancelled. Nothing sent.", store, .stopped); return }
                send(store: store, paths: eligible, force: paths != nil, describe: describe, config: config, provider: provider)
            } catch is CancellationError { finish("Cancelled. Nothing sent.", store, .stopped) }
            catch { finish("Could not prepare analysis: \(error)", store, .failed) }
        }
    }

    private func send(store: LibraryStore, paths: [String], force: Bool, describe: Bool, config: AppConfig, provider: String) {
        start("Checking \(paths.count.fileCountText) with \(provider)")
        let throttle = ProgressThrottle()
        networkJob = true
        let runner = self
        task = Task.detached(priority: .utility) {
            do {
                let db = try Database()
                var o = AIPipeline.Options()
                o.paths = paths; o.force = force; o.confirmedSelection = true; o.describe = describe
                let pipe = try AIPipeline(db: db, config: config)
                let p = try await pipe.run(o) { p in
                    let hasErr = p.lastError != nil
                    guard throttle.shouldEmit(force: hasErr || (p.total > 0 && p.done >= p.total)) else { return }
                    let doneCount = p.done, totalCount = p.total, toks = p.tokens, cur = p.current, lastErr = p.lastError
                    Task { @MainActor in
                        guard runner.running else { return }
                        runner.done = doneCount; runner.total = totalCount; runner.tokens = toks; runner.detail = cur
                        if let e = lastErr, runner.log.last?.hasSuffix(e) != true { runner.note("⚠︎ \(e)") }
                    }
                }
                var msg = p.total == 0 ? "Every file is already checked."
                    : "Checked \(p.done.formatted()) of \(p.total.fileCountText) with AI."
                if p.failed > 0 { msg += " \(p.failed) failed; see Activity & Recovery." }
                if let s = p.stoppedReason { msg += " Stopped: \(s)." }
                let finalMsg = msg
                await MainActor.run { runner.finish(finalMsg, store, p.stoppedReason != nil ? .stopped : (p.failed > 0 ? .attention : .complete)) }
            } catch is CancellationError {
                await MainActor.run { runner.finish("Stopped analysis.", store, .stopped) }
            } catch {
                let err = "\(error)"
                await MainActor.run { runner.finish("Analysis failed: \(err)", store, .failed) }
            }
        }
    }

    /// Any long library operation: runs `work` off the main thread with progress and Stop.
    /// `work` returns the line shown when it ends; throwing CancellationError reports "Stopped".
    func run(_ title: String, store: LibraryStore, _ work: @escaping @Sendable (JobContext) async throws -> String) {
        self.store = store
        guard !running else { store.lastError = "Another job is running. Wait for it to finish or stop it first."; return }
        start(title)
        let throttle = ProgressThrottle()
        let ctx = JobContext { done, total, detail in
            guard throttle.shouldEmit(force: total > 0 && done >= total) else { return }
            Task { @MainActor [weak self] in
                guard let self, self.running else { return }
                self.done = done; self.total = total
                if !detail.isEmpty { self.detail = detail }
            }
        }
        task = Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let msg = try await work(ctx)
                await MainActor.run { [weak self] in self?.finish(msg, store) }
            } catch is CancellationError {
                await MainActor.run { [weak self] in self?.finish("Stopped. \(title) was cancelled.", store, .stopped) }
            } catch {
                let err = "\(error)"
                await MainActor.run { [weak self] in self?.finish("\(title) failed: \(err)", store, .failed) }
            }
        }
    }

    /// Runs a background job that reports its own final outcome (`.complete` / `.attention` / `.stopped` / `.failed`)
    /// and any per-item warnings to surface in the job banner and log.
    func runWithOutcome(
        title: String,
        _ work: @escaping @Sendable (@escaping @Sendable (Int, Int, String) -> Void) async throws -> (message: String, outcome: JobOutcome, warnings: [String])
    ) {
        runWithOutcome(title: title, store: nil, work)
    }

    func runWithOutcome(
        title: String,
        store explicitStore: LibraryStore?,
        _ work: @escaping @Sendable (@escaping @Sendable (Int, Int, String) -> Void) async throws -> (message: String, outcome: JobOutcome, warnings: [String])
    ) {
        let targetStore = explicitStore ?? self.store
        if let explicitStore { self.store = explicitStore }
        guard !running else {
            targetStore?.lastError = "Another job is running. Wait for it to finish or stop it first."
            return
        }
        start(title)
        let throttle = ProgressThrottle()
        let reportProgress: @Sendable (Int, Int, String) -> Void = { [weak self] done, total, detail in
            guard throttle.shouldEmit(force: total > 0 && done >= total) else { return }
            Task { @MainActor [weak self] in
                guard let self, self.running else { return }
                self.done = done; self.total = total
                if !detail.isEmpty { self.detail = detail }
            }
        }
        task = Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let result = try await work(reportProgress)
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    self.scanWarnings = result.warnings
                    for w in result.warnings.prefix(50) { self.note(w) }
                    self.finish(result.message, targetStore, result.outcome)
                }
            } catch is CancellationError {
                await MainActor.run { [weak self] in self?.finish("Stopped. \(title) was cancelled.", targetStore, .stopped) }
            } catch {
                let err = "\(error)"
                await MainActor.run { [weak self] in self?.finish("\(title) failed: \(err)", targetStore, .failed) }
            }
        }
    }

    func cancel() {
        guard running, !cancelling else { return }
        cancelling = true
        task?.cancel()
        note("Stopping…")
    }

    private func start(_ t: String) {
        firstScan = false
        running = true; cancelling = false; title = t; done = 0; total = 0; detail = ""; tokens = 0
        outcome = .complete; retryFolders = []; scanWarnings = []; networkJob = false
        startedAt = Date()
        note(t)
    }

    private func finish(_ msg: String, _ store: LibraryStore?, _ status: Outcome = .complete) {
        outcome = status
        networkJob = false; firstScan = false
        running = false; cancelling = false; title = msg; detail = ""; startedAt = nil
        if !msg.isEmpty { note(msg) }
        (store ?? self.store)?.jobFinished()
        guard !msg.isEmpty else { return }
        let announcement: String
        switch status {
        case .complete:
            announcement = msg
        case .attention:
            announcement = msg.isEmpty ? "Finished with warnings." : "Needs attention. \(msg)"
        case .failed:
            announcement = msg.lowercased().contains("failed") ? msg : "Failed. \(msg)"
        case .stopped:
            announcement = (msg.lowercased().contains("stopped") || msg.lowercased().contains("cancelled")) ? msg : "Stopped. \(msg)"
        }
        VoiceOver.announce(announcement)
    }
}

/// Thread-safe ~10 Hz gate for background job progress updates.
private final class ProgressThrottle: @unchecked Sendable {
    private let lock = NSLock()
    private var last = Date.distantPast
    func shouldEmit(force: Bool = false) -> Bool {
        lock.lock(); defer { lock.unlock() }
        let now = Date()
        if force || now.timeIntervalSince(last) >= 0.1 {
            last = now
            return true
        }
        return false
    }
}
