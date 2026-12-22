import Foundation
import KeepwiseCore

/// The list index: what the app's counts and grid are answered from, so they never read the (much larger) records.
private func listIndexChecks() throws {
    try withScratchFolder { root in
        let url = root.appendingPathComponent("list.sqlite")
        let db = try Database(url: url)
        let paths = ["/top.jpg", "/Photos/a.jpg", "/Photos/2024/b.jpg", "/Photos-old/c.jpg", "/Photos!/d.jpg", "/Photos0/e.jpg"]
        for (i, p) in paths.enumerated() {
            var r = MediaRecord(file: URL(fileURLWithPath: p), kind: .photo, digest: "s\(i)", size: Int64(100 + i))
            r.userVerdict = i % 2 == 0 ? .keep : nil
            try db.upsert(r, featurePrint: nil)
        }
        // Same files and paths as the table, including a file at the top of a drive.
        let listed = try db.query("SELECT path FROM listing ORDER BY path").compactMap { $0["path"] as? String }
        check(listed == paths.sorted())
        // Every list column is really in the index: the plan never touches the table.
        let plan = try db.plan("SELECT \(Database.listColumns.joined(separator: ", ")) FROM listing WHERE verdict='keep' ORDER BY priority DESC")
        check(plan.contains { $0.contains("USING COVERING INDEX media_list") })
        check(try db.plan("SELECT folder, COUNT(*) FROM listing GROUP BY folder").allSatisfy { !$0.contains("TEMP B-TREE") })

        // Opened read-only (the MCP server): same listing.
        check(try Database(readOnly: url).query("SELECT COUNT(*) n FROM listing").first?["n"] as? Int64 == 6)

        // Narrowed to a folder: one range search, no neighbours ("/Photos-old", "/Photos!" sort in between), and undone again.
        try db.setListing(FolderScope.literalCondition("/Photos"))
        check(try db.query("SELECT path FROM listing ORDER BY path").compactMap { $0["path"] as? String } == ["/Photos/2024/b.jpg", "/Photos/a.jpg"])
        let scoped = try db.plan("SELECT COUNT(*) FROM listing")
        check(scoped.count == 1 && scoped[0].contains("SEARCH") && scoped[0].contains("COVERING INDEX media_list"))
        check(try db.folderStats().count == 6)   // the folder tree always shows everything
        try db.setListing()
        check(try db.query("SELECT COUNT(*) n FROM listing").first?["n"] as? Int64 == 6)

        // A library from before the index existed: same answers without it, built once, old indexes gone, first_seen filled in.
        let before = try db.folderStats()
        try db.exec("""
            DROP VIEW temp.listing; DROP INDEX media_list; CREATE INDEX app_facets ON media(verdict, size_bytes);
            CREATE INDEX media_folder ON media(folder); UPDATE media SET first_seen=NULL
            """)
        try db.setListing()
        check(try !db.hasListIndex() && db.folderStats() == before)
        try db.buildListIndex()
        try db.buildListIndex()   // again: no harm
        check(try db.hasListIndex() && db.folderStats() == before)
        check(try db.query("SELECT 1 FROM sqlite_master WHERE name IN ('app_facets','media_folder','media_scores')").isEmpty)
        check(try db.query("SELECT 1 FROM media WHERE first_seen IS NULL OR first_seen <> CAST(strftime('%s',scanned_at) AS REAL)").isEmpty)
        // Columns changed in a later version: rebuilt on the next open.
        try db.exec("DROP VIEW temp.listing; DROP INDEX media_list; CREATE INDEX media_list ON media(folder, verdict)")
        check(try !db.hasListIndex())
        check(try Database(url: url).hasListIndex())
        try db.setListing()

        // Files that arrive after a folder was reviewed are new; the ones already there aren't.
        try db.markFolderReviewed("/Photos")
        check(try db.folderStats().allSatisfy { $0.newSinceReview == 0 })
        try db.run("UPDATE folder_reviews SET review_time=review_time-100 WHERE path='/Photos/2024'")
        check(try db.folderStats().first { $0.path == "/Photos/2024" }?.newSinceReview == 1)
        check(try db.query("SELECT path FROM listing AS media WHERE " + FolderScope.fresh("media")).compactMap { $0["path"] as? String } == ["/Photos/2024/b.jpg"])
    }
}

/// A query stops when its task is cancelled (clicking on to another list), and the connection still works after.
func cancelledQueryChecks() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("kw-cancel-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let url = dir.appendingPathComponent("c.sqlite")
    let long = "WITH RECURSIVE c(n) AS (SELECT 1 UNION ALL SELECT n+1 FROM c WHERE n < 2000000000) SELECT COUNT(*) n FROM c"
    let task = Task.detached { () -> Bool in
        let db = try Database(url: url)
        do { _ = try db.stoppingWhenCancelled { try db.query(long) }; return false } catch is CancellationError {}
        return try db.query("SELECT 1 AS one").first?["one"] as? Int64 == 1
    }
    try await Task.sleep(for: .milliseconds(150))
    let asked = Date()
    task.cancel()
    check(try await task.value)
    check(Date().timeIntervalSince(asked) < 2)
}

func perfChecks() throws {
    try listIndexChecks()
    // 1. FolderScope range query avoids prefix collisions (/Photos vs /PhotosBackup) and handles "/"
    try withScratchFolder { root in
        let db = try Database(url: root.appendingPathComponent("scope.sqlite"))
        let files = [
            "/Photos/a.jpg",
            "/Photos/2024/b.jpg",
            "/PhotosBackup/c.jpg",
            "/Photos-old/d.jpg",
            "/Photos2/e.jpg",
        ]
        for (i, p) in files.enumerated() {
            let r = MediaRecord(file: URL(fileURLWithPath: p), kind: .photo, digest: "sha\(i)", size: 100)
            try db.upsert(r, featurePrint: nil)
        }
        let (cond, args) = FolderScope.condition("/Photos")
        let matched = try db.query("SELECT path FROM media WHERE \(cond) ORDER BY path", args).compactMap { $0["path"] as? String }
        check(matched == ["/Photos/2024/b.jpg", "/Photos/a.jpg"])

        // Literal condition view works identically
        try db.exec("CREATE TEMP VIEW scoped_v AS SELECT path FROM media WHERE \(FolderScope.literalCondition("/Photos"))")
        let viewMatched = try db.query("SELECT path FROM scoped_v ORDER BY path").compactMap { $0["path"] as? String }
        check(viewMatched == ["/Photos/2024/b.jpg", "/Photos/a.jpg"])

        // Root "/" matches every absolute path
        let (rootCond, rootArgs) = FolderScope.condition("/")
        let rootMatched = try db.query("SELECT path FROM media WHERE \(rootCond)", rootArgs)
        check(rootMatched.count == files.count)

        check(FolderScope.isInside("/Photos/2024", "/Photos/"))
        check(FolderScope.isInside("/Photos", "/Photos/"))
        check(!FolderScope.isInside("/PhotosBackup", "/Photos"))

        // 2. folderStats excludes missing and moved_to records
        try db.modify("/Photos/a.jpg") { $0.movedTo = "/Moved/a.jpg" }
        try db.modify("/Photos/2024/b.jpg") { $0.missing = true }
        let stats = try db.folderStats()
        check(!stats.contains { $0.path == "/Photos" || $0.path == "/Photos/2024" })
        check(stats.contains { $0.path == "/PhotosBackup" && $0.files == 1 && $0.bytes == 100 })
    }

    // 3. Geocache negative caching distinguishes cached empty result (.none) from never-queried (.miss)
    try withScratchFolder { root in
        let db = try Database(url: root.appendingPathComponent("geo.sqlite"))
        if case .miss = try db.cachedPlaceLookup(key: "0.000,10.000") {} else { check(false) }
        try db.cacheNoPlace(key: "0.000,10.000")
        if case .none = try db.cachedPlaceLookup(key: "0.000,10.000") {} else { check(false) }
        check(try db.cachedPlace(key: "0.000,10.000") == nil)
        let place = PlaceInfo(name: "Beach", locality: "Goa", subLocality: nil, adminArea: "Goa", country: "India", formatted: "Beach, Goa, India")
        try db.cachePlace(key: "15.299,74.124", place)
        if case .hit(let p) = try db.cachedPlaceLookup(key: "15.299,74.124") {
            check(p.locality == "Goa")
        } else { check(false) }
    }

    // 4. PeopleEngine: model filtering, missing/moved exclusion, empty name guard, unnamed merge status, importPeople composite keys
    try withScratchFolder { root in
        let db = try Database(url: root.appendingPathComponent("people.sqlite"))
        // Empty name must throw instead of inserting blank person
        var threw = false
        do { _ = try db.ensurePerson(named: "   ") } catch { threw = true }
        check(threw)

        // Two unnamed clusters merged must remain status='cluster' (not promoted to 'confirmed')
        try db.run("INSERT INTO persons(name, aliases, core, policy, created_at) VALUES(NULL, '[]', 0, 'auto', '2026-01-01T00:00:00Z')")
        let u1 = try db.query("SELECT last_insert_rowid() id").first?["id"] as? Int64 ?? 0
        try db.run("INSERT INTO persons(name, aliases, core, policy, created_at) VALUES(NULL, '[]', 0, 'auto', '2026-01-01T00:00:00Z')")
        let u2 = try db.query("SELECT last_insert_rowid() id").first?["id"] as? Int64 ?? 0
        try db.run("INSERT INTO faces(sha256, x, y, w, h, quality, pixels, person_id, status) VALUES('s1', 0.1, 0.1, 0.2, 0.2, 0.8, 100, ?, 'cluster')", [u1])
        try PeopleEngine.merge(u1, into: u2, db: db)
        let mergedStatus = try db.query("SELECT status FROM faces WHERE sha256='s1'").first?["status"] as? String
        check(mergedStatus == "cluster")

        // Mixed emb_model embeddings must NOT be mixed, and missing/moved records excluded from photo_count
        let db2 = try Database(url: root.appendingPathComponent("people2.sqlite"))
        let pA = try db2.ensurePerson(named: "Alice")
        var activeRec = MediaRecord(file: root.appendingPathComponent("active.jpg"), kind: .photo, digest: "active_sha", size: 100)
        activeRec.vision.faceCount = 1
        var movedRec = MediaRecord(file: root.appendingPathComponent("moved.jpg"), kind: .photo, digest: "moved_sha", size: 100)
        movedRec.vision.faceCount = 1
        movedRec.movedTo = "/Moved/moved.jpg"
        let docRec = MediaRecord(file: root.appendingPathComponent("doc.pdf"), kind: .document, digest: "doc_sha", size: 100)
        try db2.upsert(activeRec, featurePrint: nil)
        try db2.upsert(movedRec, featurePrint: nil)
        try db2.upsert(docRec, featurePrint: nil)

        let v1: [Float] = [1, 0, 0, 0]
        let vSame: [Float] = [1, 0, 0, 0]
        try db2.run("INSERT INTO faces(sha256, x, y, w, h, quality, pixels, embedding, emb_model, person_id, person, status) VALUES('active_sha', 0.1, 0.1, 0.2, 0.2, 0.9, 100, ?, 'w600k_r50/2', ?, 'Alice', 'confirmed')", [FaceEmbedder.encode(v1), pA.id])
        // Different model with identical vector must NOT auto-match when running under w600k_r50/2
        var otherRec = MediaRecord(file: root.appendingPathComponent("other.jpg"), kind: .photo, digest: "other_sha", size: 100)
        otherRec.vision.faceCount = 1
        try db2.upsert(otherRec, featurePrint: nil)
        try db2.run("INSERT INTO faces(sha256, x, y, w, h, quality, pixels, embedding, emb_model) VALUES('other_sha', 0.1, 0.1, 0.2, 0.2, 0.9, 100, ?, 'w600k_mbf/2')", [FaceEmbedder.encode(vSame)])
        try db2.run("INSERT INTO faces(sha256, x, y, w, h, quality, pixels, embedding, emb_model, person_id, person, status) VALUES('moved_sha', 0.1, 0.1, 0.2, 0.2, 0.9, 100, ?, 'w600k_r50/2', ?, 'Alice', 'confirmed')", [FaceEmbedder.encode(v1), pA.id])

        _ = try PeopleEngine.run(db: db2, model: "w600k_r50/2")
        let otherStatus = try db2.query("SELECT status FROM faces WHERE sha256='other_sha'").first?["status"] as? String
        check(otherStatus == nil)
        let aliceAfter = try db2.person(id: pA.id)
        check(aliceAfter?.photoCount == 1)
        // Non-photo 0-face record keeps recognizedPeople == nil (not rewritten to [])
        let docAfter = try db2.record(path: docRec.path)
        check(docAfter?.recognizedPeople == nil)

        // importPeople composite key allows two people from the same group photo
        let src = try Database(url: root.appendingPathComponent("src.sqlite"))
        let dst = try Database(url: root.appendingPathComponent("dst.sqlite"))
        let s1 = try src.ensurePerson(named: "Maya")
        let s2 = try src.ensurePerson(named: "Rohan")
        try src.run("INSERT INTO faces(sha256, x, y, w, h, quality, pixels, embedding, emb_model, person_id, person, status) VALUES('group_sha', 0.1, 0.1, 0.2, 0.2, 0.9, 100, ?, 'w600k_r50/2', ?, 'Maya', 'confirmed')", [FaceEmbedder.encode(v1), s1.id])
        try src.run("INSERT INTO faces(sha256, x, y, w, h, quality, pixels, embedding, emb_model, person_id, person, status) VALUES('group_sha', 0.5, 0.1, 0.2, 0.2, 0.9, 100, ?, 'w600k_r50/2', ?, 'Rohan', 'confirmed')", [FaceEmbedder.encode([0, 1, 0, 0]), s2.id])
        let (impPeople, impRefs) = try PeopleEngine.importPeople(from: src, into: dst)
        check(impPeople == 2 && impRefs == 2)
    }

    // 5. Chapters: do not bridge multi-year empty gaps into a single chapter and exclude moved/missing files
    try withScratchFolder { root in
        let db = try Database(url: root.appendingPathComponent("chapters.sqlite"))
        let iso = ISO8601DateFormatter()
        let place = PlaceInfo(name: "Center", locality: "Pune", subLocality: nil, adminArea: "MH", country: "India", formatted: "Pune, India")
        // 3 photos in 2020-01 and 3 photos in 2024-01 (4-year gap) -> must NOT form a 49-month chapter!
        for (i, ds) in ["2020-01-05T10:00:00Z", "2020-01-10T10:00:00Z", "2020-01-15T10:00:00Z",
                        "2024-01-05T10:00:00Z", "2024-01-10T10:00:00Z", "2024-01-15T10:00:00Z"].enumerated() {
            var r = MediaRecord(file: root.appendingPathComponent("c\(i).jpg"), kind: .photo, digest: "ch\(i)", size: 100)
            r.bestDate = iso.date(from: ds)
            r.place = place
            try db.upsert(r, featurePrint: nil)
        }
        check(Chapters.compute(db: db, minMonths: 3, minPhotosPerMonth: 3).isEmpty)

        // 3 consecutive months -> 1 valid chapter
        for m in ["2024-02", "2024-03"] {
            for d in ["05", "10", "15"] {
                var r = MediaRecord(file: root.appendingPathComponent("c_\(m)_\(d).jpg"), kind: .photo, digest: "ch_\(m)_\(d)", size: 100)
                r.bestDate = iso.date(from: "\(m)-\(d)T10:00:00Z")
                r.place = place
                try db.upsert(r, featurePrint: nil)
            }
        }
        let chs = Chapters.compute(db: db, minMonths: 3, minPhotosPerMonth: 3)
        check(chs.count == 1 && chs[0].city == "Pune" && chs[0].count == 9)

        // Streaming rebuildSearchIndex succeeds and preserves FTS results
        try db.rebuildSearchIndex()
        check(try !db.search("Pune").isEmpty)
    }

    // 6. AIPipeline.eligibleSQL matches eligibleForCheck and Learning.recordBatch updates priors in one pass
    try withScratchFolder { root in
        let db = try Database(url: root.appendingPathComponent("elig.sqlite"))
        let normal = MediaRecord(file: root.appendingPathComponent("ok.jpg"), kind: .photo, digest: "ok_sha", size: 1000)
        var secret = MediaRecord(file: root.appendingPathComponent("secret.jpg"), kind: .photo, digest: "sec_sha", size: 1000)
        secret.sensitive = true
        var locked = MediaRecord(file: root.appendingPathComponent("bank.pdf"), kind: .document, digest: "lock_sha", size: 1000)
        var lockedContent = FileContent()
        lockedContent.locked = true
        locked.content = lockedContent
        let empty = MediaRecord(file: root.appendingPathComponent("empty.txt"), kind: .text, digest: "emp_sha", size: 0)
        let cloud = MediaRecord(file: root.appendingPathComponent("cloud.jpg"), kind: .photo, digest: "cloud:123", size: 1000)
        var done = MediaRecord(file: root.appendingPathComponent("done.jpg"), kind: .photo, digest: "done_sha", size: 1000)
        done.ai = AIResult()
        for r in [normal, secret, locked, empty, cloud, done] { try db.upsert(r, featurePrint: nil) }

        let sqlNew = try db.query("SELECT path FROM media WHERE \(AIPipeline.eligibleSQL(recheck: false))").compactMap { $0["path"] as? String }
        check(sqlNew == [normal.path])
        let sqlRecheck = Set(try db.query("SELECT path FROM media WHERE \(AIPipeline.eligibleSQL(recheck: true))").compactMap { $0["path"] as? String })
        check(sqlRecheck == Set([normal.path, empty.path, done.path]))

        // Learning.recordBatch aggregates keep/junk deltas accurately
        Learning.recordBatch(db: db, changes: [(normal, .keep), (done, .keep), (empty, .junk)])
        let priors = Learning.loadPriors(db: db)
        let folderKey = "folder:" + root.path
        check(priors[folderKey]?.keep == 2 && priors[folderKey]?.junk == 1)
    }
}
