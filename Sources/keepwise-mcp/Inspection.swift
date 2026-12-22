import Foundation
import KeepwiseCore

/// The normal supportDirectory accessor creates the directory. Avoid even that on inspection.
/// A library from before the rename (Application Support/PhotoSense) is used where it exists.
private var supportFolder: URL {
    Keepwise.supportDirectory(in: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0], create: false)
}

func inspectionDatabase() throws -> Database {
    if Keepwise.Legacy.environment("DB") != nil { return try Database(readOnly: Keepwise.defaultDatabaseURL) }
    let current = supportFolder.appendingPathComponent("keepwise.sqlite")
    let legacy = supportFolder.appendingPathComponent(Keepwise.Legacy.databaseName)
    let url = !FileManager.default.fileExists(atPath: current.path) && FileManager.default.fileExists(atPath: legacy.path) ? legacy : current
    return try Database(readOnly: url)
}
func savedConfig() throws -> AppConfig {
    let url = supportFolder.appendingPathComponent("config.json")
    guard FileManager.default.fileExists(atPath: url.path) else { return AppConfig() }
    return try JSONDecoder().decode(AppConfig.self, from: Data(contentsOf: url))
}

struct Page {
    let offset: Int
    let limit: Int

    init(_ a: Object, defaultLimit: Int = 50) {
        offset = a["offset"] as? Int ?? 0
        limit = a["limit"] as? Int ?? defaultLimit
    }

    func result(_ count: Int, _ fields: Object) -> Object {
        var out = fields
        out["count"] = count
        out["offset"] = offset
        out["limit"] = limit
        if offset + limit < count { out["next_offset"] = offset + limit }
        return json(out)
    }

    func records(_ db: Database, _ clause: String, _ args: [Any?], order: String = "path") throws -> (Int, [MediaRecord]) {
        // Count and order from the list index; then read just this page's records.
        let count = Int(try db.query("SELECT COUNT(*) n FROM listing AS media WHERE \(clause)", args).first?["n"] as? Int64 ?? 0)
        try Task.checkCancellation()
        let ids = try db.query("SELECT rowid AS id FROM listing AS media WHERE \(clause) ORDER BY \(order) LIMIT ? OFFSET ?", args + [limit, offset])
        let rows = try ids.flatMap { try db.query("SELECT record FROM main.media WHERE rowid=?", [$0["id"]]) }
        return (count, try rows.map { row in
            guard let text = row["record"] as? String else { throw DBError.sqlite("Missing library record") }
            return try Database.decoder.decode(MediaRecord.self, from: Data(text.utf8))
        })
    }
}

func inspect(_ name: String, _ a: Object, db: Database) throws -> Object {
    let page = Page(a, defaultLimit: name == "review_summary" ? 10 : 50)
    let (scope, args) = (a["folder"] as? String).map { FolderScope.condition(expand($0)) } ?? ("1=1", [])
    switch name {
    case "review_summary":
        let pending = "user_verdict IS NULL AND verdict IN ('review','junk','duplicate')"
        let totals = try db.query("""
            SELECT COUNT(*) AS in_place, COUNT(user_verdict) AS decided,
              COUNT(CASE WHEN \(FolderScope.fresh("media")) THEN 1 END) AS new_since_review,
              COUNT(CASE WHEN verdict IS NULL THEN 1 END) AS no_suggestion
            FROM listing AS media WHERE \(scope) AND \(ScoreSQL.live)
            """, args).first ?? [:]
        let (count, next) = try page.records(db, "\(scope) AND \(ScoreSQL.live) AND \(pending)", args,
                                             order: "priority IS NULL, priority DESC, path")
        return page.result(count, ["pending": count, "totals": totals, "next": next.map(compact)])

    case "explain_suggestion", "compare_group":
        guard let path = a["path"] as? String, let r = try db.record(path: expand(path)) else {
            return toolError("File not in the Keepwise library.")
        }
        if name == "explain_suggestion" {
            var info = compact(r)
            info["source"] = r.reviewSource
            info["manual"] = r.userVerdict != nil
            info["reasons"] = r.ai?.decision != nil ? r.ai?.verdictReasons ?? [] : r.autoReasons ?? []
            info["score_reasons"] = r.scores?.reasons ?? []
            info["exact_copy_of"] = r.exactDuplicateOf
            info["estimated_keep"] = r.scores?.keep
            info["eligible_for_ai_check"] = AIPipeline.eligibleForCheck(r, recheck: false)
            return json(info)
        }
        let original = r.exactDuplicateOf ?? r.path
        let kind = a["kind"] as? String ?? (r.exactDuplicateOf == nil && r.nearDuplicateGroup != nil ? "similar" : "exact")
        let group: (Int, [MediaRecord])
        if kind == "similar" {
            guard let id = r.nearDuplicateGroup else { return toolError("No similar group for this file.") }
            group = try page.records(db, "near_dup_group=?", [id], order: "best_of_group DESC, path")
        } else {
            group = try page.records(db, "(path=? OR exact_dup_of=?)", [original, original], order: "exact_dup_of IS NOT NULL, path")
        }
        let rows = group.1.map { item -> Object in
            var info = compact(item)
            info["width"] = item.width
            info["height"] = item.height
            info["best_of_group"] = item.bestOfGroup
            info["source"] = item.reviewSource
            info["exact_copy_of"] = item.exactDuplicateOf
            return info
        }
        return page.result(group.0, ["kind": kind, "results": rows, "verified_on_disk": false])

    case "cleanup_plan":
        let kind = a["kind"] as? String ?? "junk"
        let condition = kind == "duplicates" ? "exact_dup_of IS NOT NULL AND \(ScoreSQL.live)" :
            "verdict='junk' AND \(ScoreSQL.cleanupEligibility)"
        let (count, records) = try page.records(db, "\(scope) AND \(condition)", args, order: "size_bytes DESC, path")
        let plan = try LibraryActions.partition(records.map(\.path), db: db, destination: nil)
        return page.result(count, ["kind": kind, "eligible_paths": plan.movable, "protected_paths": plan.protected,
                                   "skipped": plan.skipped.map { ["path": $0.path, "reason": $0.reason] },
                                   "page_bytes": plan.movableBytes, "moved": 0,
                                   "note": "Page estimate only. Moving on the same volume does not free space. Preview move_files separately."])

    case "recovery_status":
        if let log = a["log_path"] as? String {
            let manifest = try LibraryActions.manifest(log: URL(fileURLWithPath: expand(log)), db: db)
            let rows = manifest.ready.map { ["path": $0.to, "restore_to": $0.from] } +
                manifest.issues.map { ["path": $0.path, "reason": $0.reason] }
            return page.result(rows.count, ["restorable": manifest.ready.count, "already_returned": manifest.returned,
                                            "trashed": manifest.trashed, "issues": manifest.issues.count, "results": Array(rows.dropFirst(page.offset).prefix(page.limit))])
        }
        let (count, records) = try page.records(db, "missing=1 OR moved_to IS NOT NULL", [])
        let mounted = DriveRecovery.mounted()
        let volumes = try db.query("SELECT DISTINCT folder FROM listing WHERE folder LIKE '/Volumes/%'").compactMap {
            ($0["folder"] as? String).flatMap(DriveRecovery.volume)
        }
        return page.result(count, ["results": records.map(compact), "disconnected_volumes": Set(volumes).subtracting(mounted).sorted()])

    case "library_health":
        var health = try db.query("""
            SELECT COUNT(*) AS indexed, COUNT(CASE WHEN missing=1 THEN 1 END) AS missing, COUNT(moved_to) AS moved,
              COUNT(CASE WHEN json_array_length(record, '$.errors')>0 THEN 1 END) AS with_errors,
              COUNT(CASE WHEN engine_version<? THEN 1 END) AS outdated,
              MAX(scanned_at) AS last_scan FROM media
            """, [Keepwise.engineVersion]).first ?? [:]
        health["maintenance_due"] = try Maintenance.isDue(db: db)
        health["read_only"] = readOnly
        let config = try savedConfig()
        health["local_only"] = config.localOnly
        health["place_lookup"] = config.lookupPlaces
        if a["quick_check"] as? Bool == true {
            health["quick_check"] = try db.query("PRAGMA quick_check(10)").compactMap { $0["quick_check"] as? String }
        }
        return json(health)
    default: return toolError("Unknown tool.")
    }
}
