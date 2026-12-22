import Foundation
import KeepwiseCore

/// Stands in for Anthropic: answers each key as the check says, and nothing leaves this Mac.
private final class FakeAnthropic: URLProtocol, @unchecked Sendable {
    struct Reply { var code: Int, body: [String: Any], headers: [String: String] = [:] }
    nonisolated(unsafe) static var replies: [String: [Reply]] = [:]
    nonisolated(unsafe) static var asked: [String] = []
    static let lock = NSLock()

    static func session(_ r: [String: [Reply]]) -> URLSession {
        lock.withLock { replies = r; asked = [] }
        let c = URLSessionConfiguration.ephemeral
        c.protocolClasses = [FakeAnthropic.self]
        return URLSession(configuration: c)
    }
    static func error(_ code: Int, _ type: String, _ message: String, detail: String? = nil, retry: String? = nil) -> Reply {
        var e: [String: Any] = ["type": type, "message": message]
        if let detail { e["details"] = ["error_code": detail] }
        return Reply(code: code, body: ["type": "error", "error": e], headers: retry.map { ["retry-after": $0] } ?? [:])
    }
    static func answer(stop: String = "end_turn", model: String = "claude-haiku-5-5", output: Int = 100) -> Reply {
        let json = #"{"decision":{"keep":0.9,"category":"scenery","quality":"good"},"description":{"title":"Meeting note"}}"#
        return Reply(code: 200, body: ["model": model, "stop_reason": stop, "content": [["type": "text", "text": json]],
                                       "usage": ["input_tokens": 1000, "output_tokens": output]])
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let key = request.value(forHTTPHeaderField: "x-api-key") ?? ""
        let r: Reply = Self.lock.withLock {
            Self.asked.append(key)
            var q = Self.replies[key] ?? []
            let first = q.first ?? Self.error(500, "api_error", "nothing prepared")
            if q.count > 1 { q.removeFirst(); Self.replies[key] = q }   // the last reply repeats
            return first
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: r.code, httpVersion: nil, headerFields: r.headers)!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: try! JSONSerialization.data(withJSONObject: r.body))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

private func leased(_ a: ClaudeKeyPool.Answer) -> String? { if case .use(let l) = a { l.id } else { nil } }

func claudeKeyChecks() async throws {
    let one = ClaudeKey(id: "one", label: "Home"), two = ClaudeKey(id: "two", label: "Work"), small = ClaudeKey(id: "small", label: "Small", dailyLimit: 0.05)

    // Order: the first key does the work until it can't.
    var pool = ClaudeKeyPool(keys: [(one, "k1"), (two, "k2")], spentToday: [:], share: false)
    let t = Date()
    check(leased(await pool.lease(estimate: 0.01, now: t)) == "one")
    check(leased(await pool.lease(estimate: 0.01, now: t)) == "one")
    await pool.rest("one", seconds: 30, now: t)
    check(leased(await pool.lease(estimate: 0.01, now: t)) == "two")
    check(leased(await pool.lease(estimate: 0.01, now: t.addingTimeInterval(31))) == "one")
    await pool.rest("one", seconds: 40, now: t); await pool.rest("two", seconds: 20, now: t)
    if case .wait(let s) = await pool.lease(estimate: 0.01, now: t) { check(s > 19 && s <= 20) } else { check(false) }
    // A key that is out stays out, and when none is left the message names each and why.
    await pool.stop("one", reason: "no credit left"); await pool.stop("two", reason: "rejected")
    if case .none(let why) = await pool.lease(estimate: 0.01, now: t.addingTimeInterval(99)) {
        check(why.contains("Home: no credit left") && why.contains("Work: rejected"))
    } else { check(false) }

    // Sharing: the key that spent least today goes first, counting requests still running.
    pool = ClaudeKeyPool(keys: [(one, "k1"), (two, "k2")], spentToday: ["one": 0.5, "two": 0.49], share: true)
    check(leased(await pool.lease(estimate: 0.02)) == "two")
    check(leased(await pool.lease(estimate: 0.02)) == "one")

    // A key's own daily limit counts what it spent before, and hands over to the next key.
    pool = ClaudeKeyPool(keys: [(small, "k3"), (two, "k2")], spentToday: ["small": 0.04], share: false)
    guard case .use(let l) = await pool.lease(estimate: 0.005) else { return check(false) }
    check(l.id == "small")
    await pool.settle(l, actual: 0.02)
    check(leased(await pool.lease(estimate: 0.005)) == "two")

    // Settings from older versions mean one key; removing one keeps its name for past use.
    var cfg = AppConfig()
    check(cfg.claudeKeys.map(\.id) == ["default"])
    cfg.claudeKeys = [one, two]
    cfg.removeClaudeKey("two")
    check(cfg.claudeKeys == [one] && cfg.claudeKeyName("two") == "Work (removed)" && cfg.claudeKeyName("one") == "Home")
    let back = try JSONDecoder().decode(AppConfig.self, from: JSONEncoder().encode(cfg))
    check(back.claudeKeys == [one] && back.claudeKeyName("two") == "Work (removed)")

    // First-run setup: a pasted key tells whose it is, and joins the list without pushing another out.
    check(AIProvider.owner(ofKey: "sk-ant-api03-abc") == .claude && AIProvider.owner(ofKey: "AIzaSyExample") == .gemini && AIProvider.owner(ofKey: "something else") == nil)
    var setup = AppConfig()
    check(!setup.cloudAISetUp)
    let g1 = setup.spot(forNew: .gemini)
    setup.add(g1, for: .gemini)
    let g2 = setup.spot(forNew: .gemini)
    setup.add(g2, for: .gemini)
    check(setup.cloudAISetUp && setup.aiProvider == .gemini && setup.accounts.map(\.label) == ["My Gemini key", "My Gemini key 2"] && g1.id != g2.id)
    setup.add((ClaudeKey.firstID, "My Claude key"), for: .claude)
    check(setup.aiProvider == .claude && setup.claudeKeys.map(\.id) == ["default"] && setup.accounts.count == 2)
    setup.add(("key-2", "My Claude key 2"), for: .claude)
    setup.add(("key-2", "My Claude key 2"), for: .claude)
    check(setup.claudeKeys.map(\.id) == ["default", "key-2"])
    // What Google may do with files sent on a free key is said wherever a service is chosen.
    check(AIProvider.gemini.dataUse.contains("improve its products") && !AIProvider.claude.dataUse.contains("improve its products"))
    check(ClaudeKey.hint("sk-ant-api03-abcdefghWXYZ") == "…WXYZ" && ClaudeKey.hint("short") == "")

    // What the app does with real answers from the service.
    guard (try? AppConfig.requireNetwork()) != nil else { return print("Local Only is on: skipped the Claude switching checks") }
    var rec = MediaRecord(file: URL(fileURLWithPath: "/tmp/letter.txt"), kind: .document, digest: "d", size: 10)
    rec.content = FileContent(); rec.content?.excerpt = "Dear all, the meeting is on Monday."
    func run(_ replies: [String: [FakeAnthropic.Reply]], keys: [(ClaudeKey, String)], budget: Double = 5) async -> (MediaRecord, [UsageEvent], String?, [String]) {
        let client = ClaudeClient(session: FakeAnthropic.session(replies))
        let pool = ClaudeKeyPool(keys: keys.map { (key: $0.0, secret: $0.1) }, spentToday: [:], share: false)
        let r = await AIPipeline.analyzeClaude(rec, options: .init(), config: AppConfig(), client: client,
                                               budget: ClaudeBudget(limit: budget, spentToday: 0), pool: pool)
        return (r.0, r.1, r.2, FakeAnthropic.lock.withLock { FakeAnthropic.asked })
    }
    let both = [(one, "k1"), (two, "k2")]
    // Rejected, out of credit, billing problem, monthly cap or a rate limit: the next key finishes the file.
    for bad in [FakeAnthropic.error(401, "authentication_error", "invalid x-api-key"),
                FakeAnthropic.error(400, "invalid_request_error", "Your credit balance is too low"),
                FakeAnthropic.error(402, "billing_error", "Payment failed"),
                FakeAnthropic.error(429, "rate_limit_error", "Spend limit", detail: "enforced_spend_limit_reached", retry: "900000"),
                FakeAnthropic.error(429, "rate_limit_error", "Slow down", retry: "600")] {
        let r = await run(["k1": [bad], "k2": [FakeAnthropic.answer()]], keys: both)
        check(r.3 == ["k1", "k2"] && r.2 == nil && r.0.ai?.decision?.keep == 0.9)
        check(r.1.map(\.key) == ["one", "two"] && r.1.map(\.error) == [true, false])
        check(r.1[0].usd == 0 && abs(r.1[1].usd - ClaudeModels.cost(model: "claude-haiku-5-5", input: 1000, output: 100, cacheRead: 0, cacheWrite: 0)) < 1e-12)
    }
    // The only key is rejected: the run stops and says so.
    let alone = await run(["k1": [FakeAnthropic.error(401, "authentication_error", "invalid x-api-key")]], keys: [(one, "k1")])
    check(alone.2?.contains("doesn't recognise this key") == true && alone.3 == ["k1"])
    // An answer that broke the form is paid for, discarded and asked again.
    let again = await run(["k1": [FakeAnthropic.answer(stop: "schema_enforcement_failed"), FakeAnthropic.answer()]], keys: [(one, "k1")])
    check(again.0.ai?.decision?.keep == 0.9 && again.1.count == 2 && again.1.allSatisfy { $0.usd > 0 } && again.1.map(\.error) == [true, false])
    // A decline is final for that file, still counted, and doesn't stop the run.
    let no = await run(["k1": [FakeAnthropic.answer(stop: "refusal", output: 3)]], keys: [(one, "k1")])
    check(no.2 == nil && no.3.count == 1 && no.1.first?.usd ?? 0 > 0 && no.0.ai?.errors.contains { $0.contains("declined") } == true)
    // Checking a key is one free request, and says when it is wrong.
    try await ClaudeClient(session: FakeAnthropic.session(["k1": [.init(code: 200, body: ["id": "claude-haiku-5-5"])]])).verify(model: "claude-haiku-5-5", key: "k1")
    do {
        try await ClaudeClient(session: FakeAnthropic.session(["k1": [FakeAnthropic.error(401, "authentication_error", "no")]])).verify(model: "claude-haiku-5-5", key: "k1")
        check(false)
    } catch let e as GeminiError { if case .auth = e {} else { check(false) } }
}

func usageReportChecks() throws {
    // Prices: every model on offer has one, and an unknown model is never shown as cheaper than it is.
    check(ClaudeModels.info(ClaudeModels.defaultModel) != nil)
    check(!ClaudeModels.offered(selected: "claude-haiku-5-5").contains { $0.id == "claude-opus-5-5" })
    check(ClaudeModels.offered(selected: "claude-opus-5-5").contains { $0.id == "claude-opus-5-5" })
    check(abs(ClaudeModels.cost(model: "claude-opus-5-6", input: 1_000_000, output: 1_000_000, cacheRead: 1_000_000, cacheWrite: 1_000_000) - 29.2) < 1e-9)
    check(ClaudeModels.cost(model: "claude-future", input: 1000, output: 1000, cacheRead: 0, cacheWrite: 0)
          >= ClaudeModels.catalog.map { ClaudeModels.cost(model: $0.id, input: 1000, output: 1000, cacheRead: 0, cacheWrite: 0) }.max()!)

    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("keepwise-usage-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let db = try Database(url: dir.appendingPathComponent("t.sqlite"))
    func spend(_ day: String, _ model: String, _ usd: Double, key: String?) throws {
        try db.addSpend(day: day, provider: "claude", model: model, input: 100, output: 10, cacheRead: 50, cacheWrite: 5, usd: usd, key: key)
    }
    try spend("2026-12-01", "claude-haiku-5-5", 0.25, key: nil)      // before keys were counted
    try spend("2026-12-20", "claude-haiku-5-5", 0.5, key: "one")
    try spend("2026-12-20", "claude-haiku-5-5", 0.25, key: "two")
    try spend("2026-12-20", "claude-haiku-5-5", 0.125, key: nil)     // an older version on the same day
    try spend("2026-12-22", "claude-opus-5-6", 2, key: "one")
    try db.addClaudeError(day: "2026-12-22", key: "two", model: "claude-opus-5-6")
    let lines = try db.claudeUsage()
    // The split always adds up to the total kept for the daily limit.
    check(abs(lines.reduce(0) { $0 + $1.usd } - 3.125) < 1e-9 && lines.reduce(0) { $0 + $1.requests } == 5)
    check(abs(lines.filter { $0.key == nil }.reduce(0) { $0 + $1.usd } - 0.375) < 1e-9)
    check(try db.claudeSpentToday(day: "2026-12-20") == ["one": 0.5, "two": 0.25])
    check(try db.spendUSD(day: "2026-12-20", provider: "claude") == 0.875)

    let today = "2026-12-22"
    let all = UsageReport(lines, period: .all, split: .key, today: today)
    check(all.rows.map(\.id) == ["one", "", "two"] && all.total.requests == 5 && all.total.errors == 1 && all.first == "2026-12-01")
    let week = UsageReport(lines, period: .week, split: .model, today: today)
    check(week.first == "2026-12-16" && week.rows.map(\.id) == ["claude-opus-5-6", "claude-haiku-5-5"] && week.bars.count == 2)
    check(abs((week.rows.last?.total.usd ?? 0) - 0.875) < 1e-9 && week.rows.last?.total.cached == 150 && week.rows.last?.total.input == 315)
    let now = UsageReport(lines, period: .today, split: .model, today: today)
    check(now.total.usd == 2 && now.total.perCheck == 2 && now.rows.count == 1)
    // Long histories are drawn by week, then by month, and lose nothing.
    let old = [ClaudeUsageLine(day: "2026-01-07", key: "one", model: "m", requests: 1, usd: 1), ClaudeUsageLine(day: "2026-01-09", key: "one", model: "m", requests: 1, usd: 1)]
    let weekly = UsageReport(old, period: .all, split: .key, today: today)
    check(weekly.step == .week && weekly.bars.count == 1 && weekly.bars[0].start == "2026-01-05" && weekly.bars[0].usd == 2)
    let monthly = UsageReport([ClaudeUsageLine(day: "2024-02-29", key: "one", model: "m", requests: 1, usd: 1)] + old, period: .all, split: .key, today: today)
    check(monthly.step == .month && monthly.bars.map(\.start) == ["2024-02-01", "2026-01-01"] && monthly.total.usd == 3)
    check(UsageReport([], period: .month, split: .model, today: today).bars.isEmpty)
    check(0.0.usdText == "$0.00" && 0.004.usdText == "less than $0.01" && 12.4.usdText == "$12.40" && 0.00042.usdUnitText == "$0.00042")
}
