import Foundation

/// One Claude API key you added in Settings: its name and limits. The secret itself is only ever in the Keychain
/// (service "Keepwise.anthropic", account = `id`), never in the settings file, logs or the library.
public struct ClaudeKey: Codable, Sendable, Identifiable, Hashable {
    /// The key saved by versions that knew only one, and by scripts/add-claude-key.sh.
    public static let firstID = "default"

    public var id: String
    public var label: String
    public var enabled: Bool
    /// The most this key may spend in a day (US$). Nil: only the overall daily limit applies.
    public var dailyLimit: Double?

    public init(id: String = "key-" + UUID().uuidString.prefix(8).lowercased(), label: String, enabled: Bool = true, dailyLimit: Double? = nil) {
        self.id = id; self.label = label; self.enabled = enabled; self.dailyLimit = dailyLimit
    }

    /// Enough to tell two keys apart on screen, and no more: "…wXyZ".
    public static func hint(_ secret: String) -> String { secret.count > 12 ? "…" + secret.suffix(4) : "" }
}

public extension AppConfig {
    /// Whether cloud AI may be used and a key was ever added. (Older settings files don't list the one Claude key.)
    var cloudAISetUp: Bool { !localOnly && (!accounts.isEmpty || claudeKeysSetting?.isEmpty == false || aiProvider == .claude) }

    /// Your Claude keys, in the order they are used.
    var claudeKeys: [ClaudeKey] {
        get { claudeKeysSetting ?? [ClaudeKey(id: ClaudeKey.firstID, label: "My Claude key")] }
        set { claudeKeysSetting = newValue }
    }
    /// What to call a key on the usage page, also after it was removed.
    func claudeKeyName(_ id: String) -> String {
        if id.isEmpty { return "Before keys were counted" }
        if let k = claudeKeys.first(where: { $0.id == id }) { return k.label }
        return claudeRemovedKeys?[id].map { "\($0) (removed)" } ?? "Removed key"
    }
    mutating func removeClaudeKey(_ id: String) {
        guard let k = claudeKeys.first(where: { $0.id == id }) else { return }
        claudeRemovedKeys = (claudeRemovedKeys ?? [:]).merging([id: k.label]) { $1 }
        claudeKeys.removeAll { $0.id == id }
    }
    /// A free place for one more key. Asks the Keychain, so not for the main thread.
    func spot(forNew p: AIProvider) -> (id: String, label: String) {
        if p == .claude {
            // The first key keeps the name older versions and scripts/add-claude-key.sh know.
            let first = !(claudeKeysSetting ?? []).contains { $0.id == ClaudeKey.firstID } && KeyStore.key(for: ClaudeKey.firstID, service: KeyStore.anthropicService) == nil
            return (first ? ClaudeKey.firstID : ClaudeKey(label: "").id, Self.name("My Claude key", taken: claudeKeysSetting == nil && first ? [] : claudeKeys.map(\.label)))
        }
        let label = Self.name("My Gemini key", taken: accounts.map(\.label))
        return (Account.newID(for: label, taken: accounts.map(\.id)), label)
    }
    private static func name(_ base: String, taken: [String]) -> String {
        guard taken.contains(base) else { return base }
        var n = 2
        while taken.contains("\(base) \(n)") { n += 1 }
        return "\(base) \(n)"
    }
    /// Lists a key that was just saved, and makes its service the one to use.
    mutating func add(_ spot: (id: String, label: String), for p: AIProvider) {
        if p == .claude {
            let kept = claudeKeysSetting ?? (spot.id == ClaudeKey.firstID ? [] : claudeKeys)
            claudeKeys = kept.filter { $0.id != spot.id } + [ClaudeKey(id: spot.id, label: spot.label)]
        } else {
            accounts = accounts.filter { $0.id != spot.id } + [Account(id: spot.id, label: spot.label)]
        }
        aiProvider = p
    }
    /// Off (the default): the first key does the work and the next takes over when it can't. On: the key that has
    /// spent least today goes first.
    var claudeShareKeys: Bool {
        get { claudeShareKeysSetting ?? false }
        set { claudeShareKeysSetting = newValue ? true : nil }
    }
    /// Keys that are switched on and have a secret in the Keychain. Asks the Keychain, so not for the main thread.
    func readyClaudeKeys() -> [(key: ClaudeKey, secret: String)] {
        var seen = Set<String>()
        return claudeKeys.compactMap { k in
            guard k.enabled, let s = KeyStore.key(for: k.id, service: KeyStore.anthropicService), seen.insert(s).inserted else { return nil }
            return (k, s)
        }
    }
}

/// Hands out Claude keys during one run. A key that hits a rate limit rests while the others carry on; one that is
/// rejected, out of credit or at its own daily limit is left out until the next run.
public actor ClaudeKeyPool {
    public struct Lease: Sendable {
        public let id: String, label: String
        let secret: String
        let estimate: Double
    }
    public enum Answer: Sendable {
        case use(Lease)
        /// Every usable key is resting; the soonest is ready after this many seconds.
        case wait(TimeInterval)
        /// Nothing left to use in this run, and why.
        case none(String)
    }

    private struct Entry {
        let key: ClaudeKey
        let secret: String
        var spent: Double
        var reserved = 0.0
        var restUntil = Date.distantPast
        var stopped: String?
        var atLimit: Bool { key.dailyLimit.map { spent + reserved >= $0 } ?? false }
    }
    private var entries: [Entry]
    private let share: Bool

    /// `spentToday`: US$ per key id, from the library, so a restart doesn't forget it.
    public init(keys: [(key: ClaudeKey, secret: String)], spentToday: [String: Double], share: Bool) {
        entries = keys.map { Entry(key: $0.key, secret: $0.secret, spent: spentToday[$0.key.id] ?? 0) }
        self.share = share
    }

    public func lease(estimate: Double, now: Date = Date()) -> Answer {
        let usable = entries.indices.filter { entries[$0].stopped == nil && !entries[$0].atLimit }
        guard !usable.isEmpty else { return .none(whyNone) }
        let ready = usable.filter { entries[$0].restUntil <= now }
        let pick = share ? ready.min { entries[$0].spent + entries[$0].reserved < entries[$1].spent + entries[$1].reserved } : ready.first
        guard let i = pick else {
            return .wait(max(0.1, usable.map { entries[$0].restUntil.timeIntervalSince(now) }.min() ?? 1))
        }
        entries[i].reserved += max(0, estimate)
        return .use(Lease(id: entries[i].key.id, label: entries[i].key.label, secret: entries[i].secret, estimate: max(0, estimate)))
    }

    /// The request finished (or failed): replaces the reserved estimate with what it really cost.
    public func settle(_ lease: Lease, actual: Double) {
        guard let i = entries.firstIndex(where: { $0.key.id == lease.id }) else { return }
        entries[i].reserved = max(0, entries[i].reserved - lease.estimate)
        entries[i].spent += max(0, actual)
    }

    /// Rate limited: leave this key alone for a while.
    public func rest(_ id: String, seconds: TimeInterval, now: Date = Date()) {
        guard let i = entries.firstIndex(where: { $0.key.id == id }) else { return }
        entries[i].restUntil = max(entries[i].restUntil, now.addingTimeInterval(max(1, seconds)))
    }

    /// Rejected, no credit left or past its monthly cap: not used again in this run.
    public func stop(_ id: String, reason: String) {
        guard let i = entries.firstIndex(where: { $0.key.id == id }), entries[i].stopped == nil else { return }
        entries[i].stopped = reason
    }

    /// Keys that dropped out of this run, for the message at the end.
    public var stopped: [(label: String, reason: String)] { entries.compactMap { e in e.stopped.map { (e.key.label, $0) } } }

    private var whyNone: String {
        let notes = entries.map { e in "\(e.key.label): \(e.stopped ?? "reached its daily limit")" }
        if entries.count == 1, let only = entries.first {
            return only.stopped.map { "Claude: \($0)" } ?? "Your Claude key reached its daily limit (change it in Settings)"
        }
        return "None of your Claude keys can be used right now. " + notes.joined(separator: "; ")
    }
}

/// Claude use on one day by one key and model, as Keepwise recorded it.
public struct ClaudeUsageLine: Sendable, Equatable {
    public var day: String
    /// Nil: recorded before Keepwise kept use per key.
    public var key: String?
    public var model: String
    public var requests: Int, errors: Int
    public var input: Int, output: Int, cacheRead: Int, cacheWrite: Int
    public var usd: Double
    public init(day: String, key: String?, model: String, requests: Int = 0, errors: Int = 0, input: Int = 0, output: Int = 0,
                cacheRead: Int = 0, cacheWrite: Int = 0, usd: Double = 0) {
        self.day = day; self.key = key; self.model = model; self.requests = requests; self.errors = errors
        self.input = input; self.output = output; self.cacheRead = cacheRead; self.cacheWrite = cacheWrite; self.usd = usd
    }
}

public extension Database {
    /// US$ spent today per key id.
    func claudeSpentToday(day: String = QuotaDay.today) throws -> [String: Double] {
        try query("SELECT key_id, SUM(usd) u FROM claude_usage WHERE day=? GROUP BY key_id", [day])
            .reduce(into: [:]) { if let k = $1["key_id"] as? String { $0[k] = $1["u"] as? Double ?? 0 } }
    }

    /// A request that failed without costing anything, so the usage page can show that a key has trouble.
    func addClaudeError(day: String, key: String, model: String) throws {
        try run("""
            INSERT INTO claude_usage(day, key_id, model, errors) VALUES(?,?,?,1)
            ON CONFLICT(day, key_id, model) DO UPDATE SET errors=errors+1
            """, [day, key, model])
    }

    /// Every day, key and model since `day` (nil: all), oldest first. Use from before keys were recorded, or by an
    /// older version sharing the library, comes back with no key, so the totals always match `spend`.
    func claudeUsage(since day: String? = nil) throws -> [ClaudeUsageLine] {
        func int(_ v: Any?) -> Int { (v as? Int64).map(Int.init) ?? 0 }
        func line(_ r: [String: Any], key: String?) -> ClaudeUsageLine {
            ClaudeUsageLine(day: r["day"] as? String ?? "", key: key, model: r["model"] as? String ?? "",
                            requests: int(r["requests"]), errors: int(r["errors"]), input: int(r["input_tokens"]), output: int(r["output_tokens"]),
                            cacheRead: int(r["cache_read"]), cacheWrite: int(r["cache_write"]),
                            usd: r["usd"] as? Double ?? Double(int(r["usd"])))
        }
        let from = day ?? ""
        var out = try query("SELECT * FROM claude_usage WHERE day>=? ORDER BY day", [from]).map { line($0, key: $0["key_id"] as? String) }
        var known: [String: ClaudeUsageLine] = [:]
        for l in out {
            var k = known[l.day + l.model] ?? ClaudeUsageLine(day: l.day, key: nil, model: l.model)
            k.requests += l.requests; k.input += l.input; k.output += l.output; k.cacheRead += l.cacheRead; k.cacheWrite += l.cacheWrite; k.usd += l.usd
            known[l.day + l.model] = k
        }
        for r in try query("SELECT * FROM spend WHERE provider='claude' AND day>=? ORDER BY day", [from]) {
            var l = line(r, key: nil)
            if let k = known[l.day + l.model] {
                l.requests -= k.requests; l.input -= k.input; l.output -= k.output; l.cacheRead -= k.cacheRead; l.cacheWrite -= k.cacheWrite
                l.usd = max(0, l.usd - k.usd)
            }
            if l.requests > 0 { out.append(l) }
        }
        return out.sorted { $0.day < $1.day }
    }
}
