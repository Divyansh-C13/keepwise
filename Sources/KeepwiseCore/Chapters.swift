import Foundation

/// A stretch of life spent mostly in one city, from photo places and dates.
public struct Chapter: Sendable, Codable {
    public var title: String
    public var start: Date
    public var end: Date
    public var city: String
    /// Photos and videos taken in `city` during the chapter.
    public var count: Int
}

public enum Chapters {
    /// Months segmented by the city most photos were taken in; runs shorter than `minMonths` (trips) are dropped
    /// and the neighbours on either side merged when they're the same city.
    public static func compute(db: Database, minMonths: Int = 3, minPhotosPerMonth: Int = 3) -> [Chapter] {
        let rows = (try? db.query("""
            SELECT substr(best_date, 1, 7) m, json_extract(record, '$.place.locality') city, COUNT(*) n FROM media
            WHERE kind IN ('photo', 'video') AND place IS NOT NULL AND best_date IS NOT NULL
              AND (missing IS NULL OR missing=0) AND moved_to IS NULL AND exact_dup_of IS NULL
            GROUP BY m, city
            """)) ?? []
        var byMonth: [String: (city: String, n: Int)] = [:]
        for r in rows {
            guard let m = r["m"] as? String, let c = r["city"] as? String, !c.isEmpty else { continue }
            let n = Int(r["n"] as? Int64 ?? 0)
            if n > (byMonth[m]?.n ?? 0) { byMonth[m] = (c, n) }
        }
        let months = byMonth.filter { $0.value.n >= minPhotosPerMonth }.sorted { $0.key < $1.key }
        // Runs of consecutive (photo-bearing) months with the same dominant city (do not bridge gaps > 6 empty months).
        let maxGapMonths = 6
        struct Run { var city: String; var first: String; var last: String; var n: Int; var months: Int }
        var runs: [Run] = []
        for (m, v) in months {
            if var last = runs.last, last.city == v.city, monthIndex(m) - monthIndex(last.last) <= maxGapMonths {
                last.last = m; last.n += v.n; last.months += 1; runs[runs.count - 1] = last
            } else {
                runs.append(Run(city: v.city, first: m, last: m, n: v.n, months: 1))
            }
        }
        var merged: [Run] = []
        for r in runs where r.months >= minMonths {
            if var last = merged.last, last.city == r.city, monthIndex(r.first) - monthIndex(last.last) <= maxGapMonths {
                last.last = r.last; last.n += r.n; last.months += r.months; merged[merged.count - 1] = last
            } else {
                merged.append(r)
            }
        }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        return merged.compactMap { r in
            guard let s = date(r.first), let e0 = date(r.last), let e = cal.date(byAdding: DateComponents(month: 1, second: -1), to: e0) else { return nil }
            let y1 = cal.component(.year, from: s), y2 = cal.component(.year, from: e)
            return Chapter(title: "\(r.city), \(y1 == y2 ? "\(y1)" : "\(y1)–\(y2)")", start: s, end: e, city: r.city, count: r.n)
        }
    }

    static func monthIndex(_ m: String) -> Int {
        let p = m.split(separator: "-").compactMap { Int($0) }
        return p.count == 2 ? p[0] * 12 + p[1] : 0
    }

    static func date(_ m: String) -> Date? {
        let p = m.split(separator: "-").compactMap { Int($0) }
        guard p.count == 2 else { return nil }
        return Calendar(identifier: .gregorian).date(from: DateComponents(timeZone: TimeZone(identifier: "UTC"), year: p[0], month: p[1], day: 1))
    }
}
