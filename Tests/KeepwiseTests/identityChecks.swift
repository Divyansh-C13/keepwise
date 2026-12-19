import Foundation
import KeepwiseCore

/// AI results are remembered by file content, and a drive that comes back under another name keeps its rows.
func identityChecks() throws {
    func analysed(_ path: String, digest: String, reasons: [String], at date: Date = Date()) -> MediaRecord {
        var r = MediaRecord(file: URL(fileURLWithPath: path), kind: .photo, digest: digest, size: 10)
        var ai = AIResult()
        var d = DecisionSummary()
        d.keep = 0.9
        ai.decision = d
        ai.verdict = .keep
        ai.verdictReasons = reasons
        ai.analyzedAt = date
        r.ai = ai
        return r
    }

    // 1. A file whose row is gone (drive renamed, folder removed and added again) gets its AI result back for free.
    try withScratchFolder { root in
        let db = try Database(url: root.appendingPathComponent("id.sqlite"))
        let first = analysed("/Volumes/Seagate/Trip/a.jpg", digest: "sha-a", reasons: ["beach"])
        try db.upsert(first, featurePrint: nil)
        try db.deleteRecord(path: first.path)

        var fresh = MediaRecord(file: URL(fileURLWithPath: "/Volumes/Seagate 1/Trip/a.jpg"), kind: .photo, digest: "sha-a", size: 10)
        check(try LocalPipeline.reuseCachedAnalysis(&fresh, db: db))
        check(fresh.ai?.verdictReasons == ["beach"])

        var other = MediaRecord(file: URL(fileURLWithPath: "/Volumes/Seagate 1/Trip/b.jpg"), kind: .photo, digest: "sha-b", size: 10)
        check(try !LocalPipeline.reuseCachedAnalysis(&other, db: db))
        check(other.ai == nil)

        // Online-only placeholders and folder units never match on their id.
        var cloud = analysed("/x/c.jpg", digest: "cloud:1", reasons: ["cloud"])
        try db.upsert(cloud, featurePrint: nil)
        cloud.ai = nil
        cloud.path = "/y/c.jpg"
        check(try !LocalPipeline.reuseCachedAnalysis(&cloud, db: db))

        // A failed analysis (no decision, no description) is not remembered.
        var failed = MediaRecord(file: URL(fileURLWithPath: "/x/f.jpg"), kind: .photo, digest: "sha-f", size: 10)
        var bad = AIResult()
        bad.errors = ["quota"]
        failed.ai = bad
        try db.upsert(failed, featurePrint: nil)
        var copy = MediaRecord(file: URL(fileURLWithPath: "/y/f.jpg"), kind: .photo, digest: "sha-f", size: 10)
        check(try !LocalPipeline.reuseCachedAnalysis(&copy, db: db))

        // A newer analysis replaces the remembered one; an older one doesn't.
        try db.upsert(analysed("/z/a.jpg", digest: "sha-a", reasons: ["newer"], at: Date().addingTimeInterval(120)), featurePrint: nil)
        try db.upsert(analysed("/w/a.jpg", digest: "sha-a", reasons: ["stale"], at: Date(timeIntervalSince1970: 1_000_000)), featurePrint: nil)
        var again = MediaRecord(file: URL(fileURLWithPath: "/v/a.jpg"), kind: .photo, digest: "sha-a", size: 10)
        check(try LocalPipeline.reuseCachedAnalysis(&again, db: db))
        check(again.ai?.verdictReasons == ["newer"])

        // A record that already has its own result keeps it.
        var own = analysed("/u/a.jpg", digest: "sha-a", reasons: ["own"])
        check(try !LocalPipeline.reuseCachedAnalysis(&own, db: db))
        check(own.ai?.verdictReasons == ["own"])
    }

    // 2. Libraries made before this change are filled in when opened.
    try withScratchFolder { root in
        let url = root.appendingPathComponent("old.sqlite")
        do {
            let db = try Database(url: url)
            try db.upsert(analysed("/Volumes/Seagate/a.jpg", digest: "sha-old", reasons: ["old"]), featurePrint: nil)
            try db.exec("DELETE FROM analysis; DELETE FROM meta WHERE key='analysis_backfill';")
        }
        let db = try Database(url: url)
        var fresh = MediaRecord(file: URL(fileURLWithPath: "/Volumes/Photos/a.jpg"), kind: .photo, digest: "sha-old", size: 10)
        check(try LocalPipeline.reuseCachedAnalysis(&fresh, db: db))
        check(fresh.ai?.verdictReasons == ["old"])
    }

    // 3. A drive that comes back under another name: its rows, choices and links follow it.
    func driveFixture(_ root: URL, sizes: [String: Int] = ["a.jpg": 10, "b.jpg": 10]) throws -> (Database, String, URL) {
        let db = try Database(url: root.appendingPathComponent("drive.sqlite"))
        let mount = root.appendingPathComponent("Photos", isDirectory: true)
        try FileManager.default.createDirectory(at: mount.appendingPathComponent("Trip"), withIntermediateDirectories: true)
        for (name, size) in sizes {
            try Data(repeating: 7, count: size).write(to: mount.appendingPathComponent("Trip/" + name))
        }
        let old = "/Volumes/Gone-" + UUID().uuidString
        var a = analysed(old + "/Trip/a.jpg", digest: "sha-a", reasons: ["beach"])
        a.userVerdict = .keep
        a.userTags = ["family"]
        var b = MediaRecord(file: URL(fileURLWithPath: old + "/Trip/b.jpg"), kind: .photo, digest: "sha-b", size: 10)
        b.exactDuplicateOf = a.path
        try db.upsert(a, featurePrint: Data([1, 2, 3]))
        try db.upsert(b, featurePrint: nil)
        try db.saveEmbedding(path: a.path, model: "m", vector: [1, 2])
        try db.run("INSERT INTO folder_reviews(path, reviewed_at, files) VALUES(?, '2026-12-13T00:00:00Z', 2)", [old + "/Trip"])
        try db.exec("CREATE TABLE IF NOT EXISTS priors(key TEXT PRIMARY KEY, keep INTEGER NOT NULL DEFAULT 0, junk INTEGER NOT NULL DEFAULT 0, restored INTEGER NOT NULL DEFAULT 0)")
        try db.run("INSERT INTO priors(key, keep, junk) VALUES(?, 3, 0)", ["folder:" + old + "/Trip"])
        try VolumeMap.remember(db: db, volumeID: "VOL-1", mount: old, isMounted: { _ in false })
        return (db, old, mount)
    }

    try withScratchFolder { root in
        let (db, old, mount) = try driveFixture(root)
        let firstSeen = try db.query("SELECT first_seen FROM media WHERE path=?", [old + "/Trip/a.jpg"]).first?["first_seen"] as? Double
        let result = try VolumeMap.reconcile(db: db, root: mount.path, volumeID: "VOL-1", isMounted: { _ in false })
        check(result?.from == old && result?.to == mount.path && result?.files == 2)
        let newA = mount.path + "/Trip/a.jpg", newB = mount.path + "/Trip/b.jpg"
        let a = try db.record(path: newA)
        check(a?.path == newA && a?.folder == mount.path + "/Trip")
        check(a?.userVerdict == .keep && a?.userTags == ["family"] && a?.ai?.verdictReasons == ["beach"])
        check(try db.record(path: old + "/Trip/a.jpg") == nil)
        check(try db.record(path: newB)?.exactDuplicateOf == newA)
        check(try db.query("SELECT exact_dup_of FROM media WHERE path=?", [newB]).first?["exact_dup_of"] as? String == newA)
        check(try db.featurePrint(path: newA) == Data([1, 2, 3]))
        check(try db.query("SELECT first_seen FROM media WHERE path=?", [newA]).first?["first_seen"] as? Double == firstSeen)
        check(try db.query("SELECT 1 FROM embeddings WHERE path=?", [newA]).count == 1)
        check(try db.query("SELECT 1 FROM folder_reviews WHERE path=?", [mount.path + "/Trip"]).count == 1)
        check(try db.query("SELECT keep FROM priors WHERE key=?", ["folder:" + mount.path + "/Trip"]).first?["keep"] as? Int64 == 3)
        check(try db.query("SELECT 1 FROM priors WHERE key=?", ["folder:" + old + "/Trip"]).isEmpty)
        check(try VolumeMap.mount(db: db, volumeID: "VOL-1") == mount.path)
        check(try !db.search("family").isEmpty)
        // Second time there is nothing to do.
        check(try VolumeMap.reconcile(db: db, root: mount.path, volumeID: "VOL-1", isMounted: { _ in false }) == nil)
    }

    // 4. Same volume id but the old name is still plugged in (a byte-for-byte clone): leave both alone.
    try withScratchFolder { root in
        let (db, old, mount) = try driveFixture(root)
        check(try VolumeMap.reconcile(db: db, root: mount.path, volumeID: "VOL-1", isMounted: { $0 == old }) == nil)
        check(try db.record(path: old + "/Trip/a.jpg") != nil)
        // ...and the clone doesn't take over the remembered mount point.
        try VolumeMap.remember(db: db, volumeID: "VOL-1", mount: mount.path, isMounted: { $0 == old })
        check(try VolumeMap.mount(db: db, volumeID: "VOL-1") == old)
    }

    // 5. Same volume id but different files (reformatted, or the id was reused): leave the rows alone.
    try withScratchFolder { root in
        let (db, old, mount) = try driveFixture(root, sizes: ["a.jpg": 99, "b.jpg": 98])
        check(try VolumeMap.reconcile(db: db, root: mount.path, volumeID: "VOL-1", isMounted: { _ in false }) == nil)
        check(try db.record(path: old + "/Trip/a.jpg") != nil)
    }

    // 6. Files already scanned under the new name (before this fix) merge: your choices win, no duplicate rows.
    try withScratchFolder { root in
        let (db, _, mount) = try driveFixture(root)
        let newA = mount.path + "/Trip/a.jpg"
        try db.upsert(MediaRecord(file: URL(fileURLWithPath: newA), kind: .photo, digest: "sha-a", size: 10), featurePrint: nil)
        let result = try VolumeMap.reconcile(db: db, root: mount.path, volumeID: "VOL-1", isMounted: { _ in false })
        check(result?.files == 2)
        let a = try db.record(path: newA)
        check(a?.userVerdict == .keep && a?.userTags == ["family"] && a?.ai?.verdictReasons == ["beach"])
        check(try db.query("SELECT COUNT(*) AS n FROM media").first?["n"] as? Int64 == 2)
        check(try db.query("SELECT 1 FROM embeddings WHERE path=?", [newA]).count == 1)
    }
}
