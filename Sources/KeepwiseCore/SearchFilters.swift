import Foundation

package struct SearchFilters: Equatable, Codable, Sendable {
    package var person = ""
    package var place = ""
    package var kind: MediaKind?
    package var verdict: Verdict?
    package var from: Date?
    package var through: Date?
    package init() {}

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
