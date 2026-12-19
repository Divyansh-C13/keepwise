import Foundation
import KeepwiseCore

func historyChecks() throws {
    try withScratchFolder { root in
        let db = try Database(url: root.appendingPathComponent("x.sqlite"))
        let r = MediaRecord(file: root.appendingPathComponent("a"), kind: .photo, digest: "a", size: 3)
        try db.upsert(r, featurePrint: nil)
        _ = try Learning.setVerdict(db: db, path: r.path, verdict: .keep)
        let first = try db.recentChoices()[0]
        _ = try Learning.setVerdict(db: db, path: r.path, verdict: .junk)
        do { try db.undoChoice(first); fatalError("stale undo") } catch is DBError {}
        try db.undoChoice(db.recentChoices()[0])
        try check(db.record(path: r.path)?.userVerdict == .keep)
        try check(db.recentChoices().count == 3)
    }
}
