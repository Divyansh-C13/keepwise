import Foundation
import KeepwiseCore

func isoString(_ d: Date) -> String { ISO8601DateFormatter().string(from: d) }
let pretty: JSONEncoder = { let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]; e.dateEncodingStrategy = .iso8601; return e }()
let moveApprovals = LibraryActions.MoveApprovalStore()

// MARK: tool implementations

func findPerson(_ s: String, in db: Database) throws -> Person? {
    if s.hasPrefix("#"), let id = Int64(s.dropFirst()) { return try db.person(id: id) }
    return try db.person(named: s)
}

func compact(_ r: MediaRecord) -> [String: Any] {
    var o: [String: Any] = ["path": r.path, "kind": r.kind.rawValue]
    if let v = r.effectiveVerdict { o["verdict"] = v.rawValue }
    if let t = r.ai?.description?.title { o["title"] = t }
    if let d = r.bestDate { o["date"] = isoString(d) }
    if let p = r.place?.formatted { o["place"] = p }
    if let k = r.ai?.decision?.keep { o["keep"] = (k * 100).rounded() / 100 }
    if let c = r.ai?.decision?.category { o["category"] = c }
    if (r.heuristics?.whatsapp.score ?? 0) >= 0.5 { o["whatsapp"] = true }
    if !r.people.isEmpty { o["people"] = r.people }
    if let t = r.userTags, !t.isEmpty { o["tags"] = t }
    if let p = r.protectedBy, !p.isEmpty { o["protected_by"] = p }
    if r.missing == true { o["missing"] = true }
    if let m = r.movedTo { o["moved_to"] = m }
    if r.sensitive == true { o["sensitive"] = true }
    if let d = r.docClass { o["doc_class"] = d }
    if let u = r.unit { o["unit"] = u; if let n = r.unitFiles { o["unit_files"] = n } }
    if r.userVerdict == nil, let p = r.scores?.priority { o["priority"] = (p * 100).rounded() / 100 }
    o["size"] = r.sizeBytes
    let issues = r.issues.map(\.kind.rawValue)
    if !issues.isEmpty { o["issues"] = issues }
    return o
}

func toolError(_ s: String) -> Object { ["content": [["type": "text", "text": s]], "isError": true] }
func json(_ o: Object) -> Object {
    guard JSONSerialization.isValidJSONObject(o),
          let d = try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys, .withoutEscapingSlashes]) else {
        return toolError("Could not serialize Keepwise results.")
    }
    return ["content": [["type": "text", "text": String(decoding: d, as: UTF8.self)]], "structuredContent": o]
}
func expand(_ p: String) -> String { Keepwise.canonicalPath(p) }

func call(_ name: String, _ a: Object, progress: RequestProgress) async throws -> Object {
    let inspecting = inspectionTools.contains(name)
    guard !readOnly || inspecting else { return toolError("Read-only mode.") }
    if name == "scan_folder", a["geocode"] as? Bool == true, let folder = a["folder"] as? String {
        let config = try savedConfig()
        guard !config.localOnly else { return toolError("Local Only is enabled. No folder scanned.") }
        guard config.lookupPlaces else { return toolError("Place lookup is disabled in Keepwise. No folder scanned.") }
        let root = expand(folder)
        let summary: Object = ["provider": "Apple", "folder": root,
            "note": "No scan started. Ask permission for Apple to look up GPS coordinates from this folder. Repeat with confirm=true and token=<dry_run_token>."]
        if let result = try networkApproval(name, arguments: a, config: config, summary: summary, selection: [["root": root]]) {
            return result
        }
    }
    if name == "ai_settings", let num = a["daily_budget_usd"] as? NSNumber, num.doubleValue == 0,
       (a["confirm_unlimited"] as? Bool) != true {
        return toolError("Setting daily_budget_usd to 0 disables the spending limit. Pass confirm_unlimited=true only after the user explicitly approves removing the cap.")
    }
    if name == "ai_settings", a["test"] as? Bool == true {
        let config = try savedConfig()
        guard !config.localOnly else { return toolError("Local Only is enabled. No data was sent.") }
        let summary: Object = ["provider": "claude", "model": a["claude_model"] as? String ?? config.claudeModel,
            "paid": true, "note": "No settings saved. Ask permission for a paid test with a generated picture. Repeat with confirm=true and token=<dry_run_token>."]
        if let result = try networkApproval(name, arguments: a, config: config, summary: summary) { return result }
    }
    if name == "analyze" {
        let config = try savedConfig()
        guard !config.localOnly else { return toolError("Local Only is enabled. No files were sent.") }
    }
    let preview = ["move_files", "analyze"].contains(name) && a["confirm"] as? Bool != true
    let db = try inspecting || preview ? inspectionDatabase() : Database()
    try Task.checkCancellation()
    switch name {
    case "review_summary", "explain_suggestion", "compare_group", "cleanup_plan", "recovery_status", "library_health":
        return try inspect(name, a, db: db)

    case "library_stats":
        func n(_ sql: String) throws -> Int { Int(try db.query(sql).first?.values.first as? Int64 ?? 0) }
        func group(_ sql: String) throws -> [[String: Any]] { try db.query(sql) }
        let cameras = try db.cameraCounts(limit: 15)
        return json([
            "total": try n("SELECT COUNT(*) FROM listing"),
            "photos": try n("SELECT COUNT(*) FROM listing WHERE kind='photo'"),
            "videos": try n("SELECT COUNT(*) FROM listing WHERE kind='video'"),
            "kinds": try group("SELECT kind, COUNT(*) n FROM listing GROUP BY kind ORDER BY n DESC"),
            "analysed": try n("SELECT COUNT(*) FROM listing WHERE analyzed_at IS NOT NULL"),
            "not_analysed": try n("SELECT COUNT(*) FROM listing WHERE analyzed_at IS NULL AND exact_dup_of IS NULL AND (sensitive IS NULL OR sensitive=0) AND (missing IS NULL OR missing=0) AND moved_to IS NULL"),
            "missing": try n("SELECT COUNT(*) FROM listing WHERE missing=1"),
            "moved_by_keepwise": try n("SELECT COUNT(*) FROM listing WHERE moved_to IS NOT NULL"),
            "sensitive": try n("SELECT COUNT(*) FROM listing WHERE sensitive=1"),
            "verdicts": try group("SELECT COALESCE(verdict, CASE WHEN exact_dup_of IS NOT NULL THEN 'duplicate' ELSE 'none' END) v, COUNT(*) n FROM listing GROUP BY v"),
            "whatsapp": try n("SELECT COUNT(*) FROM listing WHERE whatsapp>=0.5"),
            "screenshots": try n("SELECT COUNT(*) FROM listing WHERE screenshot>=0.5 OR ai_category='screenshot_screen'"),
            "with_gps": try n("SELECT COUNT(*) FROM listing WHERE lat IS NOT NULL"),
            "exact_duplicates": try n("SELECT COUNT(*) FROM listing WHERE exact_dup_of IS NOT NULL"),
            "near_duplicate_files": try n("SELECT COUNT(*) FROM listing WHERE near_dup_group IS NOT NULL"),
            "categories": try group("SELECT ai_category c, COUNT(*) n FROM listing WHERE ai_category IS NOT NULL GROUP BY c ORDER BY n DESC"),
            "top_places": try group("SELECT place, COUNT(*) n FROM listing WHERE place IS NOT NULL GROUP BY place ORDER BY n DESC LIMIT 15"),
            "cameras": cameras.list.map { ["model": $0.0, "n": $0.1] as [String: Any] },
            "cameras_estimated": cameras.sampled,
            "folders": try group("SELECT folder, COUNT(*) n FROM listing GROUP BY folder ORDER BY n DESC LIMIT 30"),
            "database": db.url.path,
        ])

    case "search_media":
        var clauses = ["1=1"]; var args: [Any?] = []
        if let v = a["verdict"] as? String { clauses.append("verdict=?"); args.append(v) }
        if let c = a["category"] as? String { clauses.append("ai_category=?"); args.append(c) }
        if a["whatsapp_only"] as? Bool == true { clauses.append("whatsapp>=0.5") }
        if a["videos_only"] as? Bool == true { clauses.append("kind='video'") }
        if let k = a["kind"] as? String { clauses.append("kind=?"); args.append(k) }
        if let f = a["folder"] as? String {
            let (cond, fargs) = FolderScope.condition(expand(f))
            clauses.append(cond); args += fargs
        }
        if let m = a["missing"] as? Bool { clauses.append(m ? "missing=1" : "(missing IS NULL OR missing=0)") }
        if let s = a["sensitive"] as? Bool { clauses.append(s ? "sensitive=1" : "(sensitive IS NULL OR sensitive=0)") }
        if let d = a["doc_class"] as? String { clauses.append("doc_class=?"); args.append(d) }
        if let u = a["unit"] as? String { clauses.append("unit=?"); args.append(u) }
        if let q = a["query"] as? String, !q.trimmingCharacters(in: .whitespaces).isEmpty {
            guard let expr = Database.searchExpression(q) else { return Page(a).result(0, ["results": []]) }
            clauses.append(Database.searchPredicate); args.append(expr)
        }
        let page = Page(a)
        let order: String = switch a["sort"] as? String {
        case "size": "size_bytes DESC, path"
        case "priority": "priority IS NULL, priority DESC, best_date, path"
        case "relevance": "relevance IS NULL, relevance DESC, best_date, path"
        case "name": "filename COLLATE NOCASE, path"
        default: "best_date, path"
        }
        let whereSQL = clauses.joined(separator: " AND ")
        let (count, recs) = try page.records(db, whereSQL, args, order: order)
        return page.result(count, ["results": recs.map(compact)])

    case "get_media":
        guard let p = a["path"] as? String, let r = try db.record(path: expand(p)) else { return toolError("Not in the Keepwise database.") }
        var o = (try JSONSerialization.jsonObject(with: try pretty.encode(r)) as? [String: Any]) ?? [:]
        o["people_in_photo"] = r.people
        o["missing"] = r.missing ?? false
        o["moved_to"] = r.movedTo ?? NSNull()
        o["sensitive"] = r.sensitive ?? false
        o["doc_class"] = r.docClass ?? NSNull()
        o["unit"] = r.unit ?? NSNull()
        o["exists_on_disk"] = FileManager.default.fileExists(atPath: r.path)
        o["issues"] = r.issues.map { ["issue": $0.kind.rawValue, "title": $0.kind.title, "detail": $0.detail] }
        o["faces"] = try db.faces(sha: r.sha256).map { f -> [String: Any] in
            var d: [String: Any] = ["face_id": f.id, "box": [f.info.x, f.info.y, f.info.w, f.info.h], "pixels": f.info.pixels]
            if let n = f.person { d["name"] = n }
            if let s = f.status { d["status"] = s }
            if let q = f.info.quality { d["quality"] = q }
            return d
        }
        return json(o)

    case "tag_media":
        let paths = (a["paths"] as? [String] ?? []).map(expand)
        let add = a["add"] as? [String] ?? [], remove = Set((a["remove"] as? [String] ?? []).map { $0.lowercased() })
        var n = 0
        for p in paths {
            try Task.checkCancellation()
            if try db.modify(p, { r in
                var t = (r.userTags ?? []).filter { !remove.contains($0.lowercased()) }
                for x in add where !t.contains(where: { $0.lowercased() == x.lowercased() }) { t.append(x) }
                r.userTags = t.isEmpty ? nil : t
            }) { n += 1 }
        }
        let changed = try Rules.reapply(db: db, config: AppConfig.load(), paths: paths)
        return json(["updated": n, "requested": paths.count, "records_changed": changed])

    case "list_people":
        let cfg = try savedConfig()
        let idx = PeopleIndex.load(db)
        let all = try db.persons().filter { $0.photoCount > 0 && ((a["include_unnamed"] as? Bool ?? false) || $0.isNamed) }
            .sorted { ($0.tier.rank, -$0.score, $0.id) < ($1.tier.rank, -$1.score, $1.id) }
        let page = Page(a, defaultLimit: 100)
        let people = all.dropFirst(page.offset).prefix(page.limit).map { p -> [String: Any] in
            let prot = p.name.map { n in !Rules.protection(MediaRecord.probe(people: [n]), cfg.protection, people: idx).isEmpty } ?? false
            return ["id": p.id, "name": p.name ?? "(unnamed #\(p.id))", "aliases": p.aliases, "core": p.core, "tier": p.tier.rawValue,
                    "closeness": (p.closeness * 100).rounded() / 100, "photos": p.photoCount, "policy": p.policy.rawValue,
                    "hidden": p.hidden, "protected": prot]
        }
        return page.result(all.count, ["people": people, "protected_tags": cfg.protection.tags, "protect_core_and_close": cfg.protection.protectImportant,
                     "protected_photo_behaviour": cfg.protection.askInsteadOfKeep ? "ask (send to Review)" : "keep"])

    case "person_graph":
        guard let p = try findPerson(a["person"] as? String ?? "", in: db) else { return toolError("No such person.") }
        let byId = Dictionary(uniqueKeysWithValues: try db.persons().map { ($0.id, $0) })
        let page = Page(a, defaultLimit: 25)
        let edges = try db.edges()
            .filter { ($0.a == p.id || $0.b == p.id) && byId[$0.other(p.id)] != nil }
            .sorted { (-$0.weight, $0.other(p.id)) < (-$1.weight, $1.other(p.id)) }
        let ties = edges.dropFirst(page.offset).prefix(page.limit).compactMap { e -> [String: Any]? in
            guard let o = byId[e.other(p.id)] else { return nil }
            return ["id": o.id, "name": o.name ?? "(unnamed #\(o.id))", "tier": o.tier.rawValue, "photos_together": e.photos,
                    "beside": e.beside, "weight": (e.weight * 100).rounded() / 100]
        }
        return page.result(edges.count, ["person": p.displayName, "tier": p.tier.rawValue, "photos": p.photoCount, "ties": ties])

    case "update_person":
        guard var p = try findPerson(a["person"] as? String ?? "", in: db) else { return toolError("No such person.") }
        if let c = a["core"] as? Bool { p.core = c }
        if let pol = (a["policy"] as? String).flatMap(PersonPolicy.init) { p.policy = pol }
        if let h = a["hidden"] as? Bool { p.hidden = h }
        if a["merge_into"] == nil { try db.savePerson(p) }
        if let n = a["rename"] as? String { try PeopleEngine.rename(person: p.id, to: n, db: db) }
        if let al = a["add_alias"] as? String { try PeopleEngine.addAlias(al, to: p.id, db: db) }
        if let al = a["remove_alias"] as? String { try PeopleEngine.removeAlias(al, from: p.id, db: db) }
        var finalID = p.id
        if let m = a["merge_into"] as? String {
            guard let into = try findPerson(m, in: db) else { return toolError("No such person to merge into: \(m)") }
            guard into.id != p.id else { return toolError("Cannot merge a person into themselves.") }
            try PeopleEngine.merge(p.id, into: into.id, db: db)
            finalID = into.id
        }
        let s = try PeopleEngine.run(db: db)
        let n = try Rules.reapply(db: db, config: AppConfig.load())
        let now = try db.person(id: finalID)
        return json(["id": now?.id ?? finalID, "person": now?.displayName ?? p.displayName, "core": now?.core ?? p.core,
                     "tier": now?.tier.rawValue ?? "", "policy": now?.policy.rawValue ?? "", "aliases": now?.aliases ?? [],
                     "photos": now?.photoCount ?? 0, "people": s.people, "records_changed": n])

    case "set_protection":
        var cfg = AppConfig.load(); var p = cfg.protection
        let addPeople = a["protect_people"] as? [String] ?? []
        let removePeople = a["unprotect_people"] as? [String] ?? []
        func edit(_ list: [String], add: [String], remove: [String]) -> [String] {
            let drop = Set((add + remove).map { $0.lowercased() })
            return list.filter { !drop.contains($0.lowercased()) } + add
        }
        p.people = edit(p.people, add: addPeople, remove: removePeople)
        p.tags = edit(p.tags, add: a["protect_tags"] as? [String] ?? [], remove: a["unprotect_tags"] as? [String] ?? [])
        if let ask = a["ask_first"] as? Bool { p.askInsteadOfKeep = ask }
        cfg.protection = p
        try cfg.save()
        for name in addPeople {
            if var person = try findPerson(name, in: db) {
                person.policy = .always
                try db.savePerson(person)
            }
        }
        for name in removePeople {
            if var person = try findPerson(name, in: db), person.policy == .always {
                person.policy = .auto
                try db.savePerson(person)
            }
        }
        let n = try Rules.reapply(db: db, config: cfg)
        return json(["protected_people": p.people, "protected_tags": p.tags, "ask_first": p.askInsteadOfKeep, "records_changed": n])

    case "name_face":
        guard let id = (a["face_id"] as? Int).map(Int64.init) else { return toolError("face_id is required") }
        guard try !db.query("SELECT 1 FROM faces WHERE id=?", [id]).isEmpty else { return toolError("Unknown face_id.") }
        if a["reject"] as? Bool == true { try PeopleEngine.reject(face: id, db: db) }
        else if let name = a["name"] as? String { try PeopleEngine.name(face: id, as: name, db: db) }
        else { return toolError("Give a name, or reject=true.") }
        let s = try PeopleEngine.run(db: db)
        let n = try Rules.reapply(db: db, config: AppConfig.load())
        return json(["recognised_faces": s.recognised, "suggested_faces": s.suggested, "people": s.people, "records_changed": n])

    case "recheck_verdicts":
        let s = try PeopleEngine.refresh(db: db)
        let n = try Rules.reapply(db: db, config: AppConfig.load())
        return json(["recognised_faces": s.recognised, "suggested_faces": s.suggested, "unnamed_groups": s.groups, "records_changed": n])

    case "list_issues":
        let page = Page(a, defaultLimit: 20)
        if let i = a["issue"] as? String {
            let (count, recs) = try page.records(db, "(','||issues||',') LIKE ?", ["%,\(i),%"])
            return page.result(count, ["issue": i, "results": recs.map { r -> Object in
                var o = compact(r); o["detail"] = r.issues.first { $0.kind.rawValue == i }?.detail ?? ""; return o }])
        }
        var out: [[String: Any]] = []
        for k in IssueKind.allCases {
            try Task.checkCancellation()
            let rows = try db.query("SELECT path FROM listing WHERE (','||issues||',') LIKE ? LIMIT 3", ["%,\(k.rawValue),%"])
            let n = Int(try db.query("SELECT COUNT(*) n FROM listing WHERE (','||issues||',') LIKE ?", ["%,\(k.rawValue),%"]).first?["n"] as? Int64 ?? 0)
            if n > 0 { out.append(["issue": k.rawValue, "title": k.title, "count": n, "sample": rows.compactMap { $0["path"] as? String }]) }
        }
        return page.result(out.count, ["issues": Array(out.dropFirst(page.offset).prefix(page.limit))])

    case "scan_folder":
        guard let f = a["folder"] as? String else { return toolError("folder is required") }
        let url = URL(fileURLWithPath: expand(f))
        let cfg = try savedConfig()
        guard a["geocode"] as? Bool != true || cfg.lookupPlaces else {
            return toolError("Place lookup is disabled in Keepwise. No folder scanned.")
        }
        var o = LocalPipeline.Options()
        o.geocode = cfg.lookupPlaces && a["geocode"] as? Bool == true
        let start = Date()
        let p = try await LocalPipeline(db: db, options: o).scan(url) { p in
            progress.report(p.done + p.skipped, p.total, "Indexing folder")
        }
        var out: [String: Any] = ["scanned": p.done, "skipped_unchanged": p.skipped, "with_errors": p.failed, "total_files": p.total,
                                  "reused_ai_results": p.reused, "restored_choices": p.restoredChoices, "seconds": Int(Date().timeIntervalSince(start))]
        out["place_lookup_enabled"] = o.geocode
        out["folder_marker_present"] = FolderMarker.read(url.path) != nil
        out["missing"] = p.missing
        out["relinked"] = p.relinked
        out["journal_ai_restored"] = p.journalAI
        out["warnings"] = p.warnings
        out["stopped"] = p.stoppedReason
        if let r = p.remappedDrive { out["drive_renamed"] = ["from": r.from, "to": r.to] }
        if let m = p.movedFolder { out["folder_moved"] = ["from": m.from, "to": m.to] }
        if let c = p.copiedFrom { out["copy_of"] = c }
        return json(out)

    case "analyze":
        return try await analyze(a, db: db, progress: progress)

    case "folders":
        let reviews = try db.folderReviews()
        let notes = (try? db.folderNotes()) ?? FolderNotes()     // a library opened read-only may be from before them
        let under = (a["under"] as? String).map(expand)
        var rows: [[String: Any]] = []
        for s in try db.folderStats() {
            if let under, !FolderScope.isInside(s.path, under) { continue }
            let r = reviews[s.path]
            if a["only_unreviewed"] as? Bool == true, r != nil { continue }
            var row: [String: Any] = ["folder": s.path, "files": s.files, "bytes": s.bytes, "to_decide": s.toDecide, "reviewed": r != nil]
            if let r { row["reviewed_at"] = r.reviewedAt; row["new_since_review"] = s.newSinceReview }
            if let p = notes.purpose(of: s.path) { row["type"] = p.rawValue }
            if let about = notes.about(s.path) { row["about"] = about }
            if notes.aiOff(s.path) { row["ai_off"] = true }
            rows.append(row)
        }
        let done = rows.filter { $0["reviewed"] as? Bool == true }.count
        let page = Page(a, defaultLimit: 100)
        return page.result(rows.count, ["folders": Array(rows.dropFirst(page.offset).prefix(page.limit)), "reviewed": done, "total": rows.count])

    case "describe_folder":
        guard let rawF = a["folder"] as? String else { return toolError("folder is required") }
        let f = expand(rawF)
        let old = try db.folderNotes()[f] ?? FolderNote(path: f)
        let note = FolderNote(path: f, purpose: a.keys.contains("type") ? (a["type"] as? String).flatMap(FolderPurpose.init(rawValue:)) : old.purpose,
                              about: a["about"] as? String ?? old.about, aiOff: a["ai_off"] as? Bool ?? old.aiOff)
        try db.describeFolder(note, config: AppConfig.load())
        let now = try db.folderNotes()
        return json(["folder": f, "type": now.purpose(of: f)?.rawValue ?? NSNull(), "about": now.about(f) ?? "", "ai_off": now.aiOff(f)])

    case "mark_folder_reviewed":
        guard let rawF = a["folder"] as? String else { return toolError("folder is required") }
        let f = expand(rawF)
        if a["reviewed"] as? Bool == false { try db.unmarkFolderReviewed(f); return json(["folder": f, "reviewed": false]) }
        var kept = 0
        if a["keep_rest"] as? Bool == true {
            let (c, args) = FolderScope.condition(f)
            let paths = try db.query("SELECT path FROM listing WHERE \(c) AND \(ScoreSQL.keepRest)", args)
                .compactMap { $0["path"] as? String }
            kept = try choose(.keep, paths: paths, db: db, progress: progress, undecidedOnly: true)
            if kept > 0 { try Rules.reapply(db: db, config: AppConfig.load(), paths: paths) }
        }
        try Task.checkCancellation()
        let n = try db.markFolderReviewed(f)
        return json(["reviewed": true, "folders_marked": n, "kept": kept])

    case "quota_status":
        let cfg = try savedConfig()
        let q = QuotaManager(config: cfg, usedToday: try db.quotaRows(day: QuotaDay.today))
        let slots = await q.snapshot().filter { $0.requestsToday > 0 || $0.model == cfg.decisionModel || cfg.describeChain.contains($0.model) }
        let monthAgo = QuotaDay.day(Date().addingTimeInterval(-30 * 86_400))
        return json(["day": QuotaDay.today, "resets_at": isoString(QuotaDay.nextReset),
                     "provider": cfg.aiProvider.rawValue,
                     "claude": ["model": cfg.claudeModel, "effort": cfg.claudeEffort, "key_in_keychain": !cfg.readyClaudeKeys().isEmpty,
                                "keys": claudeKeyStatus(cfg, db: db),
                                "daily_budget_usd": cfg.claudeDailyBudget,
                                "spent_today_usd": (try? db.spendUSD(day: QuotaDay.today, provider: "claude")) ?? 0,
                                "last_30_days": (try? db.spendRows(since: monthAgo)) ?? []],
                     "accounts_with_keys": await q.accountIDs,
                     "usage": slots.map { ["model": $0.model, "account": $0.account, "requests_today": $0.requestsToday,
                                           "limit_per_day": $0.limit.rpd, "tokens_today": $0.tokensToday, "exhausted": $0.exhausted] }])

    case "ai_settings":
        var cfg = try savedConfig()
        if let p = (a["provider"] as? String).flatMap(AIProvider.init(rawValue:)) { cfg.aiProvider = p }
        if let m = a["claude_model"] as? String, ClaudeModels.info(m) != nil { cfg.claudeModel = m }
        if let e = a["effort"] as? String, ["low", "medium", "high"].contains(e) { cfg.claudeEffort = e }
        if let num = a["daily_budget_usd"] as? NSNumber {
            let b = num.doubleValue
            if b < 0 { return toolError("daily_budget_usd cannot be negative.") }
            if b == 0 && (a["confirm_unlimited"] as? Bool) != true {
                return toolError("Setting daily_budget_usd to 0 disables the spending limit. Pass confirm_unlimited=true only after the user explicitly approves removing the cap.")
            }
            cfg.claudeDailyBudget = b
        }
        let settingsChanged = ["provider", "claude_model", "effort", "daily_budget_usd"].contains { a[$0] != nil }
        if settingsChanged { try cfg.save() }
        var test: [String: Any]?
        if a["test"] as? Bool == true {
            if let key = cfg.readyClaudeKeys().first?.key {
                do {
                    let (r, usd) = try await ClaudeClient().test(key: key, config: cfg, db: db)
                    test = ["ok": true, "key": key.label, "served_by": r.model, "answers": r.answers,
                            "description": r.description.flatMap { try? JSONSerialization.jsonObject(with: $0) } ?? NSNull(),
                            "tokens": ["input": r.usage.input, "output": r.usage.output, "cache_read": r.usage.cacheRead,
                                       "cache_write": r.usage.cacheWrite], "cost_usd": usd]
                } catch { test = ["ok": false, "key": key.label, "error": "\(error)"] }
            } else { test = ["ok": false, "error": "\(ClaudeSetupError.noKey)"] }
        }
        return json(["settings_saved": settingsChanged, "local_only": cfg.localOnly, "test": test ?? NSNull(), "provider": cfg.aiProvider.rawValue, "claude_model": cfg.claudeModel, "effort": cfg.claudeEffort,
                     "daily_budget_usd": cfg.claudeDailyBudget, "claude_key_in_keychain": !cfg.readyClaudeKeys().isEmpty,
                     "claude_keys": claudeKeyStatus(cfg, db: db),
                     "models": ClaudeModels.catalog.map { ["id": $0.id, "name": $0.name, "input_per_mtok": $0.input,
                                                           "output_per_mtok": $0.output, "about": $0.blurb] }])

    case "set_verdict":
        let paths = (a["paths"] as? [String] ?? []).map(expand)
        var v: Verdict? = nil
        if let raw = a["verdict"] as? String {
            guard let parsed = Verdict(rawValue: raw) else {
                return toolError("Unknown verdict '\(raw)'. Valid values: \(Verdict.allCases.map(\.rawValue).joined(separator: ", ")), or null.")
            }
            v = parsed
        }
        let n = try choose(v, paths: paths, db: db, progress: progress)
        return json(["updated": n, "requested": paths.count, "verdict": v?.rawValue ?? NSNull()])

    case "export_csv":
        guard let out = a["output_path"] as? String else { return toolError("output_path is required") }
        let outPath = expand(out)
        guard (outPath as NSString).pathExtension.lowercased() == "csv" else {
            return toolError("output_path must end in .csv.")
        }
        // Never write over a file the library tracks, even with overwrite=true.
        if try db.record(path: outPath) != nil || db.record(path: Keepwise.canonicalPath(outPath)) != nil {
            return toolError("\(outPath) is a file in your library. Choose a different path for the export.")
        }
        if FileManager.default.fileExists(atPath: outPath), (a["overwrite"] as? Bool) != true {
            return toolError("File already exists at \(outPath). Choose another path or pass overwrite=true.")
        }
        let recs = try (a["verdict"] as? String).map { try db.allRecords(where: "verdict=?", [$0]) } ?? db.allRecords()
        let redact = a["redact"] as? Bool ?? true
        let eligible = recs.filter(SharePrivacy.eligible).count
        let csv = SharePrivacy.csv(recs, includeDetails: !redact)
        try Task.checkCancellation()
        let options: Data.WritingOptions = a["overwrite"] as? Bool == true ? .atomic : .withoutOverwriting
        try Data(csv.utf8).write(to: URL(fileURLWithPath: outPath), options: options)
        return json(["rows": eligible, "excluded": recs.count - eligible, "redacted": redact, "output_path": outPath])

    case "move_files":
        guard let dest = a["destination"] as? String else { return toolError("destination is required") }
        let destURL = URL(fileURLWithPath: expand(dest))
        if let why = LibraryActions.destinationRejectionReason(destURL) { return toolError(why) }
        let rawInputPaths = (a["paths"] as? [String] ?? []).map(expand)
        let verdictFilter = a["verdict"] as? String
        let includeProtected = a["include_protected"] as? Bool == true
        func failures(_ f: [LibraryActions.Failure], _ n: Int = 20) -> [[String: String]] { f.prefix(n).map { ["path": $0.path, "reason": $0.reason] } }
        if (a["confirm"] as? Bool) != true {
            var paths = rawInputPaths
            if let v = verdictFilter { paths += try db.allRecords(where: "verdict=?", [v]).map(\.path) }
            let split = try LibraryActions.partition(paths, db: db, destination: destURL, captureFingerprints: true)
            let would = split.targets(includeProtected: includeProtected)
            let bytes = includeProtected ? split.movableBytes + split.protectedBytes : split.movableBytes
            let token = moveApprovals.issue(paths: would, requestedPaths: rawInputPaths, verdict: verdictFilter,
                                            destination: destURL, includeProtected: includeProtected, fingerprints: split.fingerprints)
            return json(["dry_run": true, "dry_run_token": token, "would_move": would.count, "bytes": bytes, "destination": destURL.path,
                         "sample": Array(would.prefix(15)),
                         "protected_kept": includeProtected ? 0 : split.protected.count,
                         "protected_sample": includeProtected ? [] : Array(split.protected.prefix(10)),
                         "skipped": split.skipped.count, "skipped_sample": failures(split.skipped, 10),
                         "note": "Nothing moved. Show this to the user and call again with confirm=true and token=\"\(token)\" only after they agree. Protected photos stay unless include_protected=true is explicitly approved."])
        }
        guard let token = (a["token"] as? String) ?? (a["dry_run_token"] as? String),
              let approval = moveApprovals.consumePreview(token: token, destination: destURL, includeProtected: includeProtected,
                                                        requestedPaths: rawInputPaths.isEmpty ? nil : rawInputPaths,
                                                        verdict: verdictFilter) else {
            return toolError("Dry-run approval token is missing, invalid, expired, or does not match these move parameters. Run move_files with confirm=false first, show the preview to the user, and then pass the returned dry_run_token with confirm=true.")
        }
        let r = try LibraryActions.moveFiles(paths: approval.paths, to: destURL, db: db, includeProtected: includeProtected,
                                             approvedFingerprints: approval.fingerprints)
        var out: [String: Any] = ["moved": r.moves.count, "destination": destURL.path, "undo_log": r.log?.path ?? NSNull(),
                                  "protected_kept": r.protectedKept,
                                  "failed": r.failures.count, "skipped": r.skipped.count]
        if !r.failures.isEmpty { out["failures"] = failures(r.failures, 50) }
        if !r.skipped.isEmpty { out["skipped_sample"] = failures(r.skipped, 15) }
        return json(out)

    case "undo_move":
        guard let l = a["log_path"] as? String else { return toolError("log_path is required") }
        let logPath = expand(l)
        let r = try LibraryActions.undoMoves(log: URL(fileURLWithPath: logPath), db: db)
        if !r.restoredPaths.isEmpty {
            let records = r.restoredPaths.compactMap { try? db.record(path: $0) }
            Learning.recordRestoreBatch(db: db, records: records)
        }
        var out: [String: Any] = ["restored": r.restored, "log": logPath, "skipped": r.skipped.count, "failed": r.failures.count]
        if !r.skipped.isEmpty { out["skipped_sample"] = r.skipped.prefix(20).map { ["path": $0.path, "reason": $0.reason] } }
        if !r.failures.isEmpty { out["failures"] = r.failures.prefix(50).map { ["path": $0.path, "reason": $0.reason] } }
        return json(out)

    case "find_duplicates":
        let s = try DuplicateFinder.run(db: db, threshold: Float((a["threshold"] as? Double) ?? 0.4))
        return json(["exact_duplicate_files": s.exactDuplicateFiles, "near_groups": s.nearGroups, "files_in_near_groups": s.filesInNearGroups])

    default:
        throw NSError(domain: "mcp", code: -32601, userInfo: [NSLocalizedDescriptionKey: "Unknown tool \(name)"])
    }
}


/// Stage choices and their history together. A cancelled edit rolls back before learning anything.
private func choose(_ choice: Verdict?, paths: [String], db: Database, progress: RequestProgress,
                    undecidedOnly: Bool = false) throws -> Int {
    var changes: [(MediaRecord, Verdict?)] = []
    var seen = Set<String>()
    try db.transaction {
        for (index, path) in paths.enumerated() {
            try Task.checkCancellation()
            guard seen.insert(path).inserted, var r = try db.record(path: path) else { continue }
            if undecidedOnly && !(r.isUndecided && r.availableForReview) { continue }
            try db.logChoice(r, choice)
            changes.append((r, choice))
            r.userVerdict = choice
            try db.upsert(r, featurePrint: nil)
            progress.report(index + 1, paths.count, "Saving choices")
        }
        try Task.checkCancellation()
    }
    Learning.recordBatch(db: db, changes: changes)
    return changes.count
}

/// Your Claude keys by name, with today's spend. Never the keys themselves.
private func claudeKeyStatus(_ cfg: AppConfig, db: Database) -> [[String: Any]] {
    let spent = (try? db.claudeSpentToday()) ?? [:], ready = Set(cfg.readyClaudeKeys().map(\.key.id))
    return cfg.claudeKeys.map { k in
        ["name": k.label, "on": k.enabled, "ready": ready.contains(k.id), "spent_today_usd": spent[k.id] ?? 0, "daily_limit_usd": k.dailyLimit ?? NSNull()]
    }
}
