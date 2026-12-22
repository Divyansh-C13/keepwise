import Foundation

/// Recognises a drive by its volume UUID, so one that comes back under another name ("Seagate" renamed to "Photos",
/// or mounted as "Seagate 1") keeps its rows, your choices and its AI results instead of looking like a new drive.
///
/// The UUID is only a hint: a byte-for-byte clone carries the same one, and camera cards often have none. So rows are
/// moved only when the old mount point is not plugged in and the files are really there under the new name.
package enum VolumeMap {
    package struct Result: Equatable {
        package var from: String
        package var to: String
        package var files: Int
    }

    /// The volume UUID of the drive mounted at `mount`, or nil when it has none.
    package static func volumeID(of mount: String) -> String? {
        let url = URL(fileURLWithPath: mount, isDirectory: true)
        guard let id = try? url.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString, !id.isEmpty else { return nil }
        return id
    }

    package static func mount(db: Database, volumeID: String) throws -> String? {
        try db.query("SELECT mount FROM volumes WHERE id=?", [volumeID]).first?["mount"] as? String
    }

    /// Records where the drive is mounted now. A second copy plugged in alongside the first doesn't take over.
    package static func remember(db: Database, volumeID: String, mount: String, isMounted: (String) -> Bool) throws {
        let now = Date().timeIntervalSince1970
        if let known = try self.mount(db: db, volumeID: volumeID) {
            if known != mount, isMounted(known) { return }
            try db.run("UPDATE volumes SET mount=?, seen=? WHERE id=?", [mount, now, volumeID])
        } else {
            try db.run("INSERT INTO volumes(id, mount, seen) VALUES(?,?,?)", [volumeID, mount, now])
        }
    }

    /// Before scanning a drive: if it was last seen under another name that's no longer mounted, and the files are
    /// really here, move its rows (and everything that refers to them) to the new name. Returns nil when nothing moved.
    @discardableResult
    package static func reconcile(db: Database, root: String, volumeID: String,
                                  isMounted: (String) -> Bool = { DriveRecovery.mounted().contains($0) }) throws -> Result? {
        let to = trimmed(root)
        guard let from = try mount(db: db, volumeID: volumeID).map(trimmed), from != to, !isMounted(from) else { return nil }
        let (scope, scopeArgs) = FolderScope.condition(from, column: "path")
        guard try looksLikeSameDrive(db: db, from: from, to: to, scope: scope, args: scopeArgs) else { return nil }

        let files = try moveRows(db: db, from: from, to: to)
        try db.run("UPDATE volumes SET mount=?, seen=? WHERE id=?", [to, Date().timeIntervalSince1970, volumeID])
        return Result(from: from, to: to, files: files)
    }

    /// Moves every row under `from` (and everything that refers to them) to the same place under `to`, in one
    /// transaction. Rows already at the new place are merged, your choices winning. Returns how many files moved.
    @discardableResult
    package static func moveRows(db: Database, from rawFrom: String, to rawTo: String) throws -> Int {
        let from = trimmed(rawFrom), to = trimmed(rawTo)
        let (scope, scopeArgs) = FolderScope.condition(from, column: "path")
        Learning.ensureTable(db)
        var files = 0
        try db.transaction {
            // Rows already scanned under the new name (before this fix): fold your choices into them.
            let rows = try db.query("SELECT path FROM media WHERE " + scope, scopeArgs)
            for row in rows {
                guard let old = row["path"] as? String else { continue }
                let new = to + old.dropFirst(from.count)
                guard let existing = try db.record(path: new), let previous = try db.record(path: old) else { continue }
                try db.upsert(merge(previous, into: existing), featurePrint: nil)
                try db.run("UPDATE OR IGNORE embeddings SET path=? WHERE path=?", [new, old])
                try db.deleteRecord(path: old)
                files += 1
            }
            let rest = try db.query("SELECT COUNT(*) AS n FROM media WHERE " + scope, scopeArgs).first?["n"] as? Int64 ?? 0
            files += Int(rest)

            // One UPDATE keeps rowid (search index), first_seen, feature prints and every other column as they were.
            func moved(_ column: String) -> String { "(?1 || substr(\(column), length(?2) + 1))" }
            func inside(_ column: String) -> String { "(\(column) = ?2 OR (\(column) >= ?2 || '/' AND \(column) < ?2 || '0'))" }
            try db.run("""
            UPDATE media SET path = \(moved("path")),
                folder = CASE WHEN \(inside("folder")) THEN \(moved("folder")) ELSE folder END,
                record = json_set(record, '$.path', \(moved("path")),
                    '$.folder', CASE WHEN \(inside("folder")) THEN \(moved("folder")) ELSE folder END)
            WHERE \(inside("path"))
            """, [to, from])
            // Links from any row into the drive: duplicates, files Keepwise moved there, newer versions.
            try db.run("""
            UPDATE media SET exact_dup_of = \(moved("exact_dup_of")),
                record = json_set(record, '$.exactDuplicateOf', \(moved("exact_dup_of")))
            WHERE \(inside("exact_dup_of"))
            """, [to, from])
            try db.run("""
            UPDATE media SET moved_to = \(moved("moved_to")), record = json_set(record, '$.movedTo', \(moved("moved_to")))
            WHERE \(inside("moved_to"))
            """, [to, from])
            try db.run("""
            UPDATE media SET record = json_set(record, '$.newerVersion', \(moved("json_extract(record, '$.newerVersion')")))
            WHERE \(inside("json_extract(record, '$.newerVersion')"))
            """, [to, from])
            for table in ["embeddings", "daily_reviews", "folder_reviews", "folder_notes", "added_folders"] {
                try db.run("UPDATE OR REPLACE \(table) SET path = \(moved("path")) WHERE \(inside("path"))", [to, from])
            }
            try db.run("UPDATE decision_history SET path = \(moved("path")) WHERE \(inside("path"))", [to, from])
            // Added folders on this drive, or the moved folder itself.
            try db.run("UPDATE OR REPLACE roots SET path = \(moved("path")) WHERE \(inside("path"))", [to, from])
            // What you taught it about folders on this drive ("folder:/Volumes/Seagate/Trip").
            try db.run("""
            INSERT INTO priors(key, keep, junk, restored)
                SELECT 'folder:' || ?1 || substr(key, length('folder:' || ?2) + 1), keep, junk, restored FROM priors
                WHERE key = 'folder:' || ?2 OR (key >= 'folder:' || ?2 || '/' AND key < 'folder:' || ?2 || '0')
            ON CONFLICT(key) DO UPDATE SET keep = keep + excluded.keep, junk = junk + excluded.junk,
                restored = restored + excluded.restored
            """, [to, from])
            try db.run("DELETE FROM priors WHERE key = 'folder:' || ?1 OR (key >= 'folder:' || ?1 || '/' AND key < 'folder:' || ?1 || '0')", [from])
        }
        return files
    }

    /// Spot-check up to 25 files that were present last time: most must be at the same place under the new name
    /// with the same size. Guards against a reformatted drive or a reused UUID.
    static func looksLikeSameDrive(db: Database, from: String, to: String, scope: String, args: [Any?]) throws -> Bool {
        let sample = try db.query("""
        SELECT path, size_bytes FROM media WHERE \(scope) AND missing IS NULL AND moved_to IS NULL AND unit IS NULL
        ORDER BY rowid LIMIT 25
        """, args)
        guard !sample.isEmpty else { return false }
        var same = 0
        for row in sample {
            guard let old = row["path"] as? String, let size = row["size_bytes"] as? Int64 else { continue }
            let new = to + old.dropFirst(from.count)
            let attrs = try? FileManager.default.attributesOfItem(atPath: new)
            if (attrs?[.size] as? NSNumber)?.int64Value == size { same += 1 }
        }
        return Double(same) >= 0.8 * Double(sample.count)
    }

    /// Your choices from the old row win where the new row has none; the AI result comes along for the same content.
    static func merge(_ old: MediaRecord, into new: MediaRecord) -> MediaRecord {
        var r = new
        r.userVerdict = r.userVerdict ?? old.userVerdict
        r.userNote = r.userNote ?? old.userNote
        if (r.userTags ?? []).isEmpty { r.userTags = old.userTags }
        if (r.userPeople ?? []).isEmpty { r.userPeople = old.userPeople }
        if (r.rejectedPeople ?? []).isEmpty { r.rejectedPeople = old.rejectedPeople }
        r.protectedBy = r.protectedBy ?? old.protectedBy
        if r.sha256 == old.sha256 {
            if r.ai == nil || (old.ai.map { $0.analyzedAt > r.ai!.analyzedAt } ?? false) { r.ai = old.ai ?? r.ai }
            r.place = r.place ?? old.place
            r.suggestedPeople = r.suggestedPeople ?? old.suggestedPeople
            r.recognizedPeople = r.recognizedPeople ?? old.recognizedPeople
            r.importance = r.importance ?? old.importance
            r.scores = r.scores ?? old.scores
        }
        return r
    }

    static func trimmed(_ p: String) -> String { p.count > 1 && p.hasSuffix("/") ? String(p.dropLast()) : p }
}
