import Foundation
import KeepwiseCore

/// Step 5: the library stays small. Rebuildable data (duplicate-finding prints) lives in a cache file that backups
/// skip; files gone for months are tidied away (your choices kept for if they come back); a nightly snapshot is kept,
/// and optionally copied to a folder you choose.
func hygieneChecks() throws {
    let fm = FileManager.default
    try withScratchFolder { scratch in
        let base = URL(fileURLWithPath: realpath(scratch.path, nil).map { p in defer { free(p) }; return String(cString: p) } ?? scratch.path)
        let dbURL = base.appendingPathComponent("lib.sqlite")
        let cacheURL = base.appendingPathComponent("lib-cache.db")
        var db = try Database(url: dbURL)
        check(fm.fileExists(atPath: cacheURL.path))

        // Prints go to the cache, keyed by content: a copy of the same photo shares one; a move keeps it.
        let print = Data(repeating: 7, count: 4000)
        let a = MediaRecord(file: base.appendingPathComponent("A/a.jpg"), kind: .photo, digest: "sha-a", size: 3)
        try db.upsert(a, featurePrint: print)
        try db.upsert(MediaRecord(file: base.appendingPathComponent("B/a copy.jpg"), kind: .photo, digest: "sha-a", size: 3), featurePrint: nil)
        check(try db.featurePrint(path: a.path) == print)
        check(try db.featurePrint(path: base.appendingPathComponent("B/a copy.jpg").path) == print)
        check(try db.query("SELECT 1 FROM main.media WHERE featureprint IS NOT NULL").isEmpty)
        try db.upsert(a, featurePrint: nil)                       // a later save without a print keeps it
        check(try db.featurePrint(path: a.path) == print)

        // Backups and snapshots leave the cache out, so they stay small.
        let backup = try db.backup(reason: "test")
        let copy = try Database(url: backup)
        check(try copy.query("SELECT 1 FROM main.media WHERE featureprint IS NOT NULL").isEmpty)
        check(try copy.query("SELECT 1 FROM main.sqlite_master WHERE name='prints'").isEmpty)

        // An older library: prints still inside the main file move to the cache on open.
        let b = MediaRecord(file: base.appendingPathComponent("A/b.jpg"), kind: .photo, digest: "sha-b", size: 3)
        try db.upsert(b, featurePrint: nil)
        try db.run("UPDATE main.media SET featureprint=? WHERE path=?", [Data(repeating: 9, count: 10), b.path])
        try db.run("DELETE FROM meta WHERE key='prints_moved'")
        db = try Database(url: dbURL)
        check(try db.featurePrint(path: b.path) == Data(repeating: 9, count: 10))
        check(try db.query("SELECT 1 FROM main.media WHERE featureprint IS NOT NULL").isEmpty)

        // The cache file is lost: photos are marked for a fresh local look on the next scan, which rebuilds the prints
        // (no AI cost: AI results, choices and the rest are carried over).
        try fm.removeItem(at: cacheURL)
        for ext in ["-wal", "-shm"] { try? fm.removeItem(atPath: cacheURL.path + ext) }
        db = try Database(url: dbURL)
        check(try db.featurePrint(path: a.path) == nil)
        check(try db.query("SELECT 1 FROM main.media WHERE kind='photo' AND engine_version <> 0").isEmpty)

        // Files gone for months: tidied away, choices kept for if they come back. Recent ones, set-aside ones,
        // ones that are back on disk, and ones on drives that aren't plugged in stay.
        let now = Date()
        func gone(_ path: String, days: Double, verdict: Verdict? = nil, movedTo: String? = nil) throws {
            var r = MediaRecord(file: URL(fileURLWithPath: path), kind: .photo, digest: "sha-" + (path as NSString).lastPathComponent, size: 3)
            r.missing = true
            r.userVerdict = verdict
            r.movedTo = movedTo
            try db.upsert(r, featurePrint: nil)
            try db.run("UPDATE media SET missing_since=? WHERE path=?", [now.timeIntervalSince1970 - days * 86400, path])
        }
        let old = base.appendingPathComponent("Old/old.jpg").path
        try gone(old, days: 200, verdict: .keep)
        try gone(base.appendingPathComponent("Old/recent.jpg").path, days: 10)
        try gone(base.appendingPathComponent("Old/aside.jpg").path, days: 400, movedTo: base.appendingPathComponent("Set aside/aside.jpg").path)
        let back = base.appendingPathComponent("Old/back.jpg")
        try gone(back.path, days: 300)
        try fm.createDirectory(at: back.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([1]).write(to: back)
        try gone("/Volumes/NotPluggedIn-PS/x.jpg", days: 900)
        var ai = AIResult(); var d = DecisionSummary(); d.keep = 0.6; ai.decision = d
        try db.run("INSERT INTO analysis(content_id, ai, analyzed_at) VALUES('sha-old.jpg', ?, '2026-01-01T00:00:00Z')",
                   [String(data: try Database.encoder.encode(ai), encoding: .utf8)!])

        let tidied = try Maintenance.pruneLongMissing(db: db, olderThanDays: 180, now: now)
        check(tidied == 1)
        check(try db.record(path: old) == nil)
        check(try db.record(path: base.appendingPathComponent("Old/recent.jpg").path) != nil)
        check(try db.record(path: base.appendingPathComponent("Old/aside.jpg").path) != nil)
        check(try db.record(path: back.path) != nil)
        check(try db.record(path: "/Volumes/NotPluggedIn-PS/x.jpg") != nil)
        check(try db.cachedAnalysis("sha-old.jpg") != nil)
        var returned = MediaRecord(file: URL(fileURLWithPath: old), kind: .photo, digest: "sha-old.jpg", size: 3)
        check(try LocalPipeline.restoreRemovedChoices(&returned, db: db) && returned.userVerdict == .keep)

        // A file newly found missing gets today's date; a file back again loses it.
        var r = MediaRecord(file: base.appendingPathComponent("Old/new.jpg"), kind: .photo, digest: "sha-new", size: 3)
        try db.upsert(r, featurePrint: nil)
        r.missing = true
        try db.upsert(r, featurePrint: nil)
        let since = try db.query("SELECT missing_since FROM media WHERE path=?", [r.path]).first?["missing_since"] as? Double
        check(since.map { abs($0 - Date().timeIntervalSince1970) < 60 } ?? false)
        try db.upsert(r, featurePrint: nil)
        check(try db.query("SELECT missing_since FROM media WHERE path=?", [r.path]).first?["missing_since"] as? Double == since)
        r.missing = nil
        try db.upsert(r, featurePrint: nil)
        check(try db.query("SELECT missing_since FROM media WHERE path=?", [r.path]).first?["missing_since"] == nil)

        // Prints nothing points to any more are dropped.
        try db.upsert(MediaRecord(file: base.appendingPathComponent("A/c.jpg"), kind: .photo, digest: "sha-c", size: 3),
                      featurePrint: Data([1, 2]))
        try db.deleteRecord(path: base.appendingPathComponent("A/c.jpg").path)
        check(try Maintenance.pruneOrphanPrints(db: db) == 1)

        // Safety copies: only the newest is kept, whatever it was made for. Copies from before the rename count by
        // date, not by name ("photosense-…" sorts after "keepwise-…"), and unfinished copies are cleared.
        let backupsDir = dbURL.deletingLastPathComponent().appendingPathComponent("backups")
        for old in ["photosense-20261219-113013-744-EAD8-before-scan.sqlite", "photosense-20261204-before-people.sqlite"] {
            try Data("old".utf8).write(to: backupsDir.appendingPathComponent(old))
        }
        let stale = backupsDir.appendingPathComponent(".stale.sqlite"), busy = backupsDir.appendingPathComponent(".busy.sqlite")
        try Data("half".utf8).write(to: stale); try Data("half".utf8).write(to: busy)
        try fm.setAttributes([.modificationDate: Date().addingTimeInterval(-2 * 86400)], ofItemAtPath: stale.path)
        try Data("mine".utf8).write(to: backupsDir.appendingPathComponent("my-own.sqlite"))
        _ = try db.backup(reason: "before-reanalyse")
        let newestCopy = try db.backup(reason: "before-scan")
        check(fm.fileExists(atPath: newestCopy.path))
        check(try fm.contentsOfDirectory(atPath: backupsDir.path).filter { $0.hasSuffix(".sqlite") }.sorted()
              == [".busy.sqlite", newestCopy.lastPathComponent, "my-own.sqlite"].sorted())

        // The daily copy keeps only the newest by default.
        let oneDir = base.appendingPathComponent("one")
        for day in 0..<3 { _ = try Maintenance.snapshot(db: db, copyTo: oneDir, now: now.addingTimeInterval(Double(day - 30) * 86400)) }
        check(try fm.contentsOfDirectory(atPath: oneDir.path).filter { $0.hasSuffix(".sqlite") }.count == 1)
        check(try fm.contentsOfDirectory(atPath: backupsDir.appendingPathComponent("nightly").path).filter { $0.hasSuffix(".sqlite") }.count == 1)

        // A longer history can still be asked for: one per day, here and in the folder you chose.
        let away = base.appendingPathComponent("Google Drive/Keepwise backups")
        for day in 0..<9 {
            let when = now.addingTimeInterval(Double(day - 9) * 86400)
            let s = try Maintenance.snapshot(db: db, copyTo: away, keep: 7, now: when)
            check(fm.fileExists(atPath: s.local.path) && s.copied.map { fm.fileExists(atPath: $0.path) } == true)
        }
        let nightly = dbURL.deletingLastPathComponent().appendingPathComponent("backups/nightly")
        check(try fm.contentsOfDirectory(atPath: nightly.path).filter { $0.hasSuffix(".sqlite") }.count == 7)
        check(try fm.contentsOfDirectory(atPath: away.path).filter { $0.hasSuffix(".sqlite") }.count == 7)
        try Data("mine".utf8).write(to: away.appendingPathComponent("notes.txt"))   // other files there are left alone
        _ = try Maintenance.snapshot(db: db, copyTo: away, keep: 7, now: now)
        check(fm.fileExists(atPath: away.appendingPathComponent("notes.txt").path))
        check(try Database(url: try fm.contentsOfDirectory(at: away, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "sqlite" }.sorted { $0.path < $1.path }.last!).query("SELECT COUNT(*) AS n FROM media").first?["n"] as? Int64 ?? 0 > 0)

        // Due once a day.
        check(try Maintenance.isDue(db: db, now: now))
        try Maintenance.markRun(db: db, now: now)
        check(try !Maintenance.isDue(db: db, now: now.addingTimeInterval(3600)))
        check(try Maintenance.isDue(db: db, now: now.addingTimeInterval(21 * 3600)))
    }
}
