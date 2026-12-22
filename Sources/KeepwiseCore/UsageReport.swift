import Foundation

/// The numbers behind the AI Usage window: Claude use over a period, split by model or by key.
public struct UsageReport: Sendable, Equatable {
    public enum Period: String, CaseIterable, Sendable {
        case today, week, month, all
        public var title: String {
            switch self { case .today: "Today"; case .week: "7 Days"; case .month: "30 Days"; case .all: "All Time" }
        }
        /// First quota day included. Nil: everything.
        public func firstDay(today: String = QuotaDay.today) -> String? {
            switch self {
            case .today: today
            case .week: UsageReport.day(today, plus: -6)
            case .month: UsageReport.day(today, plus: -29)
            case .all: nil
            }
        }
    }
    public enum Split: String, CaseIterable, Sendable {
        case model, key
        public var title: String { self == .model ? "Model" : "Key" }
    }
    /// How much time one bar covers.
    public enum Step: Sendable { case day, week, month }

    public struct Total: Sendable, Equatable {
        public var requests = 0, errors = 0, input = 0, output = 0, cached = 0
        public var usd = 0.0
        public var tokens: Int { input + output + cached }
        public var perCheck: Double? { requests > 0 ? usd / Double(requests) : nil }
        mutating func add(_ l: ClaudeUsageLine) {
            requests += l.requests; errors += l.errors; input += l.input + l.cacheWrite; output += l.output; cached += l.cacheRead; usd += l.usd
        }
    }
    public struct Row: Sendable, Equatable, Identifiable {
        /// Model id, or key id ("" = recorded before Keepwise kept use per key).
        public let id: String
        public var total = Total()
    }
    public struct Bar: Sendable, Equatable, Identifiable {
        public let start: String
        public let series: String
        public var usd: Double, requests: Int
        public var id: String { start + "\u{1}" + series }
    }

    public var total = Total()
    /// Dearest first.
    public var rows: [Row] = []
    /// Oldest first; days without use have no bar.
    public var bars: [Bar] = []
    public var step = Step.day
    /// First and last quota day the chart covers.
    public var first: String, last: String

    public init(_ lines: [ClaudeUsageLine], period: Period, split: Split, today: String = QuotaDay.today) {
        let from = period.firstDay(today: today) ?? ""
        let used = lines.filter { $0.day >= from && $0.day <= today }
        last = today
        first = period.firstDay(today: today) ?? used.map(\.day).min() ?? today
        let days = UsageReport.days(from: first, to: today)
        step = days <= 62 ? .day : days <= 400 ? .week : .month
        var byID: [String: Row] = [:], byBar: [String: Bar] = [:]
        for l in used {
            total.add(l)
            let id = split == .model ? l.model : l.key ?? ""
            byID[id, default: Row(id: id)].total.add(l)
            guard l.requests > 0 || l.usd > 0 else { continue }
            let bar = Bar(start: UsageReport.barStart(of: l.day, step: step), series: id, usd: l.usd, requests: l.requests)
            if var b = byBar[bar.id] { b.usd += l.usd; b.requests += l.requests; byBar[bar.id] = b } else { byBar[bar.id] = bar }
        }
        rows = byID.values.sorted { ($0.total.usd, $0.total.requests, $1.id) > ($1.total.usd, $1.total.requests, $0.id) }
        bars = byBar.values.sorted { ($0.start, $0.series) < ($1.start, $1.series) }
    }

    // Quota days are plain calendar dates here, so the arithmetic is done in one fixed calendar.
    private static let calendar: Calendar = {
        var c = Calendar(identifier: .gregorian); c.timeZone = .gmt; c.firstWeekday = 2; return c
    }()
    static func date(_ day: String) -> Date? {
        let p = day.split(separator: "-").compactMap { Int($0) }
        return p.count == 3 ? calendar.date(from: DateComponents(year: p[0], month: p[1], day: p[2])) : nil
    }
    static func text(_ d: Date) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: d)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
    public static func day(_ day: String, plus n: Int) -> String {
        guard let d = date(day), let e = calendar.date(byAdding: .day, value: n, to: d) else { return day }
        return text(e)
    }
    static func days(from a: String, to b: String) -> Int {
        guard let x = date(a), let y = date(b) else { return 1 }
        return (calendar.dateComponents([.day], from: x, to: y).day ?? 0) + 1
    }
    public static func barStart(of day: String, step: Step) -> String {
        guard step != .day, let d = date(day),
              let i = calendar.dateInterval(of: step == .week ? .weekOfYear : .month, for: d) else { return day }
        return text(i.start)
    }
}

public extension Double {
    /// US$ for people: "$0.00", "less than $0.01", "$12.40"; four decimals only when asked for a tiny unit price.
    var usdText: String {
        self <= 0 ? "$0.00" : self < 0.01 ? "less than $0.01" : "$" + formatted(.number.precision(.fractionLength(2)))
    }
    var usdUnitText: String {
        self <= 0 ? "$0.00" : self < 0.0001 ? "under $0.0001" : self < 0.01 ? "$" + formatted(.number.precision(.significantDigits(2))) : usdText
    }
}

/// Gemini use by one model on one account over a period. It is free, so there is no cost.
public struct GeminiUsageLine: Sendable, Hashable {
    public var model: String, account: String
    public var requests: Int, tokens: Int, errors: Int
}

public extension Database {
    func geminiUsage(since day: String? = nil) throws -> [GeminiUsageLine] {
        try query("""
            SELECT model, account, SUM(requests) r, SUM(tokens) t, SUM(errors) e FROM quota
            WHERE account != 'claude' AND model NOT LIKE 'claude-%' AND day>=? GROUP BY model, account ORDER BY r DESC
            """, [day ?? ""]).map {
            GeminiUsageLine(model: $0["model"] as? String ?? "", account: $0["account"] as? String ?? "",
                            requests: Int($0["r"] as? Int64 ?? 0), tokens: Int($0["t"] as? Int64 ?? 0), errors: Int($0["e"] as? Int64 ?? 0))
        }
    }
}
