import Foundation

package struct SearchFilters: Equatable, Codable, Sendable {
    package var person = ""
    package var place = ""
    package var kind: MediaKind?
    package var verdict: Verdict?
    package var from: Date?
    package var through: Date?
    package init() {}

    /// Ready-made date ranges, so nobody has to pick two dates to see last year's photos.
    package enum Taken: CaseIterable, Sendable { case any, last30, thisYear, lastYear, custom }

    /// The dates a ready-made range stands for (nil: no limit).
    package static func dates(_ t: Taken, now: Date = Date(), calendar cal: Calendar = .current) -> (from: Date?, through: Date?) {
        let today = cal.startOfDay(for: now), year = cal.component(.year, from: now)
        func day(_ y: Int, _ m: Int, _ d: Int) -> Date? { cal.date(from: DateComponents(year: y, month: m, day: d)) }
        switch t {
        case .any: return (nil, nil)
        case .last30: return (cal.date(byAdding: .day, value: -30, to: today), nil)
        case .thisYear, .custom: return (day(year, 1, 1), t == .custom ? today : nil)
        case .lastYear: return (day(year - 1, 1, 1), day(year - 1, 12, 31))
        }
    }

    /// Which ready-made range the dates are, or `.custom`.
    package func taken(now: Date = Date(), calendar: Calendar = .current) -> Taken {
        for t in [Taken.any, .last30, .thisYear, .lastYear] {
            let d = Self.dates(t, now: now, calendar: calendar)
            if d.from == from && d.through == through { return t }
        }
        return .custom
    }

    package var conditions: [(String, String)] {
        var parts: [(String, String)] = []
        if !person.isEmpty {
            parts.append(("instr(',' || replace(lower(coalesce(people,'') || ',' || coalesce(people_suggested,'')), ', ', ',') || ',', ',' || lower(?) || ',') > 0", person))
        }
        if !place.isEmpty { parts.append(("place=?", place)) }
        if let kind { parts.append(("kind=?", kind.rawValue)) }
        if let verdict { parts.append(("verdict=?", verdict.rawValue)) }
        let cal = Calendar.current
        let iso = ISO8601DateFormatter()
        if let from { parts.append(("best_date>=?", iso.string(from: cal.startOfDay(for: from)))) }
        if let through, let end = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: through)) {
            parts.append(("best_date<?", iso.string(from: end)))
        }
        return parts
    }
}
