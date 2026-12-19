import Foundation

/// Free-tier daily quotas reset at midnight Pacific time.
public enum QuotaDay {
    private static let lock = NSLock()
    static let fmt: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "America/Los_Angeles"); f.dateFormat = "yyyy-MM-dd"; return f
    }()
    public static var today: String { day(Date()) }
    public static func day(_ d: Date) -> String {
        lock.lock(); defer { lock.unlock() }
        return fmt.string(from: d)
    }
    /// When a Pacific quota day starts, as a moment in time.
    public static func start(of day: String) -> Date? {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "America/Los_Angeles") ?? .gmt
        let p = day.split(separator: "-").compactMap { Int($0) }
        guard p.count == 3 else { return nil }
        return cal.date(from: DateComponents(year: p[0], month: p[1], day: p[2]))
    }
    /// A quota day in this Mac's own time, e.g. "15 Dec 1:30 PM – 16 Dec 1:30 PM".
    public static func localSpan(_ day: String) -> String {
        guard let a = start(of: day) else { return day }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "America/Los_Angeles") ?? .gmt
        let b = cal.date(byAdding: .day, value: 1, to: a) ?? a.addingTimeInterval(86400)
        let f = DateFormatter(); f.dateFormat = "d MMM h:mm a"
        return "\(f.string(from: a)) – \(f.string(from: b))"
    }
    /// When the current quota day started (the last reset), in this Mac's time.
    public static var lastReset: Date { start(of: today) ?? Date() }
    public static var nextReset: Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "America/Los_Angeles") ?? .gmt
        return cal.nextDate(after: Date(), matching: DateComponents(hour: 0, minute: 0), matchingPolicy: .nextTime) ?? Date().addingTimeInterval(86400)
    }
}

public enum QuotaError: Error, CustomStringConvertible {
    case noAccounts
    case authFailed
    case dailyExhausted(String)
    case waitTooLong(String, TimeInterval)
    public var description: String {
        switch self {
        case .noAccounts: "No account with a key in the Keychain"
        case .authFailed: "API key was rejected on every enabled account — check your key in Settings"
        case .dailyExhausted(let m): "Daily quota used up on every account for \(m)"
        case .waitTooLong(let m, let s): "\(m) is busy on every account (next slot in \(Int(s)) s)"
        }
    }
}

/// Tracks per-account, per-model RPM / TPM / RPD and hands out the least-used account that has room.
/// Limits apply per Cloud project, and each account has its own project, so capacity adds up across accounts.
public actor QuotaManager {
    public struct Slot: Sendable {
        public var account: String
        public var model: String
        public var requestsToday: Int
        public var tokensToday: Int
        public var requestsLastMinute: Int
        public var tokensLastMinute: Int
        public var limit: ModelLimit
        public var coolingDownFor: TimeInterval
        public var exhausted: Bool
    }

    public struct Reservation: Sendable {
        public let account: String
        public let model: String
        let tokenId: UUID
        let sharedRowId: Int64?
    }

    struct WindowEntry {
        var at: Date
        var tokens: Int
        var tokenId: UUID
        var reported: Bool = false
    }

    struct State {
        var window: [WindowEntry] = []
        var dayRequests = 0
        var dayTokens = 0
        var cooldownUntil = Date.distantPast
        var exhaustedDay: String?
    }

    private let config: AppConfig
    private let accounts: [String]
    private var state: [String: State] = [:]
    private var day = QuotaDay.today
    /// Accounts whose key was rejected (invalid/revoked): not used again by this manager.
    private var disabled: Set<String> = []
    /// Own connection to the library file, so the app, CLI and MCP server share one per-minute budget.
    private let shared: SharedMinuteLog?
    /// Pending shared-log row ids per key (FIFO fallback for callers using report(account:model:tokens:)).
    private var pendingRows: [String: [Int64]] = [:]

    /// `usedToday`: rows from the quota table so restarts don't forget today's usage.
    /// `sharedDatabase`: the library file; requests are then also counted across processes (`quota_minute` table).
    public init(config: AppConfig, usedToday: [[String: Any]] = [], sharedDatabase: URL? = nil) {
        self.config = config
        self.shared = sharedDatabase.flatMap { SharedMinuteLog(url: $0) }
        self.accounts = config.accounts.filter { $0.enabled && KeyStore.key(for: $0.id) != nil }.map(\.id)
        for row in usedToday {
            guard let a = row["account"] as? String, let m = row["model"] as? String else { continue }
            var s = State()
            s.dayRequests = Int(row["requests"] as? Int64 ?? 0)
            s.dayTokens = Int(row["tokens"] as? Int64 ?? 0)
            if (row["exhausted"] as? Int64 ?? 0) != 0 { s.exhaustedDay = day }
            state["\(a)|\(m)"] = s
        }
    }

    public var accountIDs: [String] { accounts }

    private func rollDay() {
        let t = QuotaDay.today
        if t != day { day = t; for k in state.keys { state[k]!.dayRequests = 0; state[k]!.dayTokens = 0; state[k]!.exhaustedDay = nil } }
    }

    private func pruned(_ k: String, now: Date) -> State {
        var s = state[k] ?? State()
        s.window.removeAll { now.timeIntervalSince($0.at) >= 60 }
        state[k] = s
        return s
    }

    /// Waits (up to `maxWait`) for a slot and reserves it. Returns the account to use.
    public func acquire(model: String, estimatedTokens: Int, maxWait: TimeInterval = 90) async throws -> String {
        try await acquireReservation(model: model, estimatedTokens: estimatedTokens, maxWait: maxWait).account
    }

    /// Waits (up to `maxWait`) for a slot and returns a per-request reservation token for exact token reporting.
    public func acquireReservation(model: String, estimatedTokens: Int, maxWait: TimeInterval = 90) async throws -> Reservation {
        guard !accounts.isEmpty else { throw QuotaError.noAccounts }
        guard let lim = config.limit(model) else {
            return Reservation(account: accounts[0], model: model, tokenId: UUID(), sharedRowId: nil)
        }
        let deadline = Date().addingTimeInterval(maxWait)
        while true {
            rollDay()
            let now = Date()
            if accounts.allSatisfy({ disabled.contains($0) }) { throw QuotaError.authFailed }
            var best: (String, Double)?
            var soonest: TimeInterval = .infinity
            var allExhausted = true
            // Choose and reserve inside one write transaction on the shared log, so two processes can't both take
            // the last slot of a minute.
            var picked: String?
            var useLocal = shared == nil
            if let shared {
                let r = shared.reserve(model: model, tokens: estimatedTokens, day: day, now: now) { usage in
                    for a in accounts {
                        let k = "\(a)|\(model)"
                        let s = pruned(k, now: now)
                        let u = usage[a]
                        let dayReqs = max(s.dayRequests, u?.dayRequests ?? 0)
                        if disabled.contains(a) || s.exhaustedDay == day || u?.exhausted == true || dayReqs >= lim.rpd { continue }
                        allExhausted = false
                        if s.cooldownUntil > now { soonest = min(soonest, s.cooldownUntil.timeIntervalSince(now)); continue }
                        let reqs = max(s.window.count, u?.minuteRequests ?? 0)
                        let toks = max(s.window.reduce(0) { $0 + $1.tokens }, u?.minuteTokens ?? 0)
                        if reqs >= lim.rpm || toks + estimatedTokens > lim.tpm {
                            if let oldest = [s.window.first?.at, u?.oldest].compactMap({ $0 }).min() {
                                soonest = min(soonest, 60 - now.timeIntervalSince(oldest) + 0.05)
                            }
                            continue
                        }
                        let load = Double(dayReqs) / Double(max(1, lim.rpd)) + Double(reqs) / Double(max(1, lim.rpm))
                        if best == nil || load < best!.1 { best = (a, load) }
                    }
                    return best?.0
                }
                switch r {
                case .picked(let a): picked = a
                case .none: break
                case .unavailable: useLocal = true
                }
            }
            if useLocal {
                // No shared log (or it failed): pick from this process's own counters.
                best = nil; soonest = .infinity; allExhausted = true
                for a in accounts {
                    let k = "\(a)|\(model)"
                    let s = pruned(k, now: now)
                    if disabled.contains(a) || s.exhaustedDay == day || s.dayRequests >= lim.rpd { continue }
                    allExhausted = false
                    if s.cooldownUntil > now { soonest = min(soonest, s.cooldownUntil.timeIntervalSince(now)); continue }
                    let reqs = s.window.count, toks = s.window.reduce(0) { $0 + $1.tokens }
                    if reqs >= lim.rpm || toks + estimatedTokens > lim.tpm {
                        if let oldest = s.window.first { soonest = min(soonest, 60 - now.timeIntervalSince(oldest.at) + 0.05) }
                        continue
                    }
                    let load = Double(s.dayRequests) / Double(max(1, lim.rpd)) + Double(reqs) / Double(max(1, lim.rpm))
                    if best == nil || load < best!.1 { best = (a, load) }
                }
            }
            if let (a, _) = best {
                let k = "\(a)|\(model)"
                let tokenId = UUID()
                state[k] = state[k] ?? State()
                state[k]!.window.append(WindowEntry(at: now, tokens: estimatedTokens, tokenId: tokenId))
                state[k]!.dayRequests += 1
                let rowId = (picked == a) ? shared?.lastInserted : nil
                if let rowId {
                    pendingRows[k, default: []].append(rowId)
                    if pendingRows[k]!.count > 64 { pendingRows[k]!.removeFirst() }
                }
                return Reservation(account: a, model: model, tokenId: tokenId, sharedRowId: rowId)
            }
            if allExhausted { throw QuotaError.dailyExhausted(model) }
            let wait = soonest.isFinite ? soonest : 5
            if now.addingTimeInterval(wait) > deadline { throw QuotaError.waitTooLong(model, wait) }
            try await Task.sleep(nanoseconds: UInt64(max(0.05, wait) * 1e9))
        }
    }

    /// Replace the token estimate for a specific reservation with the real count.
    public func report(_ reservation: Reservation, tokens: Int) {
        let k = "\(reservation.account)|\(reservation.model)"
        guard var s = state[k] else { return }
        if let i = s.window.firstIndex(where: { $0.tokenId == reservation.tokenId }) {
            s.window[i].tokens = tokens
            s.window[i].reported = true
        }
        s.dayTokens += tokens
        state[k] = s
        if let rowId = reservation.sharedRowId {
            shared?.setTokens(row: rowId, tokens: tokens)
            pendingRows[k]?.removeAll { $0 == rowId }
        }
    }

    /// Replace the token estimate of the oldest unreported reservation for this account/model with the real count.
    public func report(account: String, model: String, tokens: Int) {
        let k = "\(account)|\(model)"
        guard var s = state[k] else { return }
        if let i = s.window.firstIndex(where: { !$0.reported }) ?? s.window.indices.last {
            s.window[i].tokens = tokens
            s.window[i].reported = true
        }
        s.dayTokens += tokens
        state[k] = s
        if var rows = pendingRows[k], !rows.isEmpty {
            let row = rows.removeFirst()
            pendingRows[k] = rows
            shared?.setTokens(row: row, tokens: tokens)
        }
    }

    /// `disabled`: the key was rejected; the account is skipped for every model from now on.
    public enum Penalty: Sendable { case retryAfter(TimeInterval), dailyExhausted, overloaded, disabled }

    public func penalize(account: String, model: String, _ p: Penalty) {
        let k = "\(account)|\(model)"
        var s = state[k] ?? State()
        switch p {
        case .retryAfter(let t): s.cooldownUntil = Date().addingTimeInterval(max(2, t))
        case .dailyExhausted: s.exhaustedDay = day
        case .overloaded: s.cooldownUntil = Date().addingTimeInterval(45)
        case .disabled: disabled.insert(account); s.exhaustedDay = day
        }
        state[k] = s
    }

    public func isUsable(model: String) -> Bool {
        rollDay()
        guard let lim = config.limit(model) else { return true }
        return accounts.contains { a in
            let s = state["\(a)|\(model)"] ?? State()
            return !disabled.contains(a) && s.exhaustedDay != day && s.dayRequests < lim.rpd
        }
    }

    public func snapshot() -> [Slot] {
        rollDay()
        let now = Date()
        var out: [Slot] = []
        for m in config.models {
            let usage = shared?.usage(model: m.id, day: day, now: now) ?? [:]
            for a in accounts {
                let k = "\(a)|\(m.id)"
                let s = pruned(k, now: now)
                let u = usage[a]
                let dayReqs = max(s.dayRequests, u?.dayRequests ?? 0)
                let isExhausted = disabled.contains(a) || s.exhaustedDay == day || u?.exhausted == true || dayReqs >= m.rpd
                out.append(Slot(account: a, model: m.id, requestsToday: dayReqs, tokensToday: s.dayTokens,
                                requestsLastMinute: max(s.window.count, u?.minuteRequests ?? 0),
                                tokensLastMinute: max(s.window.reduce(0) { $0 + $1.tokens }, u?.minuteTokens ?? 0),
                                limit: m, coolingDownFor: max(0, s.cooldownUntil.timeIntervalSince(now)),
                                exhausted: isExhausted))
            }
        }
        return out
    }
}

/// Requests of the last minutes from every Keepwise process, in the library's `quota_minute` table:
/// one row per request (time, account, model, tokens). Rows older than 5 minutes are pruned.
/// Uses its own SQLite connection; errors fall back to per-process counting.
final class SharedMinuteLog {
    struct Usage { var minuteRequests = 0; var minuteTokens = 0; var oldest: Date?; var dayRequests = 0; var exhausted = false }
    private let db: Database
    private(set) var lastInserted: Int64?

    init?(url: URL) {
        guard let db = try? Database(url: url) else { return nil }
        self.db = db
        do {
            try db.exec("""
            CREATE TABLE IF NOT EXISTS quota_minute(ts REAL NOT NULL, account TEXT NOT NULL, model TEXT NOT NULL,
                tokens INTEGER NOT NULL DEFAULT 0, pid INTEGER);
            CREATE INDEX IF NOT EXISTS quota_minute_model_ts ON quota_minute(model, ts);
            """)
        } catch { return nil }
    }

    /// Per-account usage of `model`: last 60 s from quota_minute, today from the daily quota table.
    func usage(model: String, day: String, now: Date) -> [String: Usage] {
        var out: [String: Usage] = [:]
        let since = now.timeIntervalSince1970 - 60
        for r in (try? db.query("""
            SELECT account, COUNT(*) n, COALESCE(SUM(tokens),0) t, MIN(ts) oldest FROM quota_minute
            WHERE model=? AND ts>? GROUP BY account
            """, [model, since])) ?? [] {
            guard let a = r["account"] as? String else { continue }
            out[a, default: Usage()].minuteRequests = Int(r["n"] as? Int64 ?? 0)
            out[a, default: Usage()].minuteTokens = Int(r["t"] as? Int64 ?? 0)
            out[a, default: Usage()].oldest = (r["oldest"] as? Double).map { Date(timeIntervalSince1970: $0) }
        }
        for r in (try? db.query("SELECT account, requests, exhausted FROM quota WHERE day=? AND model=?", [day, model])) ?? [] {
            guard let a = r["account"] as? String else { continue }
            out[a, default: Usage()].dayRequests = Int(r["requests"] as? Int64 ?? 0)
            out[a, default: Usage()].exhausted = (r["exhausted"] as? Int64 ?? 0) != 0
        }
        return out
    }

    /// Runs `choose` with everyone's usage under the write lock and records the chosen account's request.
    /// Returns nil (and records nothing) when `choose` picks none; returns nil on database errors too.
    enum Reservation { case picked(String), none, unavailable }

    func reserve(model: String, tokens: Int, day: String, now: Date, choose: ([String: Usage]) -> String?) -> Reservation {
        var picked: String?
        lastInserted = nil
        do {
            try db.transaction {
                try db.run("DELETE FROM quota_minute WHERE ts<?", [now.timeIntervalSince1970 - 300])
                guard let a = choose(usage(model: model, day: day, now: now)) else { return }
                try db.run("INSERT INTO quota_minute(ts, account, model, tokens, pid) VALUES(?,?,?,?,?)",
                           [now.timeIntervalSince1970, a, model, tokens, Int(ProcessInfo.processInfo.processIdentifier)])
                lastInserted = try db.query("SELECT last_insert_rowid() id").first?["id"] as? Int64
                picked = a
            }
        } catch { lastInserted = nil; return .unavailable }
        return picked.map { .picked($0) } ?? .none
    }

    func setTokens(row: Int64, tokens: Int) {
        _ = try? db.run("UPDATE quota_minute SET tokens=? WHERE rowid=?", [tokens, row])
    }
}
