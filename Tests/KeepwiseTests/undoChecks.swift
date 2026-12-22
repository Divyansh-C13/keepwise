import Foundation
import KeepwiseCore

func undoChecks() throws {
    try moveReceiptChecks()
    try restoreLibraryChecks()
    try withScratchFolder { root in
        let db = try Database(url: root.appendingPathComponent("test.sqlite"))
        let log = root.appendingPathComponent("log.json")
        let moves = ["clean", "conflict", "missing"].map {
            LibraryActions.Move(from: root.appendingPathComponent($0).path, to: root.appendingPathComponent($0 + "-moved").path)
        }
        try JSONEncoder().encode(moves).write(to: log)
        for path in [moves[0].to, moves[1].from, moves[1].to] {
            try Data([1]).write(to: URL(fileURLWithPath: path))
        }
        // Legacy logs have no receipt hash. A verified library record is needed.
        let indexedURL = URL(fileURLWithPath: moves[0].to)
        var indexed = MediaRecord(file: indexedURL, kind: .photo, digest: try Hashing.sha256(of: indexedURL), size: 1)
        indexed.movedTo = indexedURL.path
        try db.upsert(indexed, featurePrint: nil)
        let r = try LibraryActions.undoMoves(log: log, db: db)
        check(r.restoredPaths == [moves[0].from] && r.skipped.count == 2)
        try check(LibraryActions.undoMoves(log: log, db: db).restored == 0)
        check(FileManager.default.fileExists(atPath: moves[1].to))
    }

    // Putting files back from the junk folder strengthens the keep model, but is never described as files you kept,
    // and alone never produces a "You kept N of N" suggestion.
    try withScratchFolder { root in
        let db = try Database(url: root.appendingPathComponent("learn.sqlite"))
        let camera = root.appendingPathComponent("Camera")
        let recs = (0..<10).map { MediaRecord(file: camera.appendingPathComponent("IMG_\($0).jpg"), kind: .photo, digest: "img\($0)", size: 100) }
        for r in recs { try db.upsert(r, featurePrint: nil) }
        let key = "folder:" + camera.path

        Learning.recordRestoreBatch(db: db, records: Array(recs[0..<2]))
        var c = Learning.loadPriors(db: db)[key]
        check(c == LearnedCount(keep: 6, junk: 0, restored: 6))
        check(c?.chosenTotal == 0 && c?.putBack == 2)
        check(Learning.suggestionDetails(db: db).allSatisfy { $0.key != key })
        let (boost, why) = Learning.prior(for: recs[5], priors: Learning.loadPriors(db: db))
        check(boost > 0)
        check(why == "you put back 2 files in …/Camera")

        // Real verdicts still count, and only they appear in the wording.
        Learning.recordBatch(db: db, changes: recs[2..<7].map { ($0, .keep) })
        c = Learning.loadPriors(db: db)[key]
        check(c?.chosenKeep == 5 && c?.chosenTotal == 5)
        let s = Learning.suggestionDetails(db: db).first { $0.key == key }
        check(s?.labelled == 5 && s?.agreeing == 5 && s?.verdict == .keep)
        check(s?.description.hasPrefix("You kept 5 of 5 files in …/Camera") == true)
        check(Learning.prior(for: recs[8], priors: Learning.loadPriors(db: db)).1 == "you kept 5 of 5 in …/Camera and put back 2")
    }

    // Two rules about the very same files (all WhatsApp files, all in one folder) make one suggestion, not two.
    try withScratchFolder { root in
        let db = try Database(url: root.appendingPathComponent("same.sqlite"))
        let folder = root.appendingPathComponent("WhatsApp Images")
        let recs = (0..<9).map {
            var r = MediaRecord(file: folder.appendingPathComponent("IMG-20240112-WA000\($0).jpg"), kind: .photo, digest: "wa\($0)", size: 100)
            r.heuristics = HeuristicRules.evaluate(r)
            return r
        }
        for r in recs { try db.upsert(r, featurePrint: nil) }
        Learning.recordBatch(db: db, changes: recs[0..<6].map { ($0, .junk) })
        let priors = Learning.loadPriors(db: db)
        check(priors["source:whatsapp"]?.junk == 6 && priors["folder:" + folder.path]?.junk == 6)
        check(Learning.suggestionDetails(db: db).map(\.key) == ["folder:" + folder.path])
    }

    // Upgrading an older library: keeps beyond the user's actual verdicts become put-back bonus.
    try withScratchFolder { root in
        let db = try Database(url: root.appendingPathComponent("legacy.sqlite"))
        let folder = root.appendingPathComponent("Downloads")
        var recs = (0..<4).map { MediaRecord(file: folder.appendingPathComponent("f\($0).jpg"), kind: .photo, digest: "f\($0)", size: 10) }
        recs[0].userVerdict = .keep
        for r in recs { try db.upsert(r, featurePrint: nil) }
        let key = "folder:" + folder.path
        try db.exec("CREATE TABLE priors(key TEXT PRIMARY KEY, keep INTEGER NOT NULL DEFAULT 0, junk INTEGER NOT NULL DEFAULT 0)")
        try db.run("INSERT INTO priors(key, keep, junk) VALUES(?, 7, 0)", [key])   // 1 chosen keep + 2 put-backs × 3
        check(Learning.loadPriors(db: db)[key] == LearnedCount(keep: 7, junk: 0, restored: 6))
        check(Learning.suggestionDetails(db: db).allSatisfy { $0.key != key })
    }
}
