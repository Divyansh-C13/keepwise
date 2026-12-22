import Foundation
import ImageIO
import UniformTypeIdentifiers

public struct UsageEvent: Sendable {
    public var account: String
    public var model: String
    public var tokens: Int
    public var error: Bool
    public var exhausted: Bool
    /// Claude only: token breakdown and cost, written to the `spend` table.
    public var claude: ClaudeClient.Usage? = nil
    public var usd: Double = 0
    /// Claude only: which of your keys was used (ClaudeKey.id).
    public var key: String? = nil
}

public enum ClaudeSetupError: Error, CustomStringConvertible {
    case noKey
    public var description: String {
        "No Claude API key saved yet. Open Keepwise Settings → AI Assistant to paste and save your key."
    }
}

/// Step 3: cloud analysis. Decision 1 answers ~10 calibrated questions per photo, then a Gemma/Gemini model
/// writes a description. Accounts are rotated by `QuotaManager`; overloaded models fall through `describeChain`.
public final class AIPipeline {
    public struct Options: Sendable {
        public var describe = true
        public var embed = false
        public var force = false
        public var limit: Int?
        public var paths: [String]?
        public var confirmedSelection = false
        /// Work from the other end of the queue, so a second run (another provider) can share the job.
        public var reverse = false
        /// Only files that have a decision but no description: ask again and keep the decision as it is.
        public var fillDescriptions = false
        public init() {}
    }

    public struct Progress: Sendable {
        public var total = 0
        public var done = 0
        /// Files another run checked while this one was going (counted in `done`).
        public var skipped = 0
        public var failed = 0
        public var tokens = 0
        /// Claude runs: US$ spent by this run.
        public var usd = 0.0
        public var current = ""
        public var lastError: String?
        public var stoppedReason: String?
    }

    public let db: Database
    public let config: AppConfig
    public let quota: QuotaManager
    let client = GeminiClient()
    let claude = ClaudeClient()
    private let caps = ModelCaps()

    public init(db: Database, config: AppConfig = .load()) throws {
        self.db = db
        self.config = config
        // Shared with other Keepwise processes (app + CLI + MCP) through the same SQLite file.
        self.quota = QuotaManager(config: config, usedToday: try db.quotaRows(day: QuotaDay.today), sharedDatabase: db.url)
    }

    public func run(_ options: Options, progress: @escaping @Sendable (Progress) -> Void = { _ in }) async throws -> Progress {
        guard !config.localOnly else { throw AppConfig.NetworkDisabled() }
        try AppConfig.requireNetwork()
        var recs: [MediaRecord]
        if let paths = options.paths {
            recs = try paths.compactMap { try db.record(path: $0) }
            if options.confirmedSelection {
                recs = recs.filter { Self.eligibleForCheck($0, recheck: options.force) }
            } else {
                recs = recs.filter { r in
                    r.kind.aiReadable && (options.force || !r.issues.contains { [.empty, .temporary].contains($0.kind) })
                }
            }
        } else {
            let kinds = MediaKind.allCases.filter(\.aiReadable).map { "'\($0.rawValue)'" }.joined(separator: ",")
            let pool = options.fillDescriptions
                ? "analyzed_at IS NOT NULL AND exact_dup_of IS NULL AND json_extract(record,'$.ai.decision') IS NOT NULL"
                    + " AND json_extract(record,'$.ai.description') IS NULL"
                : (options.force ? "exact_dup_of IS NULL" : "analyzed_at IS NULL AND exact_dup_of IS NULL")
            recs = try db.allRecords(where: pool
                                     + " AND kind IN (\(kinds)) AND " + Self.sendableSQL)
            // Leftovers are junk whatever they say: don't spend quota on them.
            recs = recs.filter { r in !r.issues.contains { [.empty, .temporary].contains($0.kind) } }
        }
        // Never sent: sensitive files (secrets, other people's data), files gone from disk, files Keepwise moved away.
        // The folders you keep away from AI are read from their own table, so a new choice counts at once.
        let notes = try db.folderNotes()
        recs = recs.filter { Self.maySend($0) && !notes.aiOff($0.folder) }
        if options.reverse { recs.reverse() }
        if let l = options.limit { recs = Array(recs.prefix(l)) }
        // Re-analysing may replace earlier Gemini results, so keep a copy first.
        if recs.contains(where: { $0.ai != nil }) { _ = try? db.backup(reason: "before-reanalyse") }
        var p = Progress(total: recs.count)
        progress(p)
        var budget: ClaudeBudget?, pool: ClaudeKeyPool?
        if config.aiProvider == .claude {
            let keys = config.readyClaudeKeys()
            guard !keys.isEmpty else { throw ClaudeSetupError.noKey }
            pool = ClaudeKeyPool(keys: keys, spentToday: (try? db.claudeSpentToday()) ?? [:], share: config.claudeShareKeys)
            budget = ClaudeBudget(limit: config.claudeDailyBudget,
                                  spentToday: (try? db.spendUSD(day: QuotaDay.today, provider: "claude")) ?? 0)
        } else {
            guard !(await quota.accountIDs.isEmpty) else { throw QuotaError.noAccounts }
        }

        let cfg = config, client = client, quota = quota, caps = caps, claude = claude
        let width = config.aiProvider == .claude ? config.claudeConcurrency : config.concurrency
        try await withThrowingTaskGroup(of: (MediaRecord, [UsageEvent], String?).self) { group in
            var it = recs.makeIterator()
            let db = db
            func addNext() -> Bool {
                guard var r = it.next() else { return false }
                // Another run (the app, or a second CLI run on the other provider) may have checked it since we
                // listed it: skip it rather than pay for it twice.
                while !options.force && r.ai == nil, let now = try? db.record(path: r.path), now.ai != nil {
                    p.done += 1; p.skipped += 1
                    guard let next = it.next() else { progress(p); return false }
                    r = next
                }
                // Told to keep a folder away from AI while this runs: its files are left out from here on.
                while let now = try? db.folderNotes(), now.aiOff(r.folder) {
                    p.done += 1; p.skipped += 1
                    guard let next = it.next() else { progress(p); return false }
                    r = next
                }
                if let budget, let pool {
                    group.addTask { await Self.analyzeClaude(r, options: options, config: cfg, client: claude, budget: budget, pool: pool) }
                } else {
                    group.addTask { await Self.analyze(r, options: options, config: cfg, client: client, quota: quota, caps: caps) }
                }
                return true
            }
            for _ in 0..<width { if !addNext() { break } }
            var stopping = false
            while let (rec, usage, fatal) = try await group.next() {
                // Only a successful decision is stored; a failure leaves the earlier result (or none) untouched and
                // is noted in the record's errors, so the file stays in the not-analysed pool.
                // A clean stop (e.g. Local Only turned on mid-run) writes no per-file errors.
                let outcome = Self.outcome(rec)
                switch outcome {
                case .analysed(let new) where options.fillDescriptions:
                    if let d = new.description {
                        try db.modify(rec.path) { cur in
                            cur.ai = Self.fillingDescription(cur.ai, from: new, description: d)
                            cur.errors = Self.clearingAINotes(cur.errors)
                        }
                    }
                case .analysed(let new):
                    try db.modify(rec.path) { cur in
                        cur.ai = Self.merge(previous: cur.ai, new: new)
                        cur.errors = Self.clearingAINotes(cur.errors)
                    }
                case .failed(let errs):
                    if !usage.isEmpty {
                        try db.modify(rec.path) { cur in cur.errors = Self.noting(errs, in: cur.errors) }
                    }
                case .stopped:
                    break
                }
                for (path, v) in EmbeddingInbox.shared.drain() { try db.saveEmbedding(path: path, model: cfg.embeddingModel, vector: v) }
                for u in usage {
                    try db.addUsage(day: QuotaDay.today, account: u.account, model: u.model, requests: 1,
                                    tokens: u.tokens, error: u.error, exhausted: u.exhausted)
                    if let c = u.claude {
                        try db.addSpend(day: QuotaDay.today, provider: "claude", model: u.model, input: c.input, output: c.output,
                                        cacheRead: c.cacheRead, cacheWrite: c.cacheWrite, usd: u.usd, key: u.key)
                        p.usd += u.usd
                    } else if let key = u.key {
                        try db.addClaudeError(day: QuotaDay.today, key: key, model: u.model)
                    }
                    p.tokens += u.tokens
                }
                switch outcome {
                case .stopped:
                    break
                case .failed(let errs):
                    p.done += 1; p.failed += 1; p.lastError = errs.last
                case .analysed(let a):
                    p.done += 1
                    if !a.errors.isEmpty { p.failed += 1; p.lastError = a.errors.last }
                }
                p.current = rec.filename
                progress(p)
                if let fatal, !stopping {
                    // Decision quota gone on every account (or no keys): stop queueing, drain completed results so spend is recorded.
                    stopping = true
                    p.stoppedReason = fatal; progress(p)
                    group.cancelAll()
                }
                if Task.isCancelled, !stopping {
                    stopping = true
                    p.stoppedReason = "cancelled"
                    group.cancelAll()
                }
                if !stopping { _ = addNext() }
            }
        }
        // Protection and verdicts depend on tags that may have changed while we waited for Google.
        try Rules.reapply(db: db, config: config, paths: recs.map(\.path))
        // New AI results also go to the folders that keep a journal on the drive.
        _ = try? DriveJournal.sync(db: db)
        return p
    }

    // MARK: per file

    static func analyze(_ input: MediaRecord, options: Options, config: AppConfig, client: GeminiClient,
                        quota: QuotaManager, caps: ModelCaps) async -> (MediaRecord, [UsageEvent], String?) {
        var r = input
        var ai = AIResult()
        var usage: [UsageEvent] = []
        var fatal: String?
        do { try AppConfig.requireNetwork() } catch {
            r.ai = Self.stopped()
            return (r, usage, error.localizedDescription)
        }
        let isFile = !r.kind.isVisualMedia
        let jpeg = await jpegForModel(r, maxPixel: isFile ? 1024 : config.imageMaxPixel)
        if jpeg == nil && (!isFile || (r.content?.excerpt ?? "").isEmpty) {
            // An unreadable photo may just be offline (SMB): a failure, retried next time. A file with no text and no
            // preview never changes, so it is settled as Review.
            if !isFile { r.ai = Self.failure(["could not prepare image"]); return (r, usage, nil) }
            ai.errors.append("nothing readable in this file"); ai.verdict = .review
            r.ai = ai; return (r, usage, nil)
        }

        // 1. Decisions
        let questions = isFile ? Prompts.fileQuestions : Prompts.decisionQuestions
        let ctx = isFile ? Prompts.fileContext(for: r) : Prompts.context(for: r)
        var attempts = 0
        while attempts < 4 {
            if Task.isCancelled { break }
            attempts += 1
            let reservation: QuotaManager.Reservation
            do { reservation = try await quota.acquireReservation(model: config.decisionModel, estimatedTokens: 1_100) }
            catch is CancellationError { break }
            catch { ai.errors.append("decision: \(error)"); if case QuotaError.dailyExhausted = error { fatal = "\(error)" }
                    if case QuotaError.noAccounts = error { fatal = "\(error)" }
                    if case QuotaError.authFailed = error { fatal = "\(error)" }; break }
            let account = reservation.account
            guard let key = KeyStore.key(for: account) else { ai.errors.append("decision: no API key for \(account)"); break }
            do {
                let resp = try await client.decide(model: config.decisionModel, key: key, jpeg: jpeg, context: ctx, questions: questions)
                await quota.report(reservation, tokens: resp.tokens)
                usage.append(.init(account: account, model: config.decisionModel, tokens: resp.tokens, error: false, exhausted: false))
                let d = parseDecision(resp)
                if d.keep == nil && d.category == nil { ai.errors.append("decision: unparseable response"); break }
                ai.decision = d
                ai.tokens += resp.tokens
                ai.provenance.append("decision: \(config.decisionModel)@\(account)")
                break
            } catch let e as AppConfig.NetworkDisabled {
                r.ai = Self.stopped()
                return (r, usage, e.description)
            } catch let e as GeminiError {
                let (retry, exhausted) = await handle(e, account: account, model: config.decisionModel, quota: quota)
                usage.append(.init(account: account, model: config.decisionModel, tokens: 0, error: true, exhausted: exhausted))
                if !retry || attempts >= 4 { ai.errors.append("decision: \(e)"); break }
            } catch { ai.errors.append("decision: \(error)"); break }
        }
        // No decision: nothing about this file is stored except the error (see `outcome`).
        if ai.decision == nil {
            if ai.errors.isEmpty { ai.errors.append("decision: no answer") }
            r.ai = Self.failure(ai.errors); return (r, usage, fatal)
        }

        // 2. Description (skip obvious junk to save quota)
        let obviousJunk = (ai.decision?.keep ?? 1) < 0.1 && (ai.decision?.accidental ?? 0) > 0.8
        if options.describe && !obviousJunk {
            let prompt = isFile ? Prompts.fileDescribePrompt(for: r) : Prompts.describePrompt(for: r)
            describe: for model in config.describeChain {
                if Task.isCancelled { break describe }
                guard await quota.isUsable(model: model) else { continue }
                for _ in 0..<3 {
                    if Task.isCancelled { break describe }
                    let reservation: QuotaManager.Reservation
                    do { reservation = try await quota.acquireReservation(model: model, estimatedTokens: 1_000, maxWait: 30) }
                    catch is CancellationError { break describe }
                    catch { continue describe }   // busy or exhausted on all accounts → next model
                    let account = reservation.account
                    guard let key = KeyStore.key(for: account) else { continue describe }
                    let gc = await caps.generationConfig(for: model)
                    do {
                        let resp = try await client.generate(model: model, key: key, jpeg: jpeg, prompt: prompt, generationConfig: gc)
                        await quota.report(reservation, tokens: resp.inputTokens)
                        usage.append(.init(account: account, model: model, tokens: resp.inputTokens, error: false, exhausted: false))
                        ai.tokens += resp.tokens
                        if let data = extractJSONObject(resp.text), let d = DescriptionResult.lenient(data) {
                            ai.description = d
                            ai.provenance.append("description: \(model)@\(account)")
                            break describe
                        }
                        DebugLog.write("unparseable \(model) for \(r.filename): \(resp.text.prefix(2000))")
                        continue describe
                    } catch let e as AppConfig.NetworkDisabled {
                        fatal = e.description
                        break describe
                    } catch let e as GeminiError {
                        if case .badRequest(let m) = e, await caps.downgrade(model: model, message: m) { continue }
                        let (_, exhausted) = await handle(e, account: account, model: model, quota: quota)
                        usage.append(.init(account: account, model: model, tokens: 0, error: true, exhausted: exhausted))
                        if case .overloaded = e { continue describe }
                        if case .blocked = e { ai.errors.append("description: \(e)"); break describe }
                    } catch { continue describe }
                }
            }
            if ai.description == nil, fatal == nil { ai.errors.append("description: no model available right now") }
        }

        // 3. Optional embedding of the image for "find similar / search by meaning"
        if options.embed, fatal == nil, let jpeg, await quota.isUsable(model: config.embeddingModel),
           let account = try? await quota.acquire(model: config.embeddingModel, estimatedTokens: 300, maxWait: 20),
           let key = KeyStore.key(for: account) {
            do {
                let v = try await client.embed(model: config.embeddingModel, key: key, jpeg: jpeg, text: nil)
                usage.append(.init(account: account, model: config.embeddingModel, tokens: 300, error: false, exhausted: false))
                ai.hasEmbedding = true
                EmbeddingInbox.shared.put(r.path, v)
            } catch let e as AppConfig.NetworkDisabled {
                fatal = e.description
            } catch {}
        }

        let (v, why) = Self.verdict(r, ai.decision, config: config)
        ai.verdict = v; ai.verdictReasons = why
        r.ai = ai
        return (r, usage, fatal)
    }

    // MARK: Claude

    /// One Claude request per file: decision and description together (the image is sent once). Retries rate
    /// limits and overloads; stops the run on a bad key, no credit, an unknown model or the daily budget.
    package static func analyzeClaude(_ input: MediaRecord, options: Options, config: AppConfig, client: ClaudeClient,
                              budget: ClaudeBudget, pool: ClaudeKeyPool) async -> (MediaRecord, [UsageEvent], String?) {
        var r = input
        var ai = AIResult()
        var usage: [UsageEvent] = []
        var fatal: String?
        do { try AppConfig.requireNetwork() } catch {
            r.ai = Self.stopped()
            return (r, usage, error.localizedDescription)
        }
        let isFile = !r.kind.isVisualMedia
        let jpeg = await jpegForModel(r, maxPixel: isFile ? 1024 : config.imageMaxPixel)
        if jpeg == nil && (!isFile || (r.content?.excerpt ?? "").isEmpty) {
            if !isFile { r.ai = Self.failure(["could not prepare image"]); return (r, usage, nil) }
            ai.errors.append("nothing readable in this file"); ai.verdict = .review
            r.ai = ai; return (r, usage, nil)
        }
        let model = config.claudeModel
        let ctx = isFile ? Prompts.fileContext(for: r) : Prompts.context(for: r)
        var hints: [String] = []
        if !isFile {
            if let ppl = r.takeout?.people, !ppl.isEmpty { hints.append("Tagged people count: \(ppl.count)") }
            if !r.vision.text.isEmpty {
                hints.append("Text read on device (may be imperfect): \(Redactor.redact(String(r.vision.text.prefix(1200))).prefix(300))")
            }
        }
        let estPerCall = ClaudeModels.cost(model: model, input: 1600, output: options.describe ? 450 : 200, cacheRead: 0, cacheWrite: 0)
        // Waits and retries count against `attempts`; moving on to another key doesn't, but `sends` caps the lot.
        var attempts = 0, sends = 0
        attempt: while attempts < 4, sends < 12 {
            if Task.isCancelled { break attempt }
            guard await budget.reserve(estPerCall) else {
                let m = String(format: "Claude daily budget of $%.2f reached (change it in Settings)", config.claudeDailyBudget)
                fatal = m; ai.errors.append("decision: \(m)"); break
            }
            let lease: ClaudeKeyPool.Lease
            switch await pool.lease(estimate: estPerCall) {
            case .use(let l): lease = l
            case .wait(let seconds):
                await budget.settle(reserved: estPerCall, actual: 0)
                attempts += 1
                if attempts >= 4 { ai.errors.append("decision: Claude is rate limited on every key"); break attempt }
                do { try await Task.sleep(for: .seconds(min(seconds, 60))) } catch { break attempt }
                continue attempt
            case .none(let why):
                await budget.settle(reserved: estPerCall, actual: 0)
                fatal = why; ai.errors.append("decision: \(why)"); break attempt
            }
            sends += 1
            /// Money and usage for this request, whatever came of it.
            func close(_ used: ClaudeClient.Usage?, model used_model: String, error: Bool) async {
                let usd = used.map { ClaudeModels.cost(model: used_model, $0) } ?? 0
                await budget.settle(reserved: estPerCall, actual: usd)
                await pool.settle(lease, actual: usd)
                usage.append(.init(account: "claude", model: used_model, tokens: used?.total ?? 0, error: error, exhausted: false,
                                   claude: used, usd: usd, key: lease.id))
            }
            do {
                let res = try await client.analyze(model: model, key: lease.secret, effort: config.claudeEffort, jpeg: jpeg, isFile: isFile,
                                                   context: ctx, describe: options.describe, describeHints: hints.joined(separator: "\n"))
                await close(res.usage, model: res.model, error: false)
                let d = parseDecision(GeminiClient.DecisionResponse(["answers": res.answers,
                                                                     "usage": ["total_tokens": res.usage.total]]))
                if d.keep == nil && d.category == nil { ai.errors.append("decision: unparseable Claude response"); break }
                ai.decision = d
                ai.tokens += res.usage.total
                ai.provenance.append("decision: \(res.model)@claude")
                if options.describe {
                    if let dd = res.description, let desc = DescriptionResult.lenient(dd) {
                        ai.description = desc
                        ai.provenance.append("description: \(res.model)@claude")
                    } else { ai.errors.append("description: Claude gave none") }
                }
                break
            } catch let e as AppConfig.NetworkDisabled {
                await budget.settle(reserved: estPerCall, actual: 0)
                await pool.settle(lease, actual: 0)
                r.ai = Self.stopped()
                return (r, usage, e.description)
            } catch let e as ClaudeClient.Unusable {
                await close(e.usage, model: e.model, error: true)
                attempts += 1
                if e.retry, attempts < 3 { continue attempt }
                ai.errors.append("decision: \(e.reason)"); break attempt
            } catch let e as GeminiError {
                await close(nil, model: model, error: true)
                switch e {
                case .rateLimited(_, perDay: true, let m), .auth(let m):
                    // This key is finished for now. Another one may carry on: lease() says so, or explains why not.
                    await pool.stop(lease.id, reason: m)
                    continue attempt
                case .rateLimited(let after, _, _):
                    await pool.rest(lease.id, seconds: min(after ?? 15, 3600))
                    continue attempt
                case .overloaded, .transport:
                    attempts += 1
                    if attempts >= 4 { ai.errors.append("decision: \(e)"); break attempt }
                    do { try await Task.sleep(for: .seconds(attempts * 4)) } catch { break attempt }
                    continue attempt
                case .badRequest(let m) where m.contains("not_found_error"):
                    fatal = "Claude model \(model): \(m)"; ai.errors.append("decision: \(m)"); break attempt
                default:
                    ai.errors.append("decision: \(e)"); break attempt
                }
            } catch is CancellationError {
                await budget.settle(reserved: estPerCall, actual: 0)
                await pool.settle(lease, actual: 0)
                break attempt
            } catch {
                await budget.settle(reserved: estPerCall, actual: 0)
                await pool.settle(lease, actual: 0)
                ai.errors.append("decision: \(error)"); break
            }
        }
        if ai.decision == nil {
            if ai.errors.isEmpty { ai.errors.append("decision: no answer") }
            r.ai = Self.failure(ai.errors); return (r, usage, fatal)
        }
        let (v, why) = Self.verdict(r, ai.decision, config: config)
        ai.verdict = v; ai.verdictReasons = why
        r.ai = ai
        return (r, usage, fatal)
    }

    /// Returns (should retry, exhausted for the day).
    static func handle(_ e: GeminiError, account: String, model: String, quota: QuotaManager) async -> (Bool, Bool) {
        switch e {
        case .rateLimited(let retry, let perDay, _):
            await quota.penalize(account: account, model: model, perDay ? .dailyExhausted : .retryAfter(retry ?? 20))
            return (true, perDay)
        case .overloaded:
            await quota.penalize(account: account, model: model, .overloaded); return (true, false)
        case .transport:
            await quota.penalize(account: account, model: model, .retryAfter(5)); return (true, false)
        case .auth:
            // Bad or revoked key: disable this account in memory for this run without marking daily quota exhausted in SQLite.
            await quota.penalize(account: account, model: model, .disabled); return (true, false)
        default: return (false, false)
        }
    }

    // MARK: success / failure bookkeeping

    /// SQL for rows that may go to AI at all.
    public static let sendableSQL = "(sensitive IS NULL OR sensitive=0) AND (missing IS NULL OR missing=0) AND moved_to IS NULL"
        + " AND json_extract(record, '$.aiOff') IS NULL"
        + " AND (unit IS NULL OR unit='package') AND sha256 NOT LIKE 'cloud:%'"
        + " AND (kind != 'text' OR lower(json_extract(record, '$.ext')) IN (" + SecretScan.proseTextExts.sorted().map { "'\($0)'" }.joined(separator: ",") + "))"

    /// SQL equivalent of `eligibleForCheck(_:recheck:)` so UI/CLI counts don't decode every JSON record.
    public static func eligibleSQL(recheck: Bool) -> String {
        let kinds = MediaKind.allCases.filter(\.aiReadable).map { "'\($0.rawValue)'" }.joined(separator: ",")
        let base = "\(sendableSQL) AND kind IN (\(kinds)) AND COALESCE(json_extract(record, '$.content.locked'), 0) != 1"
        if recheck { return base }
        return "\(base) AND analyzed_at IS NULL AND exact_dup_of IS NULL AND (issues IS NULL OR ((','||issues||',') NOT LIKE '%,empty,%' AND (','||issues||',') NOT LIKE '%,temporary,%'))"
    }

    /// Never sent: sensitive files, folders you keep away from AI, files gone or moved, folder units (except document packages), online-only
    /// placeholders (reading them would download them) and password-locked PDFs.
    public static func eligibleForCheck(_ r: MediaRecord, recheck: Bool) -> Bool {
        maySend(r) && r.kind.aiReadable && (recheck || (r.ai == nil && r.exactDuplicateOf == nil
            && !r.issues.contains { [.empty, .temporary].contains($0.kind) }))
    }

    static func maySend(_ r: MediaRecord) -> Bool {
        r.sensitive != true && r.aiOff != true && r.missing != true && r.movedTo == nil && (r.unit == nil || r.unit == "package")
            && !r.sha256.hasPrefix("cloud:") && r.content?.locked != true
            && (r.kind != .text || SecretScan.proseTextExts.contains(r.ext))   // code, config, logs, data: sorted on this Mac
            && SecretScan.reason(for: r) == nil                                  // today's privacy rules, even for old rows
    }

    enum Outcome { case analysed(AIResult), failed([String]), stopped }

    /// Marker put in `verdictReasons` of a throw-away AIResult that carries only a failure back to the main loop.
    // Stored in libraries: the values keep the app's old name so existing rows still read correctly.
    static let failureMarker = "__photosense_failed__"
    static let stoppedMarker = "__photosense_stopped__"

    static func failure(_ errors: [String]) -> AIResult {
        var a = AIResult(); a.errors = errors; a.verdictReasons = [failureMarker]; return a
    }

    static func stopped() -> AIResult {
        var a = AIResult(); a.verdictReasons = [stoppedMarker]; return a
    }

    static func outcome(_ r: MediaRecord) -> Outcome {
        guard let a = r.ai else { return .failed(["no result"]) }
        if a.verdictReasons == [stoppedMarker] { return .stopped }
        if a.verdictReasons == [failureMarker] { return .failed(a.errors) }
        return .analysed(a)
    }

    /// A new successful analysis replaces the old one, but a description that failed this time keeps the earlier one.
    static func merge(previous: AIResult?, new: AIResult) -> AIResult {
        var out = new
        if out.description == nil, let old = previous?.description {
            out.description = old
            out.provenance += (previous?.provenance ?? []).filter { $0.hasPrefix("description:") }
        }
        if !out.hasEmbedding, previous?.hasEmbedding == true { out.hasEmbedding = true }
        return out
    }

    /// Fill-descriptions mode: the earlier decision and verdict stay; only the description (and its provenance) is added.
    public static func fillingDescription(_ previous: AIResult?, from new: AIResult, description: DescriptionResult) -> AIResult {
        guard var out = previous else { return new }
        out.description = description
        out.provenance.removeAll { $0.hasPrefix("description:") }
        out.provenance += new.provenance.filter { $0.hasPrefix("description:") }
        out.errors.removeAll { $0.hasPrefix("description:") }
        out.tokens += new.tokens
        return out
    }

    /// A successful AI check makes earlier "ai: …" notes (rate limits, retries) stale: drop them, keep the rest.
    public static func clearingAINotes(_ errors: [String]) -> [String] {
        errors.filter { !$0.hasPrefix("ai: ") }
    }

    /// Adds errors to a record's list without repeats, keeping the newest 20.
    static func noting(_ new: [String], in existing: [String]) -> [String] {
        var out = existing
        for e in new {
            let line = "ai: " + e
            out.removeAll { $0 == line }
            out.append(line)
        }
        return Array(out.suffix(20))
    }

    static func parseDecision(_ resp: GeminiClient.DecisionResponse) -> DecisionSummary {
        func noul(_ k: String) -> Double? { resp.answers[k]?["noul"] as? Double }
        var d = DecisionSummary()
        d.keep = noul("keep"); d.forwarded = noul("forwarded"); d.screenshot = noul("screenshot")
        d.importantDocument = noul("important_document"); d.accidental = noul("accidental"); d.peoplePresent = noul("people_present")
        d.category = resp.answers["category"]?["choice"] as? String
        d.categoryProbabilities = (resp.answers["category"]?["probabilities"] as? [String: Double])?
            .filter { $0.value >= 0.02 }.mapValues { ($0 * 1000).rounded() / 1000 } ?? [:]
        d.quality = resp.answers["quality"]?["score"] as? Double
        d.event = resp.answers["event"]?["choice"] as? String
        d.setting = resp.answers["setting"]?["choice"] as? String
        d.personal = noul("personal"); d.outdated = noul("outdated")
        d.inputTokens = resp.tokens
        return d
    }

    /// Kept for callers; the logic lives in Rules so it can re-run without API calls.
    public static func verdict(_ r: MediaRecord, _ d: DecisionSummary?, config: AppConfig) -> (Verdict, [String]) {
        var probe = r
        if probe.ai == nil { probe.ai = AIResult() }
        probe.ai?.decision = d
        let prot = Rules.protection(probe, config.protection)
        probe.protectedBy = prot.isEmpty ? nil : prot
        return Rules.verdict(probe, config: config)
    }

    /// JPEG (≤ maxPixel) for upload: photo thumbnail or a video keyframe.
    static func jpegForModel(_ r: MediaRecord, maxPixel: Int) async -> Data? {
        let url = URL(fileURLWithPath: r.path)
        let image: CGImage?
        switch r.kind {
        case .video: image = await VideoMetadata.read(url, keyframeMaxPixel: maxPixel).keyframe
        case .photo: image = ImageMetadata.thumbnail(url, maxPixel: maxPixel)
        case .text: image = nil   // the text itself is sent
        default: image = await FileReader.preview(url, maxPixel: maxPixel)
        }
        guard let image else { return nil }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        return CGImageDestinationFinalize(dest) ? out as Data : nil
    }
}

/// Remembers which generation settings each model accepts (Gemma rejects some Gemini-only options).
actor ModelCaps {
    private var noSchema: Set<String> = []
    private var noJSONMode: Set<String> = []
    private var noThinking: Set<String> = []

    func generationConfig(for model: String) -> [String: Any] {
        var gc: [String: Any] = ["temperature": 0.2, "maxOutputTokens": 1200]
        let isGemma = model.hasPrefix("gemma")
        if !noJSONMode.contains(model) { gc["responseMimeType"] = "application/json" }
        if !isGemma && !noSchema.contains(model) && !noJSONMode.contains(model) { gc["responseSchema"] = Prompts.describeSchema }
        if !isGemma { gc["mediaResolution"] = "MEDIA_RESOLUTION_LOW" }
        if isGemma && !noThinking.contains(model) { gc["thinkingConfig"] = ["thinkingLevel": "minimal"] }
        return gc
    }

    /// Drop the option the API complained about. Returns true if a retry makes sense.
    func downgrade(model: String, message: String) -> Bool {
        let m = message.lowercased()
        if m.contains("think"), !noThinking.contains(model) { noThinking.insert(model); return true }
        if m.contains("schema"), !noSchema.contains(model) { noSchema.insert(model); return true }
        if (m.contains("json") || m.contains("mime")), !noJSONMode.contains(model) { noJSONMode.insert(model); return true }
        return false
    }
}

/// Embeddings are written by the pipeline's main loop (SQLite isn't shared across tasks).
public final class EmbeddingInbox: @unchecked Sendable {
    public static let shared = EmbeddingInbox()
    private let lock = NSLock()
    private var items: [(String, [Float])] = []
    func put(_ p: String, _ v: [Float]) { lock.lock(); items.append((p, v)); lock.unlock() }
    public func drain() -> [(String, [Float])] { lock.lock(); defer { items = []; lock.unlock() }; return items }
}

/// Appends redacted diagnostic lines to ~/Library/Application Support/Keepwise/debug.log (capped at 2 MB, 0600).
public enum DebugLog {
    static let lock = NSLock()
    static let maxBytes: UInt64 = 2 << 20
    public static var url: URL { Keepwise.supportDirectory.appendingPathComponent("debug.log") }
    public static func write(_ s: String) {
        lock.lock(); defer { lock.unlock() }
        let fm = FileManager.default
        if let size = (try? fm.attributesOfItem(atPath: url.path))?[.size] as? UInt64, size >= maxBytes {
            let rotated = url.deletingLastPathComponent().appendingPathComponent("debug.prev.log")
            try? fm.removeItem(at: rotated)
            try? fm.moveItem(at: url, to: rotated)
        }
        let line = "\(ISO8601DateFormatter().string(from: Date())) \(Redactor.redact(s))\n"
        if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close() }
        else {
            try? Data(line.utf8).write(to: url)
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        }
    }
}
