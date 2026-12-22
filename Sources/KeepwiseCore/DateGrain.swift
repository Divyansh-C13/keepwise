import Foundation

/// How finely a list sorted by date is split under headings: by day when days hold a few files each, else by month,
/// year or not at all, so a list of scattered dates doesn't become a column of headings with one photo under each.
public enum DateGrain: Sendable {
    case day, month, year, whole

    /// The finest split worth its headings: at least half of them hold three files or more, or, by year, five on
    /// average. `days` are yyyymmdd numbers, -1 for undated.
    public static func fitting(_ days: [Int]) -> DateGrain {
        func headings(_ divisor: Int) -> [Int] {
            var perHeading: [Int: Int] = [:]
            for d in days where d >= 0 { perHeading[d / divisor, default: 0] += 1 }
            return Array(perHeading.values)
        }
        func full(_ counts: [Int]) -> Bool { counts.filter { $0 >= 3 }.count * 2 >= counts.count }
        if full(headings(1)) { return .day }
        if full(headings(100)) { return .month }
        let years = headings(10_000)
        return years.reduce(0, +) >= years.count * 5 ? .year : .whole
    }

    /// The heading a day belongs under.
    public func key(_ day: Int) -> Int {
        if self == .whole { return 0 }
        guard day >= 0 else { return -1 }
        switch self {
        case .day: return day
        case .month: return day / 100
        case .year: return day / 10_000
        case .whole: return 0
        }
    }
}
