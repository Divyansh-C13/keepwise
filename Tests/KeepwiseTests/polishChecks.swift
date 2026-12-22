import Foundation
import KeepwiseCore

/// Lists sorted by date: days while they hold a few files each, months or years when they don't.
private func dateHeadingChecks() {
    check(DateGrain.fitting([]) == .day)
    check(DateGrain.fitting([20240501, 20240501, 20240501, 20240502]) == .day)
    // One photo a day for a month: thirty headings with one photo each would be no help.
    check(DateGrain.fitting((1...30).map { 20240500 + $0 }) == .month)
    check(DateGrain.fitting((1...12).map { 20190001 + $0 * 100 } + [20200301]) == .year)
    // One photo a year: no headings at all, undated files included.
    check(DateGrain.fitting([20190101, 20200301, 20210704, 20221224]) == .whole)
    check(DateGrain.whole.key(20190101) == DateGrain.whole.key(-1))
    // Undated files never decide.
    check(DateGrain.fitting([20240501, 20240501, 20240501] + Array(repeating: -1, count: 50)) == .day)
    check(DateGrain.day.key(20240517) == 20240517 && DateGrain.month.key(20240517) == 202405 && DateGrain.year.key(20240517) == 2024)
    check(DateGrain.month.key(-1) == -1)
}

/// "To Review" and Home count the same files: everything in place you haven't decided on, whatever was suggested.
private func toReviewChecks() throws {
    try withScratchFolder { root in
        let db = try Database(url: root.appendingPathComponent("review.sqlite"))
        for (i, v) in [Verdict.review, .junk, .keep, nil].enumerated() {
            for decided in [false, true] {
                var r = MediaRecord(file: URL(fileURLWithPath: "/p/\(i)-\(decided).jpg"), kind: .photo, digest: "\(i)\(decided)", size: 1)
                r.autoVerdict = v
                r.userVerdict = decided ? .keep : nil
                try db.upsert(r, featurePrint: nil)
            }
        }
        check(try db.query("SELECT COUNT(*) n FROM listing WHERE \(ScoreSQL.homeReview)").first?["n"] as? Int64 == 4)
    }
}

/// Accounts are added by name only; the Keychain name is made from it and never reused.
private func accountNameChecks() {
    check(Account.newID(for: "Personal", taken: []) == "personal")
    check(Account.newID(for: "My work, 2nd!", taken: []) == "my-work-2nd")
    check(Account.newID(for: "Personal", taken: ["personal", "personal-2"]) == "personal-3")
    check(Account.newID(for: "मेरा", taken: []) == "key")
    check(Account(id: "personal", label: "Personal").detail == nil)
    check(Account(id: "main", label: "Personal", projectId: "p-1").detail == "main, p-1")
    // A removed key must also go under its name from before the rename, or it is found there and comes back.
    check(KeyStore.names("Keepwise.anthropic") == ["Keepwise.anthropic", "PhotoSense.anthropic"])
    check(KeyStore.names("KeepwiseDev.anthropic") == ["KeepwiseDev.anthropic"])
}

func polishChecks() throws {
    dateHeadingChecks()
    try toReviewChecks()
    accountNameChecks()
}
