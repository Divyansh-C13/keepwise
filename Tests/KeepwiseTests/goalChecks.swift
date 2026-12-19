import Foundation
import KeepwiseCore

func goalChecks() throws {
    try withScratchFolder { root in
        let db = try Database(url: root.appendingPathComponent("x.sqlite"))
        var r = MediaRecord(file: root.appendingPathComponent("a"), kind: .photo, digest: "a", size: 3)
        try db.upsert(r, featurePrint: nil)
        for verdict in [Verdict.keep, .junk] {
            r.userVerdict = verdict
            try db.upsert(r, featurePrint: nil)
            try check(db.reviewedToday() == 1)
        }
        r.userVerdict = nil
        try db.upsert(r, featurePrint: nil)
        try check(db.reviewedToday() == 0)
    }
}
